#!/usr/bin/env python3
"""Build a synthetic Ren'Py "APK-style" test archive for CI.

The archive mirrors the protected APK layout used by some Ren'Py Android
packages: assets/x-game/... with every path component prefixed "x-".
Any Ren'Py game directory (containing script.rpyc etc.) can be used.
"""
import os
import sys
import zipfile


def main() -> int:
    game_dir, out_zip = sys.argv[1], sys.argv[2]
    if not os.path.isdir(game_dir):
        print("game dir not found:", game_dir, file=sys.stderr)
        return 1
    with zipfile.ZipFile(out_zip, "w", zipfile.ZIP_DEFLATED) as z:
        for root, dirs, files in os.walk(game_dir):
            dirs[:] = [d for d in dirs if d not in ("cache", "saves")]
            for name in files:
                full = os.path.join(root, name)
                rel = os.path.relpath(full, game_dir)
                parts = rel.split(os.sep)
                arc = "assets/x-game/" + "/".join("x-" + p for p in parts)
                z.write(full, arc)
    print("wrote", out_zip)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
