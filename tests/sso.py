# The script of tests/sso.nix.
import base64
import hashlib
import json
import re
import shlex
from urllib.parse import parse_qs, urlencode, urlsplit

PASSWORD = "a long passphrase for the test"  # noqa: S105
VERIFIER = "sso-test-verifier-" + "0" * 32


def kanidm(command, password=""):
    """One command of idm_admin's on the server, over loopback as provisioning does."""
    env = "KANIDM_URL=https://auth.test:8443 KANIDM_NAME=idm_admin KANIDM_ACCEPT_INVALID_CERTS=true"
    return auth.succeed(f"{env} KANIDM_PASSWORD={password} kanidm {command}")


def visit(url, name):
    """Where a browser without a session ends when `name` opens the page."""
    end = json.loads(client.succeed(shlex.join(["sso-browser", "open", url, name, PASSWORD])))
    print({**end, "body": end["body"][:200]})
    return end


def authorize(client_id, redirect, scope):
    challenge = base64.urlsafe_b64encode(hashlib.sha256(VERIFIER.encode()).digest()).decode().rstrip("=")
    return "https://auth.test/ui/oauth2?" + urlencode({
        "response_type": "code",
        "client_id": client_id,
        "redirect_uri": redirect,
        "scope": scope,
        "state": "s",
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    })


def redeem(client_id, redirect, end, secret=""):
    """The tokens for the code that the browser ended with."""
    form = urlencode({
        "grant_type": "authorization_code",
        "client_id": client_id,
        "redirect_uri": redirect,
        "code_verifier": VERIFIER,
        "code": parse_qs(urlsplit(end["url"]).query)["code"][0],
    })
    return json.loads(client.succeed(f"curl -ksS --fail-with-body {secret} -d '{form}' https://auth.test/oauth2/token"))


def claims(token):
    part = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))


start_all()
auth.wait_for_unit("kanidm.service")
auth.wait_for_open_port(8443)
edge.wait_for_unit("nginx.service")
edge.wait_for_open_port(443)

with subtest("people set a password through the link that idm_admin sends them"):
    kanidm("login", "$(cat /run/secrets/kanidm-idm-admin-password)")
    # A password alone: the default wants a second factor with it.
    kanidm("group account-policy credential-type-minimum idm_all_persons any")
    for name in ("alice", "bob"):
        link = re.search(r"https://auth\.test\S*/ui/reset\?token=\S+", kanidm(f"person credential create-reset-token {name}"))[0]
        client.succeed(shlex.join(["sso-browser", "enrol", link.replace(":8443", ""), PASSWORD]))

# oauth2-proxy exits until the issuer answers, and restarts.
edge.wait_until_succeeds("curl -sSf -o /dev/null https://auth.test/oauth2/openid/edge-app/.well-known/openid-configuration", timeout=120)
client.wait_until_succeeds("curl -ksS -o /dev/null -w '%{http_code}' https://app.test/oauth2/start | grep -qx 302", timeout=120)

with subtest("sso: a member of the site's group signs in, sees no consent page and lands on the page asked for"):
    end = visit("https://app.test/private?x=1", "alice")
    assert (end["url"], end["status"]) == ("https://app.test/private?x=1", 200), end
    # The short name, not alice@auth.test.
    assert end["body"] == "/private?x=1 user=[alice]", end
    assert end["pages"] == ["/ui/login/begin", "/ui/login/pw"], end

with subtest("sso: someone outside the group signs in and gets no further"):
    end = visit("https://app.test/private", "bob")
    assert end["pages"] == ["/ui/login/begin", "/ui/login/pw"], end
    assert urlsplit(end["url"]).hostname == "auth.test" and "Access Denied" in end["body"], end

with subtest("app: a client with a secret of its own, which gets the person's groups"):
    redirect = "https://own.test/callback"
    end = visit(authorize("own", redirect, "openid groups"), "alice")
    assert end["url"].startswith(f"{redirect}?") and end["pages"] == ["/ui/login/begin", "/ui/login/pw"], end
    token = claims(redeem("own", redirect, end, "-u own:sso-test-own-client-secret")["id_token"])
    assert token["aud"] == "own" and "own_users@auth.test" in token["groups"], token

with subtest("mcp: Claude Code signs in without a secret, asked for consent, and gets the scopes of its profile"):
    client.succeed("curl -ksSf https://auth.test/.well-known/oauth-authorization-server/oauth2/openid/mcp | grep -qF https://auth.test/oauth2/openid/mcp")
    redirect = "http://localhost:7777/callback"
    end = visit(authorize("mcp", redirect, "openid sb sb:clock"), "alice")
    assert end["url"].startswith(f"{redirect}?") and end["pages"][-1] == "/ui/oauth2/consent", end
    answer = redeem("mcp", redirect, end)
    token = claims(answer["access_token"])
    assert token["iss"] == "https://auth.test/oauth2/openid/mcp" and token["aud"] == "mcp", token
    assert set(answer["scope"].split()) == {"openid", "sb", "sb:clock"}, answer["scope"]
    end = visit(authorize("mcp", redirect, "openid sb"), "bob")
    assert "code=" not in end["url"] and "Access Denied" in end["body"], end

with subtest("a restart provisions again and keeps the people's passwords"):
    auth.succeed("systemctl restart kanidm.service")
    auth.wait_for_open_port(8443)
    end = visit("https://app.test/again", "alice")
    assert end["body"] == "/again user=[alice]" and end["pages"] == ["/ui/login/begin", "/ui/login/pw"], end
