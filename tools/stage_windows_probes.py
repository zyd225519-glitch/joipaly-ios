import hashlib
import pathlib
import shutil
import struct
import sys
import zipfile

archive, app = map(pathlib.Path, sys.argv[1:])
root = pathlib.Path(__file__).resolve().parents[1] / "tests/windows-probes"
expected = "8c06a73d9fcdb7ef445b7a6143b8e77124f402c3b6c4cceeea0d00371ab3a85a"
assert hashlib.file_digest(archive.open("rb"), "sha256").hexdigest() == expected
dest = app / "WindowsProbes"
dest.mkdir()
for probe in ("entry", "d3d11"):
    shutil.copytree(root / "payload" / probe, dest / probe)
unity = dest / "unity"
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    for info in z.infolist():
        path = pathlib.PurePosixPath(info.filename)
        assert not path.is_absolute() and ".." not in path.parts and "\\" not in info.filename
        assert (info.external_attr >> 16) & 0o170000 != 0o120000
    z.extractall(unity)
for source in ("UNITY-LICENSE.txt", "UNITY-THIRD-PARTY-NOTICES.md", "README.md"):
    shutil.copy2(root / source, dest / source)
for path in (dest / "entry/entry.exe", dest / "d3d11/d3d11.exe", unity / "15 Puzzle.exe"):
    data = path.read_bytes()
    offset = struct.unpack_from("<I", data, 60)[0]
    assert data[:2] == b"MZ" and data[offset:offset+4] == b"PE\0\0"
    assert struct.unpack_from("<H", data, offset+4)[0] == 0x8664
    print(path.name, "Windows x64", len(data))
assert (unity / "UnityPlayer.dll").is_file()
assert (unity / "15 Puzzle_Data/Managed/Assembly-CSharp.dll").is_file()
assert (unity / "MonoBleedingEdge").is_dir()
graphics_probe = (dest / "d3d11/d3d11.exe").read_bytes()
assert b"GPU_CLEANUP_OK" in graphics_probe and b"PROCESS_TERMINATE_REQUEST=%d" in graphics_probe
assert b"TerminateProcess" in graphics_probe
print("All three Windows probes packaged")
