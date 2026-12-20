#!/usr/bin/env python3
"""Extract the Ren'Py game payload from an Android APK into a normal game/ tree.

Supports two layouts:
  assets/game/...      standard Ren'Py Android package
  assets/x-game/...    this project's APC packer (every path component prefixed 'x-')

Only the game payload is extracted. The engine runtime comes from the matching
Ren'Py iOS build, not from the APK.
"""
import argparse
import os
import sys
import zipfile


def stripped_component(part: str) -> str:
    return part[2:] if part.startswith("x-") else part


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("apk")
    ap.add_argument("game_dir", help="destination 'game' directory (will be created)")
    ap.add_argument("--keep-cache", action="store_true")
    ap.add_argument("--keep-exe", action="store_true")
    args = ap.parse_args()

    with zipfile.ZipFile(args.apk) as z:
        names = z.namelist()
        if any(n.startswith("assets/x-game/") for n in names):
            prefix = "assets/x-game/"
        elif any(n.startswith("assets/game/") for n in names):
            prefix = "assets/game/"
        else:
            print("No assets/game or assets/x-game found in APK", file=sys.stderr)
            return 1

        os.makedirs(args.game_dir, exist_ok=True)
        count = 0
        total = 0
        skipped_cache = 0
        for info in z.infolist():
            n = info.filename
            if not n.startswith(prefix):
                continue
            rel = n[len(prefix):]
            parts = [stripped_component(p) for p in rel.split("/") if p]

            # Cache is rebuilt by the engine; an Android/PC cache can contain
            # stale bytecode references. Skip unless asked to keep it.
            if not args.keep_cache and parts and parts[0] in ("cache", "saves"):
                skipped_cache += 1
                continue

            if not args.keep_exe and parts:
                lower = "/".join(parts).lower()
                if lower.endswith(".exe") or lower.endswith(".dll") or lower.endswith(".so"):
                    continue
                if "/chromedriver" in lower or lower.endswith("desktop.ini"):
                    continue

            out = os.path.join(args.game_dir, *parts)
            if n.endswith("/"):
                os.makedirs(out, exist_ok=True)
                continue
            os.makedirs(os.path.dirname(out), exist_ok=True)
            with z.open(info) as src, open(out, "wb") as dst:
                while True:
                    chunk = src.read(1024 * 1024)
                    if not chunk:
                        break
                    dst.write(chunk)
            count += 1
            total += info.file_size

        print(f"prefix={prefix} files={count} skipped_cache={skipped_cache} bytes={total}")
        version = os.path.join(args.game_dir, "script_version.txt")
        if os.path.exists(version):
            print("script_version:", open(version, "rb").read().decode("utf-8", "replace").strip())
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
