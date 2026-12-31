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
import struct
import subprocess
import sys
import zipfile

SHA256 = "1934922a1fcf1509e305a29d6f0d26579a4318ba95dfcf5b406d5e38f88c9763"
SOURCE = "https://github.com/intraducine/iridium/releases/tag/v0.2.0"
ROOT = "Payload/Iridium.app/"
DIRECTORIES = {
    "aarch64-windows", "arm64ec-windows", "i386-windows", "nls", "fonts",
    "MediaRuntime", "ControllerRuntime", "d3d12", "legal", "licenses", "Notices", "StikJITNotices",
}
FILES = {"prefix-template.tar.gz", "madeira-jit.js", "cacert.pem", "default.metallib"}

# The pinned ARM64 image was linked against an SDK exposing pipe2 as a weak
# import. iOS 18.6 leaves that symbol unresolved. Both callers already contain
# the POSIX pipe/fcntl fallback, so select it directly (equivalent to building
# those two functions without HAVE_PIPE2). The full image digest and original
# instructions prevent applying this patch to another build or architecture.
NATIVE_SHA256 = "6869953ebed2c2c425c8d6d8d890167f39f3e89e1cb0138e63dba4f5cb4060bd"
PIPE2_FALLBACKS = (
    ("g_unix_open_pipe", 0xCBBE98, 0x9460778D, 0xCBBEB8),
    ("server_pipe", 0x10A7D0C, 0x9450C7F0, 0x10A7D3C),
)


def patch_native_pipe_compatibility(path: Path) -> None:
    data = bytearray(path.read_bytes())
    if hashlib.sha256(data).hexdigest() != NATIVE_SHA256:
        raise ValueError("Unexpected MadeiraNative image for iOS 18 pipe compatibility")
    if struct.unpack_from("<II", data) != (0xFEEDFACF, 0x0100000C):
        raise ValueError("Expected thin ARM64 MadeiraNative Mach-O")
    for name, offset, original, target in PIPE2_FALLBACKS:
        if struct.unpack_from("<I", data, offset)[0] != original:
            raise ValueError(f"Unexpected instruction in {name}")
        # ARM64 B imm26: preserve registers and take the existing fallback.
        branch = 0x14000000 | ((target - offset) // 4 & 0x03FFFFFF)
        struct.pack_into("<I", data, offset, branch)
        print(f"MadeiraNative iOS 18: {name} uses existing pipe/fcntl fallback")
    path.write_bytes(data)
    # The unsigned IPA will be re-signed by SideStore. Refresh the framework's
    # ad-hoc signature now so its code directory matches the patched image.
    if sys.platform == "darwin":
        subprocess.run(["codesign", "--force", "--sign", "-", str(path.parent)], check=True)
        subprocess.run(["codesign", "--verify", str(path.parent)], check=True)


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
        patch_native_pipe_compatibility(app / "Frameworks/MadeiraNative.framework/MadeiraNative")
        (app / "GameBox-Windows-Source.txt").write_text(
            "GameBox Windows compatibility uses MadeiraNative from Iridium 0.2.0.\n"
            "Iridium and Madeira contributors retain their copyrights.\n"
            "Official corresponding source archives and license notices: " + SOURCE + "\n"
            "Iridium source revision b7e24f9fb4dd17f5d940c4763123f2b00d0e121f\n"
            "Iridium source: https://github.com/intraducine/iridium\n"
            "Madeira source: https://github.com/willfaust/Madeira\n"
            "The associated license notices are included in legal/, licenses/ and Notices/.\n"
            "GameBox compatibility change: g_unix_open_pipe and server_pipe use their existing POSIX pipe/fcntl fallbacks; patch source in tools/stage_windows_runtime.py.\n",
            encoding="utf-8",
        )
        print(f"Staged {len(selected)} Windows runtime entries ({len(symlinks)} symbolic links)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", type=Path)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    stage(args.ipa, args.app)
