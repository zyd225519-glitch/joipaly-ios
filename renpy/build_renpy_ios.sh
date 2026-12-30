#!/bin/bash
# Assemble a Ren'Py iOS runtime base from an SDK and its matching renios template.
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

# Older Ren'Py games resolve Movie paths relative to game/images as well.
# Keep SDK 8.5.3's native search order and add that legacy media fallback.
python3 - "$OUT_DIR/base/renpy/loader.py" <<'PY_MEDIA'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
needle = '''        rv.append(directory + "/")

    return rv


def load(name, directory=None, tl=True):'''
replacement = '''        rv.append(directory + "/")

    if directory == "audio":
        if language is not None:
            fallback = renpy.config.tl_directory + "/" + language + "/images/"
            if fallback not in rv:
                rv.append(fallback)
        if "images/" not in rv:
            rv.append("images/")

    return rv


def load(name, directory=None, tl=True):'''
if s.count(needle) != 1:
    raise SystemExit("RenPy media search hook not found")
p.write_text(s.replace(needle, replacement), encoding="utf-8")
PY_MEDIA

cp -R "$SDK_DIR/lib/$PY_LIB" "$OUT_DIR/base/lib/$PY_LIB"

rm -rf "$OUT_DIR/base/game"
cp -R "$GAME_DIR" "$OUT_DIR/base/game"

# Ren'Py launcher turns the top-level renpy.py into base/main.py.
# GameBox patches:
#  1. select the game from Documents/renpy_target (relative or absolute), then
#     fall back to Documents/renpygame and finally the embedded game;
#  2. isolate saves and persistent data per selected game under
#     Documents/RenPySaves/<game key> so multiple Ren'Py games do not collide.
python3 - "$SDK_DIR/renpy.py" "$OUT_DIR/base/main.py" <<'PY'
import sys

src, dst = sys.argv[1], sys.argv[2]
lines = open(src, "r", encoding="utf-8").read().splitlines()
if lines and lines[0].startswith("#!"):
    lines = lines[1:]
text = "\n".join(lines) + "\n"

needle = "    renpy.bootstrap.bootstrap(renpy_base)\n"
insert = '''    # GameBox Ren'Py: select a game from Documents/renpy_target, then legacy
    # Documents/renpygame, then the embedded game.
    try:
        docs_dirs = [ ]
        try:
            home = os.environ.get("HOME", "")
            if home:
                docs_dirs.append(os.path.join(home, "Documents"))
        except Exception as e:
            print("RenPy: HOME lookup failed:", e)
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
                ns_docs = url.path().UTF8String()
            except Exception:
                ns_docs = url.path.UTF8String()
            if isinstance(ns_docs, bytes):
                ns_docs = ns_docs.decode("utf-8")
            docs_dirs.append(ns_docs)
        except Exception as e:
            print("RenPy: NSDocumentDirectory lookup failed:", e)

        candidates = [ ]
        for docs in docs_dirs:
            try:
                target_file = os.path.join(docs, "renpy_target")
                if os.path.isfile(target_file):
                    target = open(target_file, "r", encoding="utf-8", errors="replace").read().strip()
                    if target:
                        if not os.path.isabs(target):
                            target = os.path.join(docs, target)
                        candidates.append(target)
            except Exception as e:
                print("RenPy: target lookup failed:", e)
        for docs in docs_dirs:
            candidates.append(os.path.join(docs, "renpygame"))

        selected = None
        for external in candidates:
            if external and os.path.isdir(os.path.join(external, "game")):
                selected = external
                break
        if selected:
            save_key = os.path.basename(selected.rstrip("/")) or "default"
            os.environ["GAMEBOX_RENPY_SAVE_KEY"] = save_key
            sys.argv = [ sys.argv[0], selected ]
            print("RenPy: using external game at", selected)
        else:
            os.environ["GAMEBOX_RENPY_SAVE_KEY"] = "embedded"
    except Exception as e:
        print("RenPy: external game check failed:", e)

    try:
        renpy.bootstrap.bootstrap(renpy_base)
    except SystemExit as e:
        if os.environ.get("GAMEBOX_EMBEDDED_SESSION") == "1":
            print("GameBox RenPy session returned:", e.code)
        else:
            raise
'''
if needle not in text:
    raise SystemExit("bootstrap call not found in renpy.py")
text = text.replace(needle, insert, 1)

save_old = '''        if isinstance(rv, bytes):
            rv = rv.decode("utf-8")

        print("Saving to", rv)
        return rv
'''
save_new = '''        if isinstance(rv, bytes):
            rv = rv.decode("utf-8")

        # GameBox: isolate saves and persistent data per Ren'Py game.
        save_key = os.environ.get("GAMEBOX_RENPY_SAVE_KEY", "")
        if not save_key:
            save_key = save_directory or "default"
            if isinstance(save_key, bytes):
                save_key = save_key.decode("utf-8", "replace")
        import re
        save_key = re.sub(r"[^A-Za-z0-9._-]+", "_", str(save_key)) or "default"
        rv = os.path.join(rv, "RenPySaves", save_key)
        try:
            os.makedirs(rv, exist_ok=True)
        except Exception:
            pass

        print("Saving to", rv)
        return rv
'''
if save_old not in text:
    raise SystemExit("iOS path_to_saves block not found in renpy.py")
text = text.replace(save_old, save_new, 1)

open(dst, "w", encoding="utf-8").write(text)
PY

echo "base assembled (python=$PY_LIB):"
ls -la "$OUT_DIR/base" | head -20
