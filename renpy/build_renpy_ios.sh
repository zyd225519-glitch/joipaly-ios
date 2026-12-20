#!/bin/bash
# Assemble a Ren'Py 7.4.11 iOS Xcode project from the SDK and renios template.
# Usage: build_renpy_ios.sh SDK_DIR RENIOS_DIR OUT_DIR GAME_DIR
set -euo pipefail

SDK_DIR="$1"
RENIOS_DIR="$2"
OUT_DIR="$3"
GAME_DIR="$4"

rm -rf "$OUT_DIR"
cp -R "$RENIOS_DIR/prototype" "$OUT_DIR"

mkdir -p "$OUT_DIR/base/lib"
cp -R "$SDK_DIR/renpy" "$OUT_DIR/base/renpy"
cp -R "$SDK_DIR/lib/python2.7" "$OUT_DIR/base/lib/python2.7"

rm -rf "$OUT_DIR/base/game"
cp -R "$GAME_DIR" "$OUT_DIR/base/game"

# Ren'Py launcher turns the top-level renpy.py into base/main.py (without shebang).
python3 - "$SDK_DIR/renpy.py" "$OUT_DIR/base/main.py" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
lines = open(src, "r", encoding="utf-8").read().splitlines()
if lines and lines[0].startswith("#!"):
    lines = lines[1:]
open(dst, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY

if [ ! -f "$OUT_DIR/base/game/script_version.txt" ] && [ ! -f "$OUT_DIR/base/game/script_version.rpyc" ]; then
  printf '%s' "(7, 4, 11)" > "$OUT_DIR/base/game/script_version.txt"
fi

echo "base assembled:"
ls -la "$OUT_DIR/base" | head -20
