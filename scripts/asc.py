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
    create-profile <bundle_id> <name> [--development] [--register-name <name>] [--no-app-group]
                                 create and install a provisioning profile for <bundle_id>,
                                 optionally registering the bundle ID and verifying the
                                 group.net.willis936.cursive App Group entitlement by default
    asset-packs <dist_dir> [--force]
                                 upload all *.aar Apple-hosted Managed Background Assets in
                                 <dist_dir>, wait for COMPLETE, and print release states
    share-beta <build> <group>... [--version <marketing_version>]
                                 attach a build to the named beta groups and submit for external
                                 Beta App Review when an external group is included
    sync-testflight-localizations <json_path> [<build_number> [<marketing_version>]]
                                 upsert betaAppLocalizations (and betaBuildLocalizations when a
                                 build number is given) for every locale in <json_path>
    sync-store-localizations <json_path> [--version <marketing_version>]
                                 upsert appInfoLocalizations and appStoreVersionLocalizations for
                                 every locale in <json_path> when the target version is editable
    media <dir> <kind> [--locale <asc_locale>] [--version <marketing_version>]
                                 replace the App Store version's screenshots and preview for one
                                 device size (kind: iphone, iphone63, duo, or ipad) and locale
                                 (default en-US) with <dir>/*.png and preview.mp4, made by
                                 scripts/app-store-media.sh
    media-all <root_dir> [--version <marketing_version>] [--locales <csv>]
                                 upload <root_dir>/<locale>/<kind>/ for every locale and device
                                 directory containing PNG screenshots
"""

from __future__ import annotations  # Python 3.9 (macOS's own python3) reads the annotations
import base64
import hashlib
import json
import os
import plistlib
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import jwt

BUNDLE_ID = "net.willis936.Cursive"
APP_GROUP_ID = "group.net.willis936.cursive"
API = "https://api.appstoreconnect.apple.com/v1"


def config() -> dict:
    env_path = Path(os.environ.get("ASC_ENV_PATH") or Path(__file__).with_name("appstoreconnect.env"))
    env = env_path.read_text()
    values = dict(re.findall(r'^(\w+)="?([^"\n]*)"?$', env, re.M))
    values["ASC_KEY_PATH"] = os.path.expandvars(values["ASC_KEY_PATH"])
    return values


def token(cfg: dict) -> str:
    now = int(time.time())
    return jwt.encode(
        {"iss": cfg["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        Path(cfg["ASC_KEY_PATH"]).read_text(), algorithm="ES256", headers={"kid": cfg["ASC_KEY_ID"]},
    )


def call_raw(method: str, path: str, body: dict | None = None) -> tuple[int, dict]:
    url = path if path.startswith("http") else API + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {token(config())}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return r.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            payload = json.loads(raw) if raw else {}
        except json.JSONDecodeError:
            payload = {"raw": raw[:500]}
        return e.code, payload


def call(method: str, path: str, body: dict | None = None) -> dict:
    status, payload = call_raw(method, path, body)
    if status >= 400:
        sys.exit(f"{method} {path}: {status} {json.dumps(payload)[:500]}")
    return payload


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
    elif cmd == "create-profile":
        development = False
        require_app_group = True
        register_name = None
        positional = []
        idx = 0
        while idx < len(args):
            if args[idx] == "--development":
                development = True
                idx += 1
            elif args[idx] == "--no-app-group":
                require_app_group = False
                idx += 1
            elif args[idx] == "--register-name" and idx + 1 < len(args):
                register_name = args[idx + 1]
                idx += 2
            else:
                positional.append(args[idx])
                idx += 1
        if len(positional) != 2:
            sys.exit(
                "usage: create-profile <bundle_id> <name> "
                "[--development] [--register-name <name>] [--no-app-group]"
            )
        create_profile(
            positional[0],
            positional[1],
            development=development,
            register_name=register_name,
            require_app_group=require_app_group,
        )
    elif cmd == "asset-packs":
        force = "--force" in args
        positional = [arg for arg in args if arg != "--force"]
        if len(positional) != 1:
            sys.exit("usage: asset-packs <dist_dir> [--force]")
        upload_asset_packs(Path(positional[0]), force=force)
    elif cmd == "share-beta":
        marketing_version = None
        positional: list[str] = []
        idx = 0
        while idx < len(args):
            if args[idx] == "--version" and idx + 1 < len(args):
                marketing_version = args[idx + 1]
                idx += 2
            else:
                positional.append(args[idx])
                idx += 1
        if len(positional) < 2:
            sys.exit("usage: share-beta <build> <group>... [--version <marketing_version>]")
        share_beta(positional[0], positional[1:], marketing_version=marketing_version)
    elif cmd == "sync-testflight-localizations":
        if not (1 <= len(args) <= 3):
            sys.exit("usage: sync-testflight-localizations <json_path> [<build_number> [<marketing_version>]]")
        sync_testflight_localizations(
            Path(args[0]),
            args[1] if len(args) >= 2 else None,
            args[2] if len(args) >= 3 else None,
        )
    elif cmd == "sync-store-localizations":
        marketing_version = None
        positional = []
        idx = 0
        while idx < len(args):
            if args[idx] == "--version" and idx + 1 < len(args):
                marketing_version = args[idx + 1]
                idx += 2
            else:
                positional.append(args[idx])
                idx += 1
        if len(positional) != 1:
            sys.exit("usage: sync-store-localizations <json_path> [--version <marketing_version>]")
        sync_store_localizations(Path(positional[0]), marketing_version=marketing_version)
    elif cmd == "media":
        locale = "en-US"
        marketing_version = None
        positional = []
        idx = 0
        while idx < len(args):
            if args[idx] == "--locale" and idx + 1 < len(args):
                locale = args[idx + 1]
                idx += 2
            elif args[idx] == "--version" and idx + 1 < len(args):
                marketing_version = args[idx + 1]
                idx += 2
            else:
                positional.append(args[idx])
                idx += 1
        if len(positional) != 2:
            sys.exit("usage: media <dir> <kind> [--locale <asc_locale>] [--version <marketing_version>]")
        upload_media(Path(positional[0]), positional[1], locale=locale, marketing_version=marketing_version)
    elif cmd == "media-all":
        marketing_version = None
        locales_filter: list[str] | None = None
        positional = []
        idx = 0
        while idx < len(args):
            if args[idx] == "--version" and idx + 1 < len(args):
                marketing_version = args[idx + 1]
                idx += 2
            elif args[idx] == "--locales" and idx + 1 < len(args):
                locales_filter = [item.strip() for item in args[idx + 1].split(",") if item.strip()]
                idx += 2
            else:
                positional.append(args[idx])
                idx += 1
        if len(positional) != 1:
            sys.exit("usage: media-all <root_dir> [--version <marketing_version>] [--locales <csv>]")
        upload_media_all(Path(positional[0]), marketing_version=marketing_version, locales=locales_filter)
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


def create_profile(
    bundle_identifier: str,
    profile_name: str,
    development: bool = False,
    register_name: str | None = None,
    require_app_group: bool = True,
) -> None:
    found = call("GET", f"/bundleIds?filter[identifier]={urllib.parse.quote(bundle_identifier)}")["data"]
    if not found:
        if not register_name:
            sys.exit(f"bundle ID not found: {bundle_identifier}")
        created = call("POST", "/bundleIds", {"data": {
            "type": "bundleIds",
            "attributes": {
                "identifier": bundle_identifier,
                "name": register_name,
                "platform": "UNIVERSAL",
            },
        }})["data"]
        bid = created["id"]
        print(f"registered bundle ID {bundle_identifier} ({bid})")
    else:
        bid = found[0]["id"]
    certs = call("GET", "/certificates?limit=50")["data"]
    wanted_types = ("DEVELOPMENT", "IOS_DEVELOPMENT") if development else ("DISTRIBUTION", "IOS_DISTRIBUTION")
    cert = next((c for c in certs if c["attributes"]["certificateType"] in wanted_types), None)
    if cert is None:
        sys.exit(f"no certificate of type {wanted_types}")
    existing = [p for p in call("GET", f"/profiles?filter[name]={urllib.parse.quote(profile_name)}&limit=20")["data"]
                if p["attributes"]["name"] == profile_name]
    for old in existing:
        old_id = old["id"]
        call("DELETE", f"/profiles/{old_id}")
    profile_type = "IOS_APP_DEVELOPMENT" if development else "IOS_APP_STORE"
    relationships: dict = {
        "bundleId": {"data": {"type": "bundleIds", "id": bid}},
        "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]},
    }
    if development:
        devices = call("GET", "/devices?filter[status]=ENABLED&limit=50")["data"]
        relationships["devices"] = {"data": [{"type": "devices", "id": d["id"]} for d in devices]}
    prof = call("POST", "/profiles", {"data": {
        "type": "profiles",
        "attributes": {"name": profile_name, "profileType": profile_type},
        "relationships": relationships,
    }})["data"]
    pid = prof["id"]
    raw = base64.b64decode(prof["attributes"]["profileContent"])
    plist = plistlib.loads(raw[raw.find(b"<?xml"):raw.find(b"</plist>") + 8])
    groups = plist.get("Entitlements", {}).get("com.apple.security.application-groups", [])
    if require_app_group and APP_GROUP_ID not in groups:
        call("DELETE", f"/profiles/{pid}")
        sys.exit(
            f"{profile_name}: missing {APP_GROUP_ID} in com.apple.security.application-groups "
            f"(got {groups}); deleted incomplete profile {pid}"
        )
    folder = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    folder.mkdir(parents=True, exist_ok=True)
    uuid = plist["UUID"]
    (folder / f"{uuid}.mobileprovision").write_bytes(raw)
    print(f"{profile_name}: created and installed ({profile_type}, uuid={uuid}, groups={groups})")


def upload_asset_packs(dist_dir: Path, force: bool = False) -> None:
    archives = sorted(dist_dir.glob("*.aar"))
    if not archives:
        sys.exit(f"no .aar archives found in {dist_dir}")
    aid = app_id()
    existing_assets: dict[str, str] = {}
    next_url: str | None = f"/apps/{aid}/backgroundAssets?limit=200"
    while next_url:
        page = call("GET", next_url)
        for item in page["data"]:
            existing_assets[item["attributes"]["assetPackIdentifier"]] = item["id"]
        next_url = page.get("links", {}).get("next")
    tracked: list[tuple[str, str]] = []
    for aar in archives:
        pack_id = aar.stem
        ba_id = existing_assets.get(pack_id)
        if not ba_id:
            created = call("POST", "/backgroundAssets", {"data": {
                "type": "backgroundAssets",
                "attributes": {"assetPackIdentifier": pack_id},
                "relationships": {"app": {"data": {"type": "apps", "id": aid}}},
            }})["data"]
            ba_id = created["id"]
            existing_assets[pack_id] = ba_id
            print(f"{pack_id}: created backgroundAsset {ba_id}")
        versions = call(
            "GET",
            f"/backgroundAssets/{ba_id}/versions?limit=20&include=internalBetaRelease,externalBetaRelease",
        )["data"]
        reusable = next(
            (v for v in versions if v["attributes"].get("state") in ("COMPLETE", "PROCESSING")),
            None,
        )
        if reusable and not force:
            print(f"{pack_id}: reusing version {reusable['attributes'].get('version')} ({reusable['attributes'].get('state')})")
            tracked.append((pack_id, reusable["id"]))
            continue
        ver = call("POST", "/backgroundAssetVersions", {"data": {
            "type": "backgroundAssetVersions",
            "relationships": {"backgroundAsset": {"data": {"type": "backgroundAssets", "id": ba_id}}},
        }})["data"]
        ver_id = ver["id"]
        data = aar.read_bytes()
        upload = call("POST", "/backgroundAssetUploadFiles", {"data": {
            "type": "backgroundAssetUploadFiles",
            "attributes": {"assetType": "ASSET", "fileName": aar.name, "fileSize": len(data)},
            "relationships": {"backgroundAssetVersion": {"data": {"type": "backgroundAssetVersions", "id": ver_id}}},
        }})["data"]
        for op in upload["attributes"]["uploadOperations"]:
            part = data[op["offset"]:op["offset"] + op["length"]]
            req = urllib.request.Request(
                op["url"], data=part, method=op["method"],
                headers={h["name"]: h["value"] for h in op["requestHeaders"]},
            )
            urllib.request.urlopen(req, timeout=120).read()
        upload_id = upload["id"]
        call("PATCH", f"/backgroundAssetUploadFiles/{upload_id}", {"data": {
            "type": "backgroundAssetUploadFiles",
            "id": upload_id,
            "attributes": {
                "uploaded": True,
                "sourceFileChecksums": {
                    "file": {"hash": hashlib.md5(data).hexdigest(), "algorithm": "MD5"},
                },
            },
        }})
        print(f"{pack_id}: uploaded {aar.name} ({len(data) // 1024} KB) -> version {ver_id}")
        tracked.append((pack_id, ver_id))

    deadline = time.time() + 900
    while True:
        pending = []
        summaries = []
        for pack_id, ver_id in tracked:
            res = call("GET", f"/backgroundAssetVersions/{ver_id}?include=internalBetaRelease,externalBetaRelease")
            attrs = res["data"]["attributes"]
            state = attrs.get("state")
            inc = {(item["type"], item["id"]): item["attributes"].get("state") for item in res.get("included", [])}
            rels = res["data"].get("relationships", {})
            int_ref = rels.get("internalBetaRelease", {}).get("data")
            ext_ref = rels.get("externalBetaRelease", {}).get("data")
            int_state = inc.get((int_ref["type"], int_ref["id"])) if int_ref else None
            ext_state = inc.get((ext_ref["type"], ext_ref["id"])) if ext_ref else None
            if state == "FAILED":
                sys.exit(f"{pack_id}: version {ver_id} FAILED: {json.dumps(attrs.get('stateDetails'))}")
            if state != "COMPLETE":
                pending.append(f"{pack_id}={state}")
            summaries.append(
                f"{pack_id}: v{attrs.get('version')} state={state} "
                f"internal={int_state or '-'} external={ext_state or '-'}"
            )
        if not pending:
            for line in summaries:
                print(line)
            return
        if time.time() >= deadline:
            sys.exit(f"timed out waiting for asset packs: {', '.join(pending)}")
        print(f"waiting for {len(pending)} pack(s): {', '.join(pending)}")
        time.sleep(10)


def share_beta(build_number: str, group_names: list[str], marketing_version: str | None = None) -> None:
    bid = build_id(build_number, marketing_version)
    groups = call("GET", f"/apps/{app_id()}/betaGroups?limit=50")["data"]
    by_name = {g["attributes"]["name"]: g for g in groups}
    for name in group_names:
        group = by_name.get(name)
        if group is None:
            sys.exit(f"beta group not found: {name}")
        gid = group["id"]
        call("POST", f"/betaGroups/{gid}/relationships/builds", {"data": [{"type": "builds", "id": bid}]})
        print(f"attached build {build_number} to {name}")
        if not group["attributes"]["isInternalGroup"]:
            sub = call("GET", f"/builds/{bid}/betaAppReviewSubmission").get("data")
            if sub is not None:
                print(f"build {build_number} beta review state: {sub['attributes'].get('betaReviewState')}")
                continue
            status, payload = call_raw("POST", "/betaAppReviewSubmissions", {"data": {
                "type": "betaAppReviewSubmissions",
                "relationships": {"build": {"data": {"type": "builds", "id": bid}}},
            }})
            if status == 409:
                older = call("GET", f"/betaGroups/{gid}/builds?limit=10")["data"]
                for old_build in older:
                    old_id = old_build["id"]
                    if old_id == bid:
                        continue
                    old_sub = call("GET", f"/builds/{old_id}/betaAppReviewSubmission").get("data")
                    if old_sub and old_sub["attributes"].get("betaReviewState") == "WAITING_FOR_REVIEW":
                        call("DELETE", f"/betaGroups/{gid}/relationships/builds", {
                            "data": [{"type": "builds", "id": old_id}]
                        })
                        print(f"removed WAITING_FOR_REVIEW build {old_build['attributes']['version']} from {name}")
                call("POST", "/betaAppReviewSubmissions", {"data": {
                    "type": "betaAppReviewSubmissions",
                    "relationships": {"build": {"data": {"type": "builds", "id": bid}}},
                }})
                print(f"submitted build {build_number} for external Beta App Review")
            elif status >= 400:
                sys.exit(f"POST /betaAppReviewSubmissions: {status} {json.dumps(payload)[:500]}")
            else:
                print(f"submitted build {build_number} for external Beta App Review")


def sync_testflight_localizations(
    json_path: Path,
    build_number: str | None = None,
    marketing_version: str | None = None,
) -> None:
    entries: dict[str, dict] = json.loads(json_path.read_text(encoding="utf-8"))
    aid = app_id()
    existing_app = {
        item["attributes"]["locale"]: item["id"]
        for item in call("GET", f"/apps/{aid}/betaAppLocalizations?limit=100")["data"]
    }
    app_ok = 0
    for locale, data in sorted(entries.items()):
        attrs = {
            "description": data["betaAppDescription"],
            "feedbackEmail": "support@accentresearch.dev",
            "marketingUrl": data["marketingUrl"],
            "privacyPolicyUrl": data["privacyPolicyUrl"],
        }
        if locale in existing_app:
            lid = existing_app[locale]
            call("PATCH", f"/betaAppLocalizations/{lid}", {
                "data": {"type": "betaAppLocalizations", "id": lid, "attributes": attrs}
            })
        else:
            call("POST", "/betaAppLocalizations", {
                "data": {
                    "type": "betaAppLocalizations",
                    "attributes": {"locale": locale, **attrs},
                    "relationships": {"app": {"data": {"type": "apps", "id": aid}}},
                }
            })
        app_ok += 1
    print(f"betaAppLocalizations synced: {app_ok}/{len(entries)}")

    if build_number is not None:
        bid = build_id(build_number, marketing_version)
        existing_build = {
            item["attributes"]["locale"]: item["id"]
            for item in call("GET", f"/builds/{bid}/betaBuildLocalizations?limit=100")["data"]
        }
        build_ok = 0
        for locale, data in sorted(entries.items()):
            attrs = {"whatsNew": data["whatToTest"]}
            if locale in existing_build:
                lid = existing_build[locale]
                call("PATCH", f"/betaBuildLocalizations/{lid}", {
                    "data": {"type": "betaBuildLocalizations", "id": lid, "attributes": attrs}
                })
            else:
                call("POST", "/betaBuildLocalizations", {
                    "data": {
                        "type": "betaBuildLocalizations",
                        "attributes": {"locale": locale, **attrs},
                        "relationships": {"build": {"data": {"type": "builds", "id": bid}}},
                    }
                })
            build_ok += 1
        print(f"betaBuildLocalizations synced for build {build_number}: {build_ok}/{len(entries)}")


def sync_store_localizations(json_path: Path, marketing_version: str | None = None) -> None:
    entries: dict[str, dict] = json.loads(json_path.read_text(encoding="utf-8"))
    aid = app_id()
    versions = call("GET", f"/apps/{aid}/appStoreVersions?limit=10")["data"]
    if marketing_version:
        target = next((v for v in versions if v["attributes"].get("versionString") == marketing_version), None)
        if target is None:
            sys.exit(f"no appStoreVersion {marketing_version!r} yet (open it after the current review clears)")
    else:
        target = versions[0]
    ver_id = target["id"]
    ver_str = target["attributes"].get("versionString")
    ver_state = target["attributes"].get("appStoreState")
    if ver_state in ("WAITING_FOR_REVIEW", "IN_REVIEW", "PENDING_DEVELOPER_RELEASE", "READY_FOR_SALE"):
        sys.exit(f"appStoreVersion {ver_str} is {ver_state} (not editable); run again once {ver_str} is editable")

    infos = call("GET", f"/apps/{aid}/appInfos?limit=10")["data"]
    editable_info = next(
        (i for i in infos if i["attributes"].get("appStoreState") not in ("READY_FOR_SALE", "WAITING_FOR_REVIEW", "IN_REVIEW")),
        None,
    )
    if editable_info is not None:
        info_id = editable_info["id"]
        existing_info = {
            item["attributes"]["locale"]: item["id"]
            for item in call("GET", f"/appInfos/{info_id}/appInfoLocalizations?limit=100")["data"]
        }
        info_ok = 0
        for locale, data in sorted(entries.items()):
            attrs = {
                "name": data["name"],
                "subtitle": data["subtitle"],
                "privacyPolicyUrl": data["privacyPolicyUrl"],
            }
            if locale in existing_info:
                lid = existing_info[locale]
                call("PATCH", f"/appInfoLocalizations/{lid}", {
                    "data": {"type": "appInfoLocalizations", "id": lid, "attributes": attrs}
                })
            else:
                call("POST", "/appInfoLocalizations", {
                    "data": {
                        "type": "appInfoLocalizations",
                        "attributes": {"locale": locale, **attrs},
                        "relationships": {"appInfo": {"data": {"type": "appInfos", "id": info_id}}},
                    }
                })
            info_ok += 1
        print(f"appInfoLocalizations synced: {info_ok}/{len(entries)}")
    else:
        print("appInfoLocalizations skipped: no editable appInfo")

    existing_ver = {
        item["attributes"]["locale"]: item["id"]
        for item in call("GET", f"/appStoreVersions/{ver_id}/appStoreVersionLocalizations?limit=100")["data"]
    }
    ver_ok = 0
    for locale, data in sorted(entries.items()):
        attrs = {
            "description": data["description"],
            "keywords": data["keywords"],
            "promotionalText": data["promotionalText"],
            "whatsNew": data["whatsNew"],
            "marketingUrl": data["marketingUrl"],
            "supportUrl": data["supportUrl"],
        }
        if locale in existing_ver:
            lid = existing_ver[locale]
            call("PATCH", f"/appStoreVersionLocalizations/{lid}", {
                "data": {"type": "appStoreVersionLocalizations", "id": lid, "attributes": attrs}
            })
        else:
            call("POST", "/appStoreVersionLocalizations", {
                "data": {
                    "type": "appStoreVersionLocalizations",
                    "attributes": {"locale": locale, **attrs},
                    "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": ver_id}}},
                }
            })
        ver_ok += 1
    print(f"appStoreVersionLocalizations synced for {ver_str}: {ver_ok}/{len(entries)}")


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


def upload_media(
    folder: Path,
    device: str,
    locale: str = "en-US",
    marketing_version: str | None = None,
    prefix: str = "",
) -> None:
    if device not in SCREENSHOT_TYPES:
        sys.exit(f"unknown device kind {device!r} (expected one of {', '.join(SCREENSHOT_TYPES)})")
    versions = call("GET", f"/apps/{app_id()}/appStoreVersions?limit=10")["data"]
    if marketing_version:
        version = next((v for v in versions if v["attributes"].get("versionString") == marketing_version), None)
        if version is None:
            sys.exit(f"no appStoreVersion {marketing_version!r}")
    else:
        version = versions[0]
    localizations = call("GET", f"/appStoreVersions/{version['id']}/appStoreVersionLocalizations?limit=100")["data"]
    loc = next((l for l in localizations if l["attributes"]["locale"] == locale), None)
    if loc is None:
        ver_str = version["attributes"].get("versionString", "?")
        sys.exit(f"no appStoreVersionLocalization for locale {locale!r} on version {ver_str}")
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
        if prefix:
            print(f"  ({prefix})")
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
        if prefix:
            print(f"  ({prefix})")


def upload_media_all(
    root_dir: Path,
    marketing_version: str | None = None,
    locales: list[str] | None = None,
) -> None:
    if not root_dir.is_dir():
        sys.exit(f"missing media directory: {root_dir}")
    locale_dirs = sorted(p for p in root_dir.iterdir() if p.is_dir())
    if locales is not None:
        wanted = set(locales)
        locale_dirs = [p for p in locale_dirs if p.name in wanted]
    uploaded = 0
    for locale_dir in locale_dirs:
        locale = locale_dir.name
        for device in ("iphone", "iphone63", "duo", "ipad"):
            folder = locale_dir / device
            if folder.is_dir() and any(folder.glob("*.png")):
                print(f"uploading {locale}/{device} from {folder}")
                upload_media(folder, device, locale=locale, marketing_version=marketing_version,
                             prefix=f"{locale}/{device}")
                uploaded += 1
    print(f"media-all complete: {uploaded} locale/device sets uploaded")


if __name__ == "__main__":
    main()
