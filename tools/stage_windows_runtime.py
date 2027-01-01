#!/usr/bin/env python3
"""Stage the public, pinned Iridium 0.2.0 Windows backend into GameBox's app.

The GPL/AGPL source and license notices are identified in the installed bundle.
The runner deliberately extracts only the Windows runtime and its dependencies.
"""
import argparse
import hashlib
import os
from pathlib import Path, PurePosixPath
import re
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

# loader_ios.c fatal_error: the pinned function formats its message into x19,
# sends it only to os_log, then calls pthread_exit(NULL). This abandons the
# main WineProcessBridge thread without updating running/exit status.
# Keep its varargs formatting and boundedly write the complete diagnostic to
# stderr; then use the runtime's existing TLS-aware wine_ios_exit(126) helper.
# The helper longjmps to WineProcessBridge's normal cleanup on its main thread
# and retains the upstream pthread_exit fallback for other threads.
LOADER_FATAL_OFFSET = 0x10982F4
LOADER_FATAL_ORIGINAL = (
    0x9000F9A0, 0xF9433C00, 0x52800201, 0x94510652,
    0x340001E0, 0x9000A248, 0xFD46E500, 0xBD0003E0,
    0xF80043F3, 0x90FF7B40, 0x91000000, 0x9000F9A1,
    0xF9433C21, 0x9000EB43, 0x91396063, 0x910003E4,
    0x52800202, 0x52800185, 0x945101D8, 0xD2800000,
    0x945106E6,
)
LOADER_FATAL_REPLACEMENT = (
    0xAA1303E0, 0x52808001, 0x94510896, 0xAA0003E2,
    0xAA1303E1, 0x52800040, 0x94510985, 0x52800FC0,
    0x94003ED7, 0xD503201F, 0xD503201F, 0xD503201F,
    0xD503201F, 0xD503201F, 0xD503201F, 0xD503201F,
    0xD503201F, 0xD503201F, 0xD503201F, 0xD503201F,
    0xD503201F,
)


def patch_loader_fatal_exit(data: bytearray) -> None:
    count = len(LOADER_FATAL_ORIGINAL)
    if len(LOADER_FATAL_REPLACEMENT) != count:
        raise ValueError("Unexpected loader fatal patch length")
    actual = struct.unpack_from("<" + "I" * count, data, LOADER_FATAL_OFFSET)
    if actual != LOADER_FATAL_ORIGINAL:
        raise ValueError("Unexpected loader fatal_error implementation")
    struct.pack_into("<" + "I" * count, data, LOADER_FATAL_OFFSET, *LOADER_FATAL_REPLACEMENT)
    print("MadeiraNative: loader fatal errors use bounded stderr and Wine exit cleanup")


# InternalCommandLibrary's constructor loads _dxmt_command_len and takes the
# address of the original embedded command metallib. Its compiled bytes use
# MSL 4.1, which iOS 18 rejects. Change the address calculation to load a
# pointer from the first 8 bytes of that same writable __DATA slot.
# GameBox installs the verified, immutable iOS 18 metallib data there before
# Wine startup. This avoids imposing the original 169522-byte slot capacity
# on the freshly compiled library, and does not affect other Metal libraries.
DXMT_COMMAND_OFFSET = 0x303A038
DXMT_COMMAND_LENGTH_OFFSET = 0x306366C
DXMT_COMMAND_LENGTH = 169522
DXMT_COMMAND_SHA256 = "406da1833885b0c56c67876c6ecfb143de5275277b80d3a22c7f8c676a537684"
DXMT_COMMAND_INSTRUCTION = 0x13CE13C

# Each PE D3D11 module has its own command library, independent of the native
# constructor. These offsets identify the pinned binaries and their array size
# variables; keep all section addresses and unrelated bytes intact.
DXMT_PE_COMMAND_LENGTH = 170898
DXMT_PE_COMMAND_SHA256 = "a2ff41477817a6ce380da0acc3d2b2e0a7a66925b7f4864d8f8410a8520e8a08"
DXMT_PE_MODULES = (
    ("arm64ec-windows", 0x2C1014, 0x2EABA8, "e7db92f7ef72a8d0ecc3a68ebb3cee0359c1cf3ca5ab561fb19994557b26be17"),
    ("aarch64-windows", 0x27D014, 0x2A6BA8, "66e65874ea727f21422157c9fde66d0a009ded3e0653c1b479528c5b6a771f05"),
    ("i386-windows", 0x22B014, 0x254BA8, "848c70aff3ff319317799752d4e4dc15bdd3873b0416714fa13621033a30aa24"),
)

