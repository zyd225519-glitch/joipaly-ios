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
# Additionally, let the iOS app prefer Documents/renpygame/game over the embedded
# fallback game, so large games can be pushed to the device without rebuilding.
python3 - "$SDK_DIR/renpy.py" "$OUT_DIR/base/main.py" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
lines = open(src, "r", encoding="utf-8").read().splitlines()
if lines and lines[0].startswith("#!"):
    lines = lines[1:]
text = "\n".join(lines) + "\n"

needle = "    renpy.bootstrap.bootstrap(renpy_base)\n"
insert = '''    # GameBox Ren'Py: prefer a game placed in Documents/renpygame.
    try:
        candidates = [ ]
        try:
            home = os.environ.get("HOME", "")
            if home:
                candidates.append(os.path.join(home, "Documents", "renpygame"))
        except Exception as e:
            print("RenPyBox: HOME lookup failed:", e)
        try:
            from pyobjus import autoclass
            from pyobjus.objc_py_types import enum
            NSSearchPathDirectory = enum("NSSearchPathDirectory", NSDocumentDirectory=9)
            NSSearchPathDomainMask = enum("NSSearchPathDomainMask", NSUserDomainMask=1)
            NSFileManager = autoclass('NSFileManager')
            manager = NSFileManager.defaultManager()
            url = manager.URLsForDirectory_inDomains_(
                NSSearchPathDirectory.NSDocumentDirectory,
                NSSearchPathDomainMask.NSUserDomainMask,
                ).lastObject()
            try:
                docs = url.path().UTF8String().decode("utf-8")
            except Exception:
                docs = url.path.UTF8String().decode("utf-8")
            candidates.append(os.path.join(docs, "renpygame"))
        except Exception as e:
            print("RenPyBox: NSDocumentDirectory lookup failed:", e)
        for external in candidates:
            if external and os.path.isdir(os.path.join(external, "game")):
                sys.argv = [ sys.argv[0], external ]
                print("RenPyBox: using external game at", external)
                break
    except Exception as e:
        print("RenPyBox: external game check failed:", e)

    renpy.bootstrap.bootstrap(renpy_base)
'''
if needle not in text:
    raise SystemExit("bootstrap call not found in renpy.py")
text = text.replace(needle, insert, 1)
open(dst, "w", encoding="utf-8").write(text)
PY

if [ ! -f "$OUT_DIR/base/game/script_version.txt" ] && [ ! -f "$OUT_DIR/base/game/script_version.rpyc" ]; then
  printf '%s' "(7, 4, 11)" > "$OUT_DIR/base/game/script_version.txt"
fi

echo "base assembled:"
ls -la "$OUT_DIR/base" | head -20
