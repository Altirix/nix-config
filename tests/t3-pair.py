"""Pair with a T3 Code server as its web app does, then ask for its config over the websocket.

usage: t3-pair.py BASE_URL TOKEN    (BASE_URL like https://code.example.com, TOKEN from `t3 auth pairing create`,
                                    or - to skip pairing and only try the websocket)
Prints the environment id from the config snapshot. Exits non-zero if pairing or the websocket fails.
"""
import json
import ssl
import sys
import urllib.request
from http.cookiejar import CookieJar

from websockets.sync.client import connect

base, token = sys.argv[1].rstrip("/"), sys.argv[2]
if not base.startswith(("http://", "https://")):
    sys.exit(f"not an http(s) URL: {base}")
# The test's front door has a self-signed certificate.
tls = ssl.create_default_context()
tls.check_hostname = False
tls.verify_mode = ssl.CERT_NONE

NO_PAIRING = "-"

jar = CookieJar()
if token != NO_PAIRING:
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar), urllib.request.HTTPSHandler(context=tls))
    body = json.dumps({"credential": token}).encode()
    # The scheme is checked above.
    request = urllib.request.Request(f"{base}/api/auth/browser-session", data=body, headers={"content-type": "application/json"})  # noqa: S310
    with opener.open(request) as response:
        assert json.load(response)["authenticated"], "pairing refused"
cookie = "; ".join(f"{c.name}={c.value}" for c in jar)

ws_url = base.replace("http", "ws", 1) + "/ws?clientSurface=web&orchestrationProtocol=2"
with connect(ws_url, additional_headers={"Cookie": cookie, "Origin": base},
             ssl=tls if ws_url.startswith("wss") else None, open_timeout=10) as ws:
    ws.send(json.dumps({"_tag": "Request", "id": 0, "tag": "subscribeServerConfig", "payload": {}, "headers": []}))
    for _ in range(20):
        message = json.loads(ws.recv(timeout=10))
        for value in message.get("values", []):
            if value.get("type") == "snapshot":
                print(value["config"]["environment"]["environmentId"])
                sys.exit(0)
sys.exit("no config snapshot on the websocket")
