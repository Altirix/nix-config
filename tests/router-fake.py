"""A stand-in for RouterOS' REST API, for tests/router.sh: the two lists homelab-router manages, as the provider uses them.

router-fake.py <lists.json> <port>. The lists are kept in the file, which is written again after every change, so the
test reads the router's state from it. Items get ids the way RouterOS gives them ("*3E9").
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qsl, urlparse

STORE = Path(sys.argv[1])
DATA = json.loads(STORE.read_text())
NEXT = [1000]


def save():
    STORE.write_text(json.dumps(DATA, indent=1))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body):
        raw = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def handle_any(self):
        url = urlparse(self.path)
        length = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(length)) if length else {}
        path = url.path.removeprefix("/rest/")
        if path == "system/resource":
            return self.reply(200, {"version": "7.24.2 (stable)"})
        for menu, items in DATA.items():
            if path == menu and self.command == "GET":
                query = dict(parse_qsl(url.query))
                return self.reply(200, [i for i in items if all(i.get(k) == v for k, v in query.items())])
            if path == menu and self.command == "PUT":
                NEXT[0] += 1
                before = body.pop("place-before", None)
                item = {".id": f"*{NEXT[0]:X}", **{k: str(v) for k, v in body.items()}}
                at = next((n for n, i in enumerate(items) if i[".id"] == before), len(items))
                items.insert(at, item)
                save()
                return self.reply(201, item)
            if path == menu + "/move" and self.command == "POST":
                # The items in `numbers` go above `destination`, in the order given.
                moved = [next(i for i in items if i[".id"] == number) for number in body["numbers"].split(",")]
                for item in moved:
                    items.remove(item)
                at = next(n for n, i in enumerate(items) if i[".id"] == body["destination"])
                items[at:at] = moved
                save()
                return self.reply(200, [])
            if path.startswith(menu + "/"):
                item = next((i for i in items if i[".id"] == path[len(menu) + 1:]), None)
                if item is None:
                    break
                if self.command == "PATCH":
                    # RouterOS only places a rule when it is added.
                    if "place-before" in body:
                        return self.reply(400, {"error": 400, "message": "unknown parameter place-before"})
                    item.update({k: str(v) for k, v in body.items()})
                    save()
                elif self.command == "DELETE":
                    items.remove(item)
                    save()
                    return self.reply(204, None)
                return self.reply(200, item)
        return self.reply(404, {"error": 404, "message": "Not Found"})

    do_GET = do_PUT = do_PATCH = do_DELETE = do_POST = handle_any


HTTPServer(("127.0.0.1", int(sys.argv[2])), Handler).serve_forever()
