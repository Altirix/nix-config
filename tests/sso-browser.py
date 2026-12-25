"""A browser for tests/sso.nix, without scripts, as Kanidm's pages work without them.

sso-browser enrol <reset link> <password>    sets a person's password through the link they are sent
sso-browser open <url> <name> <password>     opens the page, signing in on the way where it is asked to

`open` prints where it ended as JSON: { url, status, body, pages }, pages being the paths of the forms it filled in.
It stops at a redirect to /callback, an app's own, or to a phone app's scheme: nothing serves those here.
"""
import json
import sys
from html.parser import HTMLParser
from urllib.parse import urljoin, urlsplit

import requests


class Form(HTMLParser):
    """The first form of a page: its action and fields."""

    def __init__(self, page):
        super().__init__()
        self.action = None
        self.fields = {}
        self.done = False
        self.feed(page)

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if self.done:
            return
        if tag == "form":
            self.action = attrs.get("action")
        elif self.action and tag == "input" and attrs.get("name") and attrs.get("type") != "checkbox":
            self.fields[attrs["name"]] = attrs.get("value") or ""

    def handle_endtag(self, tag):
        self.done = self.done or tag == "form"


def enrol(session, link, password):
    session.get(link).raise_for_status()
    fields = {"new_password": password, "new_password_check": password}
    for path, data in (("/ui/reset/add_password", fields), ("/ui/api/cu_commit", {})):
        session.post(urljoin(link, path), data=data, headers={"HX-Request": "true"}).raise_for_status()


def browse(session, url, name, password):
    pages = []
    answer = session.get(url, allow_redirects=False)
    for _ in range(30):
        if answer.is_redirect:
            url = urljoin(answer.url, answer.headers["Location"])
            if urlsplit(url).path == "/callback" or urlsplit(url).scheme not in ("http", "https"):
                return {"url": url, "status": answer.status_code, "body": "", "pages": pages}
            answer = session.get(url, allow_redirects=False)
            continue
        form = Form(answer.text)
        if not form.action or answer.status_code != 200 or form.action in pages:
            return {"url": answer.url, "status": answer.status_code, "body": answer.text, "pages": pages}
        pages.append(form.action)
        known = {"username": name, "password": password if form.action.endswith("/pw") else ""}
        data = {k: known.get(k, v) for k, v in form.fields.items()}
        answer = session.post(urljoin(answer.url, form.action), data=data, allow_redirects=False)
    sys.exit(f"no end to the redirects, last {url}")


with requests.Session() as browser:
    match sys.argv[1:]:
        case ["enrol", link, password]:
            enrol(browser, link, password)
        case ["open", url, name, password]:
            print(json.dumps(browse(browser, url, name, password)))
        case _:
            sys.exit(__doc__)
