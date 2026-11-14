"""App Store Connect API for Cursive's TestFlight builds (2026-11-14). Uses the API key named in
the gitignored scripts/appstoreconnect.env; the .p8 is read only to sign a short-lived token.
Development tooling only, never part of the app. Run with:
    uv run --no-project --with 'pyjwt[crypto]' python scripts/asc.py <command> [...]
Commands:
    builds                       the app's builds, newest first, with processing state
    what-to-test <build> <text>  set a build's "What to Test" (en-US)
    groups                       beta groups (internal and external) and their testers
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import jwt

BUNDLE_ID = "net.willis936.Cursive"
API = "https://api.appstoreconnect.apple.com/v1"


def config() -> dict:
    env = Path(__file__).with_name("appstoreconnect.env").read_text()
    values = dict(re.findall(r'^(\w+)="?([^"\n]*)"?$', env, re.M))
    values["ASC_KEY_PATH"] = os.path.expandvars(values["ASC_KEY_PATH"])
    return values


def token(cfg: dict) -> str:
    now = int(time.time())
    return jwt.encode(
        {"iss": cfg["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        Path(cfg["ASC_KEY_PATH"]).read_text(), algorithm="ES256", headers={"kid": cfg["ASC_KEY_ID"]},
    )


def call(method: str, path: str, body: dict | None = None) -> dict:
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {token(config())}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {path}: {e.code} {e.read().decode()[:500]}")


def app_id() -> str:
    apps = call("GET", f"/apps?filter[bundleId]={BUNDLE_ID}")["data"]
    return apps[0]["id"]


def build_id(number: str) -> str:
    builds = call("GET", f"/builds?filter[app]={app_id()}&filter[version]={number}")["data"]
    if not builds:
        sys.exit(f"no build {number}")
    return builds[0]["id"]


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "builds":
        res = call("GET", f"/builds?filter[app]={app_id()}&sort=-uploadedDate&limit=10&include=preReleaseVersion")
        versions = {v["id"]: v["attributes"]["version"] for v in res.get("included", [])}
        for b in res["data"]:
            a = b["attributes"]
            v = versions.get(b["relationships"]["preReleaseVersion"]["data"]["id"], "?")
            print(f"{v} ({a['version']}): {a['processingState']}, uploaded {a['uploadedDate']}, expires {a['expirationDate']}")
    elif cmd == "what-to-test":
        bid = build_id(args[0])
        locs = call("GET", f"/builds/{bid}/betaBuildLocalizations")["data"]
        en = next((l for l in locs if l["attributes"]["locale"] == "en-US"), None)
        if en:
            call("PATCH", f"/betaBuildLocalizations/{en['id']}", {"data": {
                "type": "betaBuildLocalizations", "id": en["id"], "attributes": {"whatsNew": args[1]}}})
        else:
            call("POST", "/betaBuildLocalizations", {"data": {
                "type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": args[1]},
                "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}})
        print(f"What to Test set for build {args[0]}")
    elif cmd == "groups":
        for g in call("GET", f"/apps/{app_id()}/betaGroups")["data"]:
            a = g["attributes"]
            testers = call("GET", f"/betaGroups/{g['id']}/betaTesters")["data"]
            kind = "internal" if a["isInternalGroup"] else "external"
            print(f"{a['name']} ({kind}): {len(testers)} testers")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
