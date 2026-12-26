import json
import shlex

# tests/klipper.nix: a printer, and a desk that Moonraker trusts and that collects the metrics. The desk's second
# address, STRANGER, is one that Moonraker doesn't trust.


def print_state():
    """Klipper's print_stats.state, asked from the desk through nginx as Mainsail does."""
    body = desk.succeed("curl -sf 'http://printer/printer/objects/query?print_stats'")
    return json.loads(body)["result"]["status"]["print_stats"]["state"]


def wait_for_print(state):
    """Waits until the print is in this state."""
    desk.wait_until_succeeds(
        "curl -sf 'http://printer/printer/objects/query?print_stats'"
        f" | jq -e '.result.status.print_stats.state == \"{state}\"'",
        timeout=120,
    )


def start_print():
    """Starts test.gcode."""
    desk.wait_until_succeeds("curl -sf -X POST 'http://printer/printer/print/start?filename=test.gcode'", timeout=60)
    wait_for_print("printing")


def gcode(script):
    """Runs G-code through Moonraker's API."""
    desk.succeed(f"curl -sf -X POST -G http://printer/printer/gcode/script --data-urlencode {shlex.quote('script=' + script)}")


def switch_check(action, env=""):
    """Exit code and output of the checks that a switch runs first."""
    return printer.execute(f"{env} /etc/pre-switch-checks /run/current-system {action} 2>&1")


def promql(expr):
    """What the collector answers now."""
    expr = expr.replace("$printer", ".+").replace("$__rate_interval", "1m")
    body = desk.succeed(f"curl -sf http://127.0.0.1:9428/api/v1/query --data-urlencode {shlex.quote('query=' + expr)}")
    return json.loads(body)["data"]["result"]


def wait_for_series(expr, timeout=120):
    """Waits until the collector finds a series for the query."""
    expr = expr.replace("$printer", ".+").replace("$__rate_interval", "1m")
    desk.wait_until_succeeds(
        f"curl -sf http://127.0.0.1:9428/api/v1/query --data-urlencode {shlex.quote('query=' + expr)}"
        " | jq -e '.data.result | length > 0'",
        timeout=timeout,
    )


rules = {r["alert"]: r["expr"] for r in json.load(open(RULES))}

start_all()
desk.wait_for_unit("victoriametrics.service")
desk.succeed(f"ip addr add {STRANGER}/24 dev eth1")
printer.wait_for_unit("moonraker.service")
printer.wait_for_unit("nginx.service")

with subtest("Mainsail and Moonraker answer a trusted network through nginx, and nobody else"):
    desk.wait_until_succeeds("curl -sf http://printer/ | grep -qi mainsail", timeout=120)
    desk.wait_until_succeeds("curl -sf http://printer/server/info", timeout=120)
    for header in ("", "-H 'X-Real-IP: 127.0.0.1'", "-H 'X-Forwarded-For: 127.0.0.1'"):
        code = desk.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' --interface {STRANGER} {header} http://printer/server/info")
        assert code == "401", (header, code)

with subtest("Klipper gets ready with its microcontroller"):
    desk.wait_until_succeeds(
        "curl -sf http://printer/server/info | jq -e '.result.klippy_state == \"ready\"'", timeout=180
    )

with subtest("no print: a switch may go on, and no alert fires"):
    assert switch_check("switch")[0] == 0
    wait_for_series('klipper_klippy_state_info{state="ready", printer="printer"}')
    for name, expr in rules.items():
        assert promql(expr) == [], name

with subtest("a print runs: a switch is refused, one for the next boot is not"):
    # G4 waits. Klipper reads on between them, so a pause gets in.
    printer.succeed(
        "for i in $(seq 1200); do echo 'G4 P500'; done > /tmp/test.gcode",
        "install -o moonraker -g moonraker -m 644 /tmp/test.gcode /var/lib/moonraker/gcodes/test.gcode",
    )
    start_print()
    for action in ("switch", "test"):
        code, out = switch_check(action)
        assert code != 0 and "a print that is printing" in out, (action, code, out)
    assert switch_check("boot")[0] == 0
    wait_for_series("klipper_printing == 1")

with subtest("the Printers dashboard: each panel's query finds its series"):
    for panel in json.load(open(DASHBOARD))["panels"]:
        for target in panel["targets"]:
            wait_for_series(target["expr"])

