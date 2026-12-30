#!/usr/bin/env python3
"""Stage the public, pinned Iridium 0.2.0 Windows backend into GameBox's app.

The GPL/AGPL source and license notices are identified in the installed bundle.
The runner deliberately extracts only the Windows runtime and its dependencies.
"""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import zipfile

SHA256 = "1934922a1fcf1509e305a29d6f0d26579a4318ba95dfcf5b406d5e38f88c9763"
SOURCE = "https://github.com/intraducine/iridium/releases/tag/v0.2.0"
ROOT = "Payload/Iridium.app/"
DIRECTORIES = {
    "aarch64-windows", "arm64ec-windows", "i386-windows", "nls", "fonts",
    "MediaRuntime", "ControllerRuntime", "d3d12", "legal", "licenses", "Notices", "StikJITNotices",
}
FILES = {"prefix-template.tar.gz", "madeira-jit.js", "cacert.pem", "default.metallib"}

def stage(ipa: Path, app: Path) -> None:
    with ipa.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    if digest != SHA256:
        raise ValueError("Iridium release SHA256 mismatch")
    app = app.resolve()
    if not (app / "Info.plist").is_file():
        raise ValueError("Destination is not the built GameBox app")
    with zipfile.ZipFile(ipa) as archive:
        selected = []
        for entry in archive.infolist():
            if not entry.filename.startswith(ROOT):
                continue
            name = entry.filename[len(ROOT):]
            path = PurePosixPath(name)
            if not path.parts or path.is_absolute() or ".." in path.parts:
                continue
            if path.parts[0] not in DIRECTORIES and name not in FILES and not (
                len(path.parts) >= 2 and path.parts[:2] == ("Frameworks", "MadeiraNative.framework")
            ):
                continue
            selected.append((entry, path))
        symlinks = []
        for entry, path in selected:
            target = app.joinpath(*path.parts)
            if not target.resolve().is_relative_to(app):
                raise ValueError(f"Escaping runtime entry: {path}")
            if entry.is_dir():
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            mode = entry.external_attr >> 16
            if stat.S_ISLNK(mode):
                value = archive.read(entry).decode("utf-8")
                symlinks.append((target, value))
            else:
                with archive.open(entry) as source, target.open("wb") as output:
                    shutil.copyfileobj(source, output, 1024 * 1024)
                target.chmod(0o755 if mode & 0o111 else 0o644)
        for target, value in symlinks:
            if os.path.isabs(value) or not (target.parent / value).resolve().is_relative_to(app):
                raise ValueError(f"Unsafe runtime link: {target}")
            target.symlink_to(value)
        required = [
            "Frameworks/MadeiraNative.framework/MadeiraNative",
            "arm64ec-windows/xtajit64.dll",
            "arm64ec-windows/d3d11.dll",
            "arm64ec-windows/dxgi.dll",
            "arm64ec-windows/ntdll.dll",
            "aarch64-windows/ntdll.dll",
            "prefix-template.tar.gz",
            "madeira-jit.js",
        ]
        for key in required:
            if not (app / key).is_file():
                raise FileNotFoundError(f"Missing staged Windows runtime: {key}")
        (app / "GameBox-Windows-Source.txt").write_text(
            "GameBox Windows compatibility uses MadeiraNative from Iridium 0.2.0.\n"
            "Iridium and Madeira contributors retain their copyrights.\n"
            "Official corresponding source archives and license notices: " + SOURCE + "\n"
            "Iridium source revision b7e24f9fb4dd17f5d940c4763123f2b00d0e121f\n"
            "Iridium source: https://github.com/intraducine/iridium\n"
            "Madeira source: https://github.com/willfaust/Madeira\n"
            "The associated license notices are included in legal/, licenses/ and Notices/.\n",
            encoding="utf-8",
        )
        print(f"Staged {len(selected)} Windows runtime entries ({len(symlinks)} symbolic links)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", type=Path)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    stage(args.ipa, args.app)
