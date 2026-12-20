#!/bin/bash
# Assemble a Ren'Py iOS Xcode project from an SDK and its matching renios template.
# Usage: build_renpy_ios.sh SDK_DIR RENIOS_DIR OUT_DIR GAME_DIR
set -euo pipefail

SDK_DIR="$1"
RENIOS_DIR="$2"
OUT_DIR="$3"
GAME_DIR="$4"

rm -rf "$OUT_DIR"
cp -R "$RENIOS_DIR/prototype" "$OUT_DIR"

mkdir -p "$OUT_DIR/base/lib"

if [ -d "$SDK_DIR/lib/python3.12" ]; then
  PY_LIB="python3.12"
elif [ -d "$SDK_DIR/lib/python2.7" ]; then
  PY_LIB="python2.7"
else
  echo "Unsupported Python lib dir in $SDK_DIR/lib" >&2
  exit 1
fi

cp -R "$SDK_DIR/renpy" "$OUT_DIR/base/renpy"
cp -R "$SDK_DIR/lib/$PY_LIB" "$OUT_DIR/base/lib/$PY_LIB"

rm -rf "$OUT_DIR/base/game"
cp -R "$GAME_DIR" "$OUT_DIR/base/game"

# Ren'Py launcher turns the top-level renpy.py into base/main.py.
# Additionally, prefer Documents/renpygame/game over the embedded fallback game,
# so large games can be pushed to the device without rebuilding the app.
python3 - "$SDK_DIR/renpy.py" "$OUT_DIR/base/main.py" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
lines = open(src, "r", encoding="utf-8").read().splitlines()
if lines and lines[0].startswith("#!"):
    lines = lines[1:]
text = "\n".join(lines) + "\n"

needle = "    renpy.bootstrap.bootstrap(renpy_base)\n"
insert = '''    # RenPyBox: prefer a game placed in Documents/renpygame.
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
                rv = url.path().UTF8String()
            except Exception:
                rv = url.path.UTF8String()
            if isinstance(rv, bytes):
                rv = rv.decode("utf-8")
            candidates.append(os.path.join(rv, "renpygame"))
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

echo "base assembled (python=$PY_LIB):"
ls -la "$OUT_DIR/base" | head -20