with subtest("a paused print still refuses a switch, and it alerts"):
    gcode("PAUSE")
    wait_for_print("paused")
    code, out = switch_check("switch")
    assert code != 0 and "a print that is paused" in out, (code, out)
    wait_for_series(rules["PrintPaused"])
    assert promql(rules["PrintFailed"]) == []
    gcode("RESUME")
    wait_for_print("printing")

with subtest("Klipper stops mid-print: PrintFailed, and a switch may go on"):
    desk.succeed("curl -sf -X POST http://printer/printer/emergency_stop")
    wait_for_series(rules["PrintFailed"])
    failed = promql(rules["PrintFailed"])
    assert {r["metric"]["printer"] for r in failed} == {"printer"}, failed
    code, out = switch_check("switch")
    assert code == 0, (code, out, print_state())
    assert promql(rules["PrintPaused"]) == []

with subtest("a printer switched off after a cancelled print is no alert"):
    printer.succeed("systemctl restart klipper-mcu.service klipper.service")
    wait_for_series('klipper_klippy_state_info{state="ready"}')
    start_print()
    wait_for_series("klipper_printing == 1")
    gcode("CANCEL_PRINT")
    wait_for_print("cancelled")
    wait_for_series('klipper_print_state_info{state="cancelled"}')
    printer.succeed("systemctl stop klipper-mcu.service")
    wait_for_series('klipper_klippy_state_info{state=~"shutdown|error"}')
    assert promql(rules["PrintFailed"]) == []

with subtest("Mainsail's files are compressed, and a browser keeps the ones with a hash in their name"):
    asset = desk.succeed("curl -sf http://printer/ | grep -om1 '/assets/index-[^\"]*\\.js'").strip()
    headers = desk.succeed(f"curl -sf -o /dev/null -D - -H 'Accept-Encoding: gzip' http://printer{asset}").lower()
    assert "content-encoding: gzip" in headers, headers
    assert "immutable" in headers, headers
    headers = desk.succeed("curl -sf -o /dev/null -D - http://printer/").lower()
    assert "no-store" in headers, headers

with subtest("the small page is there"):
    desk.succeed(
        "curl -sfL http://printer/lite | grep -q 'src=\"lite.js\"'",
        "curl -sf http://printer/lite/lite.js | grep -q printer.objects.subscribe",
    )

with subtest("Planar has its own port, and Moonraker lets in the page of each printer and no other"):
    desk.succeed("curl -sf http://printer:4410/ | grep -q 'http://other.local:4410'")
    desk.succeed("curl -sf http://printer:4410/server/info | jq -e .result.klippy_connected")
    code = desk.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' --interface {STRANGER} http://printer:4410/server/info")
    assert code == "401", code
    for origin, allowed in {
        "http://printer:4410": True, "http://other:4410": True, "http://other.local:4410": True,
        "http://other:4411": False, "http://stranger:4410": False,
    }.items():
        headers = desk.succeed(f"curl -s -o /dev/null -D - -H 'Origin: {origin}' http://printer:4410/server/info").lower()
        assert (f"access-control-allow-origin: {origin}" in headers) == allowed, (origin, headers)

with subtest("the webcam starts when someone looks, and Mainsail knows it"):
    code = desk.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' --interface {STRANGER} http://printer/webcam/")
    assert code == "403", code
    code = desk.succeed(f"curl -s -o /dev/null -w '%{{http_code}}' --interface {STRANGER} http://printer:4410/webcam/")
    assert code == "403", code
    printer.fail("systemctl is-active ustreamer.service")
    desk.succeed(
        "curl -sf http://printer/server/webcams/list"
        " | jq -e '.result.webcams[0].snapshot_url == \"/webcam/?action=snapshot\"'"
    )
    # ff d8 starts a JPEG.
    desk.wait_until_succeeds(
        "curl -sf -m 20 'http://printer/webcam/?action=snapshot' -o /tmp/snapshot"
        " && head -c 2 /tmp/snapshot | od -An -tx1 | grep -q 'ff d8'",
        timeout=120,
    )
    printer.succeed("systemctl is-active ustreamer.service")
    desk.succeed(
        "curl -sf -m 20 'http://printer:4410/webcam/?action=snapshot' -o /tmp/snapshot-planar"
        " && head -c 2 /tmp/snapshot-planar | od -An -tx1 | grep -q 'ff d8'"
    )

with subtest("what the backup lists is there"):
    printer.succeed("test -f /var/lib/moonraker/config/printer.cfg", "test -f /var/lib/moonraker/database/moonraker-sql.db")
