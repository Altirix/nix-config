# mcp-probe <base url> <targets.json> <out.prom>
# Opens an MCP session on each endpoint through agentgateway, lists its tools and ends the session, and asks each
# hub's scope check about a request without a key. Writes the results as Prometheus text (whole, then renamed) and one
# line per target to stdout (the journal).
# targets.json: {"endpoints": [{"site", "target", "prefix"}], "hubs": [{"site", "hub", "check"}]}. Exits 0 when
# targets are down: the metrics say so.
import json
import os
import sys
import time
import urllib.parse
import http.client
from concurrent.futures import ThreadPoolExecutor

# The probe's name for the servers. agentgateway names it mcp-probe on the probe's own listener.
USER = "mcp-probe"
TIMEOUT = 60


def read(res, want):
    """The JSON-RPC answer with id `want`, from a JSON body or an SSE stream."""
    if res.getheader("Content-Type", "").startswith("application/json"):
        return json.loads(res.read())
    for line in res:
        line = line.decode().rstrip("\r\n")
        if line.startswith("data:"):
            message = json.loads(line[5:])
            if message.get("id") == want:
                return message
    raise RuntimeError("stream ended without an answer")


def probe(base, prefix):
    """Number of tools the endpoint lists. Raises on any HTTP or JSON-RPC error."""
    url = urllib.parse.urlsplit(base)
    headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}

    def post(message):
        conn = http.client.HTTPConnection(url.hostname, url.port, timeout=TIMEOUT)
        conn.request("POST", prefix, json.dumps(message), headers)
        res = conn.getresponse()
        if res.status not in (200, 202):
            raise RuntimeError(f"{message.get('method')}: HTTP {res.status}")
        return conn, res

    def request(id_, method, params):
        conn, res = post({"jsonrpc": "2.0", "id": id_, "method": method, "params": params})
        session = res.getheader("Mcp-Session-Id")
        answer = read(res, id_)
        conn.close()
        if "error" in answer:
            raise RuntimeError(f"{method}: {answer['error']}")
        return session, answer["result"]

    session, init = request(1, "initialize", {
        "protocolVersion": "2025-06-18",
        "capabilities": {},
        "clientInfo": {"name": USER, "version": "1"},
    })
    if session:
        headers["Mcp-Session-Id"] = session
    headers["MCP-Protocol-Version"] = init["protocolVersion"]
    conn, res = post({"jsonrpc": "2.0", "method": "notifications/initialized"})
    res.read()
    conn.close()
    tools = []
    cursor = None
    for id_ in range(2, 100):
        _, result = request(id_, "tools/list", {"cursor": cursor} if cursor else {})
        tools += result.get("tools", [])
        cursor = result.get("nextCursor")
        if not cursor:
            break
    # End the session, rather than leave it to the server's idle timeout.
    if session:
        conn = http.client.HTTPConnection(url.hostname, url.port, timeout=TIMEOUT)
        conn.request("DELETE", prefix, headers=headers)
        conn.getresponse().read()
        conn.close()
    return len(tools)


def check_hub(url):
    """Raises unless the hub's check answers a request without a key with 401, as it does when it is up."""
    url = urllib.parse.urlsplit(url)
    conn = http.client.HTTPConnection(url.hostname, url.port, timeout=TIMEOUT)
    conn.request("GET", url.path, headers={"X-Original-Uri": "/"})
    res = conn.getresponse()
    res.read()
    conn.close()
    if res.status != 401:
        raise RuntimeError(f"HTTP {res.status}, not 401")


def run_hub(hub):
    start = time.monotonic()
    try:
        check_hub(hub["check"])
        error = None
    # Any failure is a down hub.
    except Exception as e:
        error = f"{type(e).__name__}: {e}"
    return hub, time.monotonic() - start, error


def run(base, target):
    start = time.monotonic()
    try:
        tools, error = probe(base, target["prefix"]), None
    # Any failure is a down target.
    except Exception as e:
        tools, error = 0, f"{type(e).__name__}: {e}"
    return target, tools, time.monotonic() - start, error


def main():
    base, targets_file, out = sys.argv[1:4]
    with open(targets_file) as f:
        targets = json.load(f)
    with ThreadPoolExecutor(max_workers=8) as pool:
        results = list(pool.map(lambda t: run(base, t), targets["endpoints"]))
        hubs = list(pool.map(run_hub, targets["hubs"]))

    families = {
        "mcp_probe_up": ("Whether the endpoint answered initialize and tools/list.", lambda tools, seconds, error: 0 if error else 1),
        "mcp_probe_tools": ("Number of tools the endpoint lists, 0 when it is down.", lambda tools, seconds, error: tools),
        "mcp_probe_seconds": ("Time the whole probe of the endpoint took.", lambda tools, seconds, error: f"{seconds:.3f}"),
    }
    lines = []
    for name, (help_, value) in families.items():
        lines += [f"# HELP {name} {help_}", f"# TYPE {name} gauge"]
        for target, tools, seconds, error in results:
            lines.append(f'{name}{{site="{target["site"]}",target="{target["target"]}"}} {value(tools, seconds, error)}')
    lines += ["# HELP mcp_probe_hub_up Whether the hub's scope check answered a request without a key with 401.",
              "# TYPE mcp_probe_hub_up gauge"]
    for hub, _seconds, error in hubs:
        lines.append(f'mcp_probe_hub_up{{site="{hub["site"]}",hub="{hub["hub"]}"}} {0 if error else 1}')
    lines += [
        "# HELP mcp_probe_last_run_timestamp_seconds When the probe last finished.",
        "# TYPE mcp_probe_last_run_timestamp_seconds gauge",
        f"mcp_probe_last_run_timestamp_seconds {time.time():.0f}",
    ]
    for target, tools, seconds, error in results:
        status = f"down: {error}" if error else f"up, {tools} tools"
        print(f"{target['site']} {target['target']}: {status} in {seconds:.1f}s", flush=True)
    for hub, seconds, error in hubs:
        status = f"down: {error}" if error else "up"
        print(f"{hub['site']} hub {hub['hub']}: {status} in {seconds:.1f}s", flush=True)
    with open(f"{out}.tmp", "w") as f:
        f.write("\n".join(lines) + "\n")
    os.replace(f"{out}.tmp", out)


main()