# The pinned ARM64EC FEX allocates a 16 MiB call-return predictor stack per
# translated thread. Its emitted JIT bounds are [base+2 MiB, base+6 MiB),
# with the initial pointer at base+4 MiB. An 8 MiB allocation preserves that
# geometry and both guard pages. Update the reservation, commit, zero scrub,
# exception bounds, full-range cache reset and diagnostics together. The
# native framework's separate FEX implementation is intentionally untouched.
FEX_ARM64EC_SHA256 = "db392f2bf751410e30bea45f34395ecc892a3330b91002596dcc10d272a6b03e"
FEX_CALLRET_PATCHES = (
    # ResetCallRetStack: decommit, recommit, full-range byte counters and log.
    (0x00F924, 0x52A02001, 0x52A01001),
    (0x00F944, 0x52A02001, 0x52A01001),
    (0x00F9E4, 0x52A02009, 0x52A01009),
    (0x00FA2C, 0x52A0200A, 0x52A0100A),
    (0x00FAE8, 0x52A0200A, 0x52A0100A),
    (0x00FBBC, 0x5288000C, 0x5284000C),
    # CompileBlock: diagnose only addresses inside the real reservation.
    (0x0130CC, 0x52A0201A, 0x52A0101A),
    (0x013104, 0x52A0201A, 0x52A0101A),
    (0x01314C, 0x52A02009, 0x52A01009),
    # InitializeThread: 8 MiB + 2 guard pages, commit and zero scrub.
    (0x10A650, 0x72A0201B, 0x72A0101B),
    (0x10A6B0, 0x72A02002, 0x72A01002),
    (0x10A704, 0x72A02002, 0x72A01002),
    (0x10A730, 0x72A02001, 0x72A01001),
    (0x10A7C8, 0x52A02001, 0x52A01001),
    (0x10A7E8, 0x52A02008, 0x52A01008),
    (0x10A85C, 0xF17FF2DF, 0xF15FF2DF),
    (0x10A8EC, 0x52A02008, 0x52A01008),
    # HandleAccessViolation, including its inlined frontend copy.
    (0x10AA40, 0x72A02009, 0x72A01009),
    (0x10BF7C, 0x72A02008, 0x72A01008),
)


def patch_fex_callret_stack(app: Path) -> None:
    path = app / "arm64ec-windows/xtajit64.dll"
    data = bytearray(path.read_bytes())
    if hashlib.sha256(data).hexdigest() != FEX_ARM64EC_SHA256:
        raise ValueError("Unexpected ARM64EC FEX image for call-return stack patch")
    for offset, expected, replacement in FEX_CALLRET_PATCHES:
        if struct.unpack_from("<I", data, offset)[0] != expected:
            raise ValueError(f"Unexpected FEX instruction at {offset:#x}")
        struct.pack_into("<I", data, offset, replacement)
    # GetInfoThread's vector: allocation base - one page, end + one page.
    bounds_offset = 0x365B10
    if struct.unpack_from("<qq", data, bounds_offset) != (-0x1000, 0x1001000):
        raise ValueError("Unexpected FEX call-return stack bounds")
    struct.pack_into("<qq", data, bounds_offset, -0x1000, 0x801000)
    path.write_bytes(data)
    print("ARM64EC FEX: 8 MiB call-return stack, original 2..6 MiB guard window and 4 MiB initial pointer")


def dxmt_function_names(blob: bytes) -> set[bytes]:
    names = set()
    for match in re.finditer(b"NAME", blob):
        start = match.end()
        if start + 2 > len(blob):
            continue
        size = struct.unpack_from("<H", blob, start)[0]
        name = blob[start + 2:start + 2 + size]
        if 2 <= size <= 128 and len(name) == size and re.fullmatch(rb"[A-Za-z_][A-Za-z_0-9]*\x00", name):
            names.add(name[:-1])
    return names


def patch_dxmt_pe_command_libraries(app: Path) -> None:
    library = (app / "GameBoxDXMTCommand.metallib").read_bytes()
    if not 1024 <= len(library) <= DXMT_PE_COMMAND_LENGTH or not library.startswith(b"MTLB"):
        raise ValueError("Rebuilt DXMT command library does not fit the PE slot")
    if struct.unpack_from("<Q", library, 16)[0] != len(library):
        raise ValueError("Invalid rebuilt metallib length")
    names = dxmt_function_names(library)
    for arch, offset, length_offset, digest in DXMT_PE_MODULES:
        path = app / arch / "d3d11.dll"
        data = bytearray(path.read_bytes())
        if data[:2] != b"MZ" or hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f"Unexpected pinned D3D11 image: {arch}")
        end = offset + DXMT_PE_COMMAND_LENGTH
        original = bytes(data[offset:end])
        if (hashlib.sha256(original).hexdigest() != DXMT_PE_COMMAND_SHA256 or
                struct.unpack_from("<I", data, length_offset)[0] != DXMT_PE_COMMAND_LENGTH):
            raise ValueError(f"Unexpected embedded DXMT library: {arch}")
        if len(names) != 40 or names != dxmt_function_names(original):
            raise ValueError(f"DXMT command function mismatch: {arch}")
        data[offset:end] = library.ljust(DXMT_PE_COMMAND_LENGTH, b"\0")
        struct.pack_into("<I", data, length_offset, len(library))
        path.write_bytes(data)
        print(f"{arch}/d3d11.dll: embedded Metal 3.1 library, {len(library)} bytes, {len(names)} functions")


