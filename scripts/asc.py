"""App Store Connect API for Cursive's TestFlight builds (2026-11-14). Uses the API key named in
the gitignored scripts/appstoreconnect.env; the .p8 is read only to sign a short-lived token.
Development tooling only, never part of the app. Run with:
    uv run --no-project --with 'pyjwt[crypto]' python scripts/asc.py <command> [...]
Commands:
    builds                       the app's builds, newest first, with processing state
    what-to-test <build> <text> [<version>]  set a build's "What to Test" (en-US)
    groups                       beta groups (internal and external) and their testers
    profiles <name>...           install the named, active App Store provisioning profiles where
                                 Xcode looks (a new Mac or CI runner; read-only on the account).
                                 Xcode's -allowProvisioningUpdates doesn't download them: it only
                                 fetches profiles it manages (2026-11-28, on the CI machine)
    media <dir> <kind>           replace the App Store version's screenshots and preview for one
                                 device size (kind: iphone or ipad) with <dir>/*.png and preview.mp4,
                                 made by scripts/app-store-media.sh
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations
import base64
import hashlib
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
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


def build_id(number: str, marketing_version: str | None = None) -> str:
    query = f"/builds?filter[app]={app_id()}&filter[version]={number}"
    if marketing_version:
        query += f"&filter[preReleaseVersion.version]={urllib.parse.quote(marketing_version)}"
    builds = call("GET", query)["data"]
    if not builds:
        suffix = f" for {marketing_version}" if marketing_version else ""
        sys.exit(f"no build {number}{suffix}")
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
        bid = build_id(args[0], args[2] if len(args) > 2 else None)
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
    elif cmd == "profiles":
        install_profiles(args)
    elif cmd == "media":
        upload_media(Path(args[0]), args[1])
    else:
        sys.exit(__doc__)


def install_profiles(names: list[str]) -> None:
    folder = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    folder.mkdir(parents=True, exist_ok=True)
    for name in names:
        found = [p for p in call("GET", f"/profiles?filter[name]={urllib.parse.quote(name)}&limit=20")["data"]
                 if p["attributes"]["name"] == name]
        active = [p for p in found if p["attributes"]["profileState"] == "ACTIVE"]
        if not active:
            sys.exit(f"{name}: no active profile ({', '.join(p['attributes']['profileState'] for p in found) or 'none'})")
        for p in active:
            a = p["attributes"]
            (folder / f"{a['uuid']}.mobileprovision").write_bytes(base64.b64decode(a["profileContent"]))
            print(f"{name}: installed ({a['profileType']}, expires {a['expirationDate'][:10]})")


# Display types for the sizes App Store Connect requires; smaller devices are scaled from these.
SCREENSHOT_TYPES = {"iphone": "APP_IPHONE_67", "iphone63": "APP_IPHONE_61", "duo": "APP_IPHONE_DUO",
                    "ipad": "APP_IPAD_PRO_3GEN_129"}
PREVIEW_TYPES = {"iphone": "IPHONE_67", "iphone63": "IPHONE_61", "duo": "IPHONE_DUO", "ipad": "IPAD_PRO_3GEN_129"}


def upload_file(kind: str, parent_rel: str, parent_type: str, parent_id: str, path: Path) -> None:
    """Reserve, upload in the parts App Store Connect asks for, then commit with the checksum."""
    data = path.read_bytes()
    res = call("POST", f"/{kind}", {"data": {"type": kind, "attributes": {
        "fileName": path.name, "fileSize": len(data)},
        "relationships": {parent_rel: {"data": {"type": parent_type, "id": parent_id}}}}})["data"]
    for op in res["attributes"]["uploadOperations"]:
        part = data[op["offset"]:op["offset"] + op["length"]]
        req = urllib.request.Request(op["url"], data=part, method=op["method"],
                                     headers={h["name"]: h["value"] for h in op["requestHeaders"]})
        urllib.request.urlopen(req).read()
    call("PATCH", f"/{kind}/{res['id']}", {"data": {"type": kind, "id": res["id"], "attributes": {
        "uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
    print(f"uploaded {path.name}")


def upload_media(folder: Path, device: str) -> None:
    version = call("GET", f"/apps/{app_id()}/appStoreVersions")["data"][0]
    loc = next(l for l in call("GET", f"/appStoreVersions/{version['id']}/appStoreVersionLocalizations")["data"]
               if l["attributes"]["locale"] == "en-US")
    # Screenshots: the set for this size, emptied, then the PNGs in name order.
    shot_type = SCREENSHOT_TYPES[device]
    sets = call("GET", f"/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")["data"]
    shot_set = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == shot_type), None)
    if shot_set is None:
        shot_set = call("POST", "/appScreenshotSets", {"data": {"type": "appScreenshotSets",
            "attributes": {"screenshotDisplayType": shot_type},
            "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}}}})["data"]
    for old in call("GET", f"/appScreenshotSets/{shot_set['id']}/appScreenshots")["data"]:
        call("DELETE", f"/appScreenshots/{old['id']}")
    for png in sorted(folder.glob("*.png")):
        upload_file("appScreenshots", "appScreenshotSet", "appScreenshotSets", shot_set["id"], png)
    # The preview video.
    video = folder / "preview.mp4"
    if video.exists():
        preview_type = PREVIEW_TYPES[device]
        sets = call("GET", f"/appStoreVersionLocalizations/{loc['id']}/appPreviewSets")["data"]
        preview_set = next((s for s in sets if s["attributes"]["previewType"] == preview_type), None)
        if preview_set is None:
            preview_set = call("POST", "/appPreviewSets", {"data": {"type": "appPreviewSets",
                "attributes": {"previewType": preview_type},
                "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}}}})["data"]
        for old in call("GET", f"/appPreviewSets/{preview_set['id']}/appPreviews")["data"]:
            call("DELETE", f"/appPreviews/{old['id']}")
        upload_file("appPreviews", "appPreviewSet", "appPreviewSets", preview_set["id"], video)


if __name__ == "__main__":
    main()
