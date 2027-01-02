#!/usr/bin/env python3
"""Resumable, CI- and nightly-aware international App Store media generator.

Runs scripts/app-store-media.sh serially (one simulator at a time, deleted after every unit)
across all 38 App Store Connect locales and 4 device sizes (iphone, iphone63, duo, ipad).
Before starting every (locale, device) unit, pauses automatically when:
  - Current UTC time falls inside the nightly CI drain/trigger window (06:45-07:20 UTC),
  - Any GitHub Actions run in accent-research/cursive is not completed,
  - Any `Cursive CI` simulator is booted, or
  - `<out-dir>/PAUSE` sentinel file exists.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

SITE_LOCALES = {
    "en-US", "es-ES", "zh-Hans", "zh-Hant", "ja", "de-DE", "fr-FR", "pt-BR",
    "ko", "hi", "th", "it", "ar-SA", "ru", "tr", "nl-NL", "pl", "uk",
}
SITE_DARK_SHOTS = ["3-themes-dark.png", "4-dictionary-dark.png", "5-privacy-dark.png"]
DEFAULT_LOCALES = [
    # 18 website locales run first so native website media completes halfway through the batch.
    "en-US", "es-ES", "zh-Hans", "zh-Hant", "ja", "de-DE", "fr-FR", "pt-BR",
    "ko", "hi", "th", "it", "ar-SA", "ru", "tr", "nl-NL", "pl", "uk",
    # Remaining 20 App Store-only locales.
    "es-MX", "fr-CA", "pt-PT", "vi", "id", "sv", "cs", "ro",
    "el", "hu", "da", "fi", "no", "he", "ms", "ca",
    "sk", "en-GB", "en-CA", "en-AU",
]
DEFAULT_DEVICES = ["iphone", "iphone63", "duo", "ipad"]
REPO_SLUG = "accent-research/cursive"
NIGHTLY_PAUSE_START_MIN = 6 * 60 + 45   # 06:45 UTC (15 min before 07:00 UTC nightly cron)
NIGHTLY_PAUSE_END_MIN = 7 * 60 + 20     # 07:20 UTC (gives nightly run time to register/start)
PORTRAIT_SHOTS = [
    "1-swiping.png", "2-dark.png", "3-themes.png",
    "4-dictionary.png", "5-privacy.png",
]
WIDE_SHOTS = PORTRAIT_SHOTS + ["6-landscape.png", "7-landscape-dark.png"]
MIN_VIDEO_BYTES = 50_000


def log(message: str) -> None:
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"[{stamp}] {message}", flush=True)


def in_nightly_window(now: datetime | None = None) -> bool:
    current = now or datetime.now(timezone.utc)
    minutes = current.hour * 60 + current.minute
    return NIGHTLY_PAUSE_START_MIN <= minutes <= NIGHTLY_PAUSE_END_MIN


def active_github_runs() -> list[str]:
    try:
        proc = subprocess.run(
            [
                "gh", "run", "list", "--repo", REPO_SLUG, "--limit", "10",
                "--json", "status,name,workflowName",
            ],
            capture_output=True, text=True, timeout=20, check=False,
        )
        if proc.returncode != 0:
            return []
        runs = json.loads(proc.stdout or "[]")
        active = []
        for run in runs:
            if run.get("status") != "completed":
                label = run.get("workflowName") or run.get("name") or "workflow"
                active.append(f"{label} ({run.get('status')})")
        return active
    except (subprocess.SubprocessError, json.JSONDecodeError, OSError):
        return []


def ci_simulator_booted() -> bool:
    try:
        proc = subprocess.run(
            ["xcrun", "simctl", "list", "devices", "booted"],
            capture_output=True, text=True, timeout=20, check=False,
        )
        return "Cursive CI" in (proc.stdout or "")
    except (subprocess.SubprocessError, OSError):
        return False


def pause_reason(out_dir: Path) -> str | None:
    if (out_dir / "PAUSE").exists():
        return "PAUSE sentinel present"
    if in_nightly_window():
        return "within nightly CI drain/trigger window (06:45-07:20 UTC)"
    runs = active_github_runs()
    if runs:
        return "GitHub Actions active: " + ", ".join(runs)
    if ci_simulator_booted():
        return "CI simulator booted"
    return None


def wait_for_idle_host(out_dir: Path) -> None:
    last_reason = None
    while True:
        reason = pause_reason(out_dir)
        if reason is None:
            if last_reason is not None:
                log("host idle; resuming media generation")
            return
        if reason != last_reason:
            log(f"[pause] {reason}")
            last_reason = reason
        time.sleep(30 if "PAUSE sentinel" in reason else 60)


def expected_shots(device: str) -> list[str]:
    return WIDE_SHOTS if device == "ipad" else PORTRAIT_SHOTS


def expects_video(device: str) -> bool:
    return device != "duo"


def is_unit_complete(out_dir: Path, locale: str, device: str) -> bool:
    unit_dir = out_dir / locale / device
    if not unit_dir.is_dir():
        return False
    for name in expected_shots(device):
        path = unit_dir / name
        if not path.is_file() or path.stat().st_size == 0:
            return False
    if device == "iphone" and locale in SITE_LOCALES:
        site_dark_dir = unit_dir / "site-dark"
        for name in SITE_DARK_SHOTS:
            path = site_dark_dir / name
            if not path.is_file() or path.stat().st_size == 0:
                return False
    if expects_video(device):
        video = unit_dir / "preview.mp4"
        if not video.is_file() or video.stat().st_size < MIN_VIDEO_BYTES:
            return False
    return True


def write_status(out_dir: Path, status: dict) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    status_path = out_dir / "status.json"
    tmp_path = out_dir / "status.json.tmp"
    status["updatedAt"] = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    tmp_path.write_text(json.dumps(status, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    tmp_path.replace(status_path)


def parse_args() -> argparse.Namespace:
    repo_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out-dir", type=Path, default=repo_root / "build" / "app-store-i18n")
    parser.add_argument("--packs-dir", type=Path, default=repo_root / "ThirdParty" / "LanguagePacks")
    parser.add_argument("--locales", default=",".join(DEFAULT_LOCALES))
    parser.add_argument("--devices", default=",".join(DEFAULT_DEVICES))
    parser.add_argument("--skip-initial-build", action="store_true")
    parser.add_argument("--force", action="store_true", help="Re-run all requested units even if complete")
    parser.add_argument("--themes-only", action="store_true", help="Refresh only 3-themes screenshots")
    parser.add_argument("--privacy-only", action="store_true", help="Refresh only 5-privacy screenshots")
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    repo_root = Path(__file__).resolve().parent.parent
    media_script = repo_root / "scripts" / "app-store-media.sh"
    out_dir: Path = args.out_dir.resolve()
    packs_dir: Path = args.packs_dir.resolve()
    locales = [item.strip() for item in args.locales.split(",") if item.strip()]
    devices = [item.strip() for item in args.devices.split(",") if item.strip()]

    if args.themes_only and args.privacy_only:
        parser.error("--themes-only and --privacy-only are mutually exclusive")
    partial_refresh = args.themes_only or args.privacy_only
    queue = [(loc, dev) for loc in locales for dev in devices]
    if args.force or partial_refresh:
        pending = list(queue)
    else:
        pending = [(loc, dev) for loc, dev in queue if not is_unit_complete(out_dir, loc, dev)]
    reason = pause_reason(out_dir)

    if args.dry_run:
        print(f"out_dir: {out_dir}")
        print(f"packs_dir: {packs_dir}")
        print(f"total_units: {len(queue)} (complete: {len(queue) - len(pending)}, pending: {len(pending)})")
        print(f"gate_state: {'PAUSED (' + reason + ')' if reason else 'IDLE'}")
        for loc, dev in pending[:16]:
            print(f"  next: {loc}/{dev}")
        if len(pending) > 16:
            print(f"  ... and {len(pending) - 16} more")
        return 0

    out_dir.mkdir(parents=True, exist_ok=True)
    status = {
        "total": len(queue),
        "completed": len(queue) - len(pending),
        "failed": [],
        "current": None,
        "done": (
            []
            if (args.force or partial_refresh)
            else [f"{loc}/{dev}" for loc, dev in queue if is_unit_complete(out_dir, loc, dev)]
        ),
    }
    write_status(out_dir, status)

    if not pending:
        log("all requested locale/device units are already complete")
        return 0

    if not args.skip_initial_build:
        wait_for_idle_host(out_dir)
        log("building CursiveUITests once for simulator media capture")
        build_proc = subprocess.run([str(media_script), "--build-only"], cwd=repo_root, check=False)
        if build_proc.returncode != 0:
            log(f"initial build-for-testing failed with exit {build_proc.returncode}")
            return build_proc.returncode

    failed: list[str] = []
    for loc, dev in pending:
        unit = f"{loc}/{dev}"
        wait_for_idle_host(out_dir)
        status["current"] = unit
        write_status(out_dir, status)
        log(f"starting {unit}")
        started = time.monotonic()
        cmd = [
            str(media_script), "--skip-build",
            "--locale", loc,
            "--packs-dir", str(packs_dir),
            "--out", str(out_dir / loc),
        ]
        if dev == "iphone" and loc in SITE_LOCALES:
            cmd.append("--site-dark")
        if args.themes_only:
            cmd.append("--themes-only")
        if args.privacy_only:
            cmd.append("--privacy-only")
        cmd.append(dev)
        proc = subprocess.run(cmd, cwd=repo_root, check=False)
        elapsed = time.monotonic() - started
        unit_ok = proc.returncode == 0 and (partial_refresh or is_unit_complete(out_dir, loc, dev))
        if unit_ok:
            log(f"finished {unit} in {elapsed:.1f}s")
            status["done"].append(unit)
            status["completed"] = len(status["done"])
        else:
            log(f"FAILED {unit} (exit={proc.returncode}) after {elapsed:.1f}s")
            failed.append(unit)
            status["failed"] = failed
        status["current"] = None
        write_status(out_dir, status)

    log(f"batch complete: {status['completed']}/{len(queue)} succeeded, {len(failed)} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
