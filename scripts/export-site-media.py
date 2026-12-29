#!/usr/bin/env python3
"""Exports App Store media PNGs into localized 600x1304 WebP assets for accentresearch-site.

Reads `<media-dir>/<asc_locale>/iphone/{1-swiping,2-dark,3-themes,4-dictionary,5-privacy}.png`
and `<media-dir>/<asc_locale>/iphone/site-dark/{3-themes-dark,4-dictionary-dark,5-privacy-dark}.png`
and converts them with ffmpeg (`libwebp`) into:
  - English (`en`): `<site-dir>/public/cursive/media/{slot}-{light,dark}.webp`
  - Other 17 site locales: `<site-dir>/public/cursive/media/<lang>/{slot}-{light,dark}.webp`
"""

from __future__ import annotations

import argparse
import subprocess
import sys
from pathlib import Path

SITE_TO_ASC: dict[str, str] = {
    "en": "en-US",
    "ar": "ar-SA",
    "de": "de-DE",
    "es": "es-ES",
    "fr": "fr-FR",
    "hi": "hi",
    "it": "it",
    "ja": "ja",
    "ko": "ko",
    "nl": "nl-NL",
    "pl": "pl",
    "pt": "pt-BR",
    "ru": "ru",
    "th": "th",
    "tr": "tr",
    "uk": "uk",
    "zh-Hans": "zh-Hans",
    "zh-Hant": "zh-Hant",
}

ASSET_MAP: list[tuple[str, str]] = [
    ("1-swiping.png", "swiping-light.webp"),
    ("2-dark.png", "swiping-dark.webp"),
    ("3-themes.png", "themes-light.webp"),
    ("site-dark/3-themes-dark.png", "themes-dark.webp"),
    ("4-dictionary.png", "dictionary-light.webp"),
    ("site-dark/4-dictionary-dark.png", "dictionary-dark.webp"),
    ("5-privacy.png", "privacy-light.webp"),
    ("site-dark/5-privacy-dark.png", "privacy-dark.webp"),
]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--media-dir", type=Path, required=True)
    parser.add_argument("--site-dir", type=Path, required=True)
    parser.add_argument("--locales", default=",".join(SITE_TO_ASC.keys()))
    parser.add_argument("--quality", type=int, default=84)
    parser.add_argument("--check", action="store_true", help="Verify source PNGs exist without converting")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    media_dir = args.media_dir.resolve()
    site_media_root = args.site_dir.resolve() / "public" / "cursive" / "media"
    locales = [item.strip() for item in args.locales.split(",") if item.strip()]

    unknown = [loc for loc in locales if loc not in SITE_TO_ASC]
    if unknown:
        print(f"unknown site locale(s): {', '.join(unknown)}", file=sys.stderr)
        return 2

    missing: list[Path] = []
    jobs: list[tuple[Path, Path]] = []
    for lang in locales:
        asc_locale = SITE_TO_ASC[lang]
        src_root = media_dir / asc_locale / "iphone"
        dst_root = site_media_root if lang == "en" else site_media_root / lang
        for rel_src, dst_name in ASSET_MAP:
            src = src_root / rel_src
            if not src.is_file() or src.stat().st_size == 0:
                missing.append(src)
            else:
                jobs.append((src, dst_root / dst_name))

    if missing:
        print(f"missing {len(missing)} source PNG(s):", file=sys.stderr)
        for path in missing[:20]:
            print(f"  {path}", file=sys.stderr)
        if len(missing) > 20:
            print(f"  ... and {len(missing) - 20} more", file=sys.stderr)
        return 1

    if args.check:
        print(f"OK: all {len(jobs)} source PNG(s) present for {len(locales)} site locale(s)")
        return 0

    def has_ffmpeg_libwebp() -> bool:
        proc = subprocess.run(
            ["ffmpeg", "-hide_banner", "-encoders"],
            capture_output=True, text=True, check=False,
        )
        return proc.returncode == 0 and "libwebp" in proc.stdout

    if has_ffmpeg_libwebp():
        for src, dst in jobs:
            dst.parent.mkdir(parents=True, exist_ok=True)
            proc = subprocess.run(
                [
                    "ffmpeg", "-loglevel", "error", "-y", "-i", str(src),
                    "-vf", "scale=600:1304",
                    "-c:v", "libwebp", "-quality", str(args.quality),
                    str(dst),
                ],
                check=False,
            )
            if proc.returncode != 0:
                print(f"ffmpeg failed converting {src} -> {dst}", file=sys.stderr)
                return proc.returncode
    else:
        try:
            from PIL import Image
        except ImportError:
            proc = subprocess.run(
                ["uv", "run", "--no-project", "--with", "pillow", "python", __file__, *sys.argv[1:]],
                check=False,
            )
            return proc.returncode
        for src, dst in jobs:
            dst.parent.mkdir(parents=True, exist_ok=True)
            with Image.open(src) as image:
                resized = image.convert("RGB").resize((600, 1304), Image.Resampling.LANCZOS)
                resized.save(dst, "WEBP", quality=args.quality, method=6)

    print(f"Exported {len(jobs)} WebP assets across {len(locales)} site locale(s).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