def patch_dxmt_command_pointer(data: bytearray) -> None:
    if struct.unpack_from("<I", data, DXMT_COMMAND_LENGTH_OFFSET)[0] != DXMT_COMMAND_LENGTH:
        raise ValueError("Unexpected DXMT command library size")
    original = data[DXMT_COMMAND_OFFSET:DXMT_COMMAND_OFFSET + DXMT_COMMAND_LENGTH]
    if hashlib.sha256(original).hexdigest() != DXMT_COMMAND_SHA256:
        raise ValueError("Unexpected embedded DXMT command library")
    # Validate the surrounding sequence: adrp x8, len page; ldr w1,[x8,#0x66c];
    # adrp x0, data page; add x0,x0,#0x38; bl DispatchData_alloc_init.
    expected = (0xB000E4A8, 0xB9466D01, 0x9000E360, 0x9100E000, 0x94019061)
    if struct.unpack_from("<5I", data, DXMT_COMMAND_INSTRUCTION - 12) != expected:
        raise ValueError("Unexpected DXMT InternalCommandLibrary constructor")
    struct.pack_into("<I", data, DXMT_COMMAND_INSTRUCTION, 0xF9401C00)  # ldr x0,[x0,#0x38]
    print("MadeiraNative: DXMT command library uses the iOS 18 resource supplied by GameBox")


def build_dxmt_command_library(app: Path) -> None:
    source_dir = Path(__file__).resolve().parents[1] / "NativeRuntime/dxmt"
    source = source_dir / "dxmt_command.metal"
    if not source.is_file():
        raise FileNotFoundError(source)
    import tempfile
    with tempfile.TemporaryDirectory(prefix="gamebox-dxmt-") as temporary:
        air = Path(temporary) / "dxmt_command.air"
        library = app / "GameBoxDXMTCommand.metallib"
        subprocess.run([
            "xcrun", "-sdk", "iphoneos", "metal", "--target=air64-apple-ios18.0",
            "-std=metal3.1", "-c", str(source), "-o", str(air)
        ], check=True)
        subprocess.run(["xcrun", "-sdk", "iphoneos", "metallib", "-o", str(library), str(air)], check=True)
        raw = library.read_bytes()
        if not raw.startswith(b"MTLB") or len(raw) < 1024:
            raise ValueError("Invalid rebuilt DXMT command library")
        print(f"DXMT Metal 3.1 command library: {len(raw)} bytes sha256={hashlib.sha256(raw).hexdigest()}")
        shutil.copy2(source_dir / "LICENSE", app / "GameBox-DXMT-LICENSE.txt")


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
    patch_loader_fatal_exit(data)
    patch_dxmt_command_pointer(data)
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
            # App resigner/extractor handling of POSIX symlinks can vary.
            # These are read-only PE aliases; ship the exact target bytes at
            # every alias path so the native loader can open DLLs directly.
            source = (target.parent / value).resolve()
            if target.parent.name == "arm64ec-windows" and source.parent.name == "aarch64-windows":
                if not source.is_file():
                    raise ValueError(f"Missing Windows PE alias target: {source}")
                shutil.copy2(source, target)
            else:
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
        for key in ("ntdll.dll", "apisetschema.dll", "kernel32.dll", "kernelbase.dll"):
            alias = app / "arm64ec-windows" / key
            source = app / "aarch64-windows" / key
            if alias.is_symlink() or alias.read_bytes() != source.read_bytes():
                raise ValueError(f"Invalid materialized Windows boot DLL: {key}")
        build_dxmt_command_library(app)
        patch_dxmt_pe_command_libraries(app)
        patch_fex_callret_stack(app)
        patch_native_pipe_compatibility(app / "Frameworks/MadeiraNative.framework/MadeiraNative")
        (app / "GameBox-Windows-Source.txt").write_text(
            "GameBox Windows compatibility uses MadeiraNative from Iridium 0.2.0.\n"
            "Iridium and Madeira contributors retain their copyrights.\n"
            "Official corresponding source archives and license notices: " + SOURCE + "\n"
            "Iridium source revision b7e24f9fb4dd17f5d940c4763123f2b00d0e121f\n"
            "Iridium source: https://github.com/intraducine/iridium\n"
            "Madeira source: https://github.com/willfaust/Madeira\n"
            "The associated license notices are included in legal/, licenses/ and Notices/.\n"
            "GameBox compatibility change: g_unix_open_pipe and server_pipe use their existing POSIX pipe/fcntl fallbacks; patch source in tools/stage_windows_runtime.py.\n"
            "GameBox compatibility change: materialize ARM64EC PE aliases and route loader fatal errors to stderr and the existing Wine exit helper.\n"
            "GameBox compatibility change: rebuilt dxmt_command.metal with MSL 3.1 for iOS 18, using its original MIT source and license. The native constructor reads the runtime resource pointer. The three D3D11 PE modules embed the same rebuilt library with corrected lengths.\n"
            "GameBox compatibility change: ARM64EC FEX call-return predictor stacks reserve and reset 8 MiB while preserving the original guard window and initial pointer. Exact pinned-image patch in tools/stage_windows_runtime.py.\n",
            encoding="utf-8",
        )
        print(f"Staged {len(selected)} Windows runtime entries ({len(symlinks)} symbolic links)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", type=Path)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    stage(args.ipa, args.app)
