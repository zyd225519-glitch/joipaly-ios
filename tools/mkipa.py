#!/usr/bin/env python3
"""mkipa —— 跨平台 ipa 打包/校验工具

Windows / Linux / macOS 都能跑（纯标准库），负责把 Theos 或 Xcode 产出的
`.app` 目录打成规范 ipa，并做结构校验。

用法：
    # 打包
    python tools/mkipa.py app/.theos/_/var/jb/Applications/iosloc.app -o dist/iosloc.ipa

    # 指定 bundle id（避免和已装的冲突）
    python tools/mkipa.py Some.app -o dist/out.ipa --set-bundle-id com.yg.other

    # 校验现成 ipa
    python tools/mkipa.py --check dist/iosloc.ipa

ipa 结构（iOS 安装器只认这个）：
    Payload/
        iosloc.app/
            iosloc          <- Mach-O 可执行，名字必须等于 CFBundleExecutable
            Info.plist
            ...
"""
from __future__ import annotations

import argparse
import hashlib
import os
import plistlib
import shutil
import sys
import tempfile
import zipfile

MACHO_MAGIC = {
    b"\xcf\xfa\xed\xfe": "Mach-O 64-bit (arm64)",
    b"\xce\xfa\xed\xfe": "Mach-O 32-bit",
    b"\xca\xfe\xba\xbe": "Mach-O FAT (universal)",
    b"\xbe\xba\xfe\xca": "Mach-O FAT (LE)",
    b"\xca\xfe\xba\xbf": "Mach-O FAT64",
}
SKIP_NAMES = {".DS_Store", "__MACOSX"}


def die(msg: str) -> None:
    print(f"[mkipa] 失败: {msg}")
    sys.exit(1)


def check_app(app: str) -> dict:
    """校验 .app，返回 Info.plist 内容。"""
    if not os.path.isdir(app):
        die(f"{app} 不是目录（要传 .app 目录，不是 ipa）")
    info_path = os.path.join(app, "Info.plist")
    if not os.path.exists(info_path):
        die(f"{app} 里没有 Info.plist")
    with open(info_path, "rb") as f:
        try:
            info = plistlib.load(f)
        except Exception as e:  # noqa: BLE001
            die(f"Info.plist 解析失败: {e}")

    exe = info.get("CFBundleExecutable")
    bid = info.get("CFBundleIdentifier")
    if not exe:
        die("Info.plist 缺少 CFBundleExecutable")
    if not bid:
        die("Info.plist 缺少 CFBundleIdentifier")
    exe_path = os.path.join(app, exe)
    if not os.path.exists(exe_path):
        die(f"可执行文件不存在: {exe}（Info.plist 说叫这个名字）")

    with open(exe_path, "rb") as f:
        head = f.read(4)
    kind = MACHO_MAGIC.get(head)
    if kind is None:
        print(f"[mkipa] 警告: {exe} 的前 4 字节是 {head.hex()}，不像 Mach-O。"
              f"设备上安装后会闪退 —— 常见原因是只编了 deb 里的符号链接或空文件。")
    else:
        print(f"[mkipa] 可执行: {exe}  ({kind}, {os.path.getsize(exe_path) / 1024:.0f} KiB)")

    print(f"[mkipa] bundle: {bid}  version {info.get('CFBundleShortVersionString', '?')}"
          f"  minOS {info.get('MinimumOSVersion', '?')}")
    return info


def rewrite_bundle_id(app: str, new_id: str) -> None:
    info_path = os.path.join(app, "Info.plist")
    with open(info_path, "rb") as f:
        info = plistlib.load(f)
    info["CFBundleIdentifier"] = new_id
    with open(info_path, "wb") as f:
        plistlib.dump(info, f)
    print(f"[mkipa] bundle id 改成 {new_id}")


def build_ipa(app: str, out: str, set_bundle_id: str | None = None) -> str:
    app = os.path.abspath(app.rstrip("/\\"))
    info = check_app(app)
    if set_bundle_id:
        rewrite_bundle_id(app, set_bundle_id)
        info = dict(info, CFBundleIdentifier=set_bundle_id)

    app_name = os.path.basename(app)
    if not app_name.endswith(".app"):
        die(f"目录名必须以 .app 结尾: {app_name}")

    out = os.path.abspath(out)
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)

    staging = tempfile.mkdtemp(prefix="mkipa_")
    payload_app = os.path.join(staging, "Payload", app_name)
    os.makedirs(os.path.dirname(payload_app), exist_ok=True)
    shutil.copytree(app, payload_app, symlinks=True)

    count = 0
    total = 0
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        z.writestr("Payload/", b"")
        z.writestr(f"Payload/{app_name}/", b"")
        for root, dirs, files in os.walk(payload_app):
            dirs[:] = [d for d in dirs if d not in SKIP_NAMES]
            rel_dir = os.path.relpath(root, staging).replace(os.sep, "/")
            if rel_dir != "Payload/" + app_name:
                z.writestr(rel_dir + "/", b"")
            for name in files:
                if name in SKIP_NAMES:
                    continue
                src = os.path.join(root, name)
                rel = os.path.relpath(src, staging).replace(os.sep, "/")
                # Windows ARM64EC Wine modules link to sibling ARM64 files.
                # Preserve these known bundle links as the upstream IPA does.
                if os.path.islink(src) and "/arm64ec-windows/" in rel:
                    link = os.readlink(src)
                    if os.path.isabs(link) or not os.path.realpath(src).startswith(os.path.realpath(payload_app) + os.sep):
                        die(f"Unsafe Windows runtime link: {rel}")
                    zi = zipfile.ZipInfo(rel)
                    zi.create_system = 3
                    zi.external_attr = (0o120777 & 0xFFFF) << 16
                    z.writestr(zi, link.encode("utf-8"))
                    count += 1
                    continue
                st = os.stat(src)
                zi = zipfile.ZipInfo.from_file(src, rel)
                zi.external_attr = (0o100644 & 0xFFFF) << 16
                zi.compress_type = zipfile.ZIP_DEFLATED
                if os.access(src, os.X_OK) and name == info.get("CFBundleExecutable"):
                    zi.external_attr = (0o100755 & 0xFFFF) << 16
                with open(src, "rb") as f:
                    z.writestr(zi, f.read())
                count += 1
                total += st.st_size
    shutil.rmtree(staging, ignore_errors=True)

    size = os.path.getsize(out)
    sha = hashlib.sha256(open(out, "rb").read()).hexdigest()
    print(f"\n[mkipa] 已生成 {out}")
    print(f"        文件 {count} 个 / 未压缩 {total / 1024:.0f} KiB / ipa {size / 1024:.0f} KiB")
    print(f"        sha256 {sha[:32]}…")
    print("        安装：TrollStore 直接点开；越狱机用 Filza / `dpkg -i` 走 deb 更省事")
    return out


def check_ipa(path: str) -> int:
    if not os.path.exists(path):
        die(f"{path} 不存在")
    bad = 0
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        # 从所有条目路径里推断 .app 目录，不依赖是否写了目录项
        app_dirs = sorted({n[: n.index(".app/") + 5] for n in names
                           if n.startswith("Payload/") and ".app/" in n})
        if len(app_dirs) != 1:
            print(f"[check] ✗ Payload 下应恰好有 1 个 .app，实际 {len(app_dirs)}: {app_dirs}")
            bad += 1
        if not any(n.startswith("Payload/") for n in names):
            print("[check] ✗ 缺少 Payload/ 目录，iOS 不认")
            bad += 1
        app_dir = app_dirs[0] if len(app_dirs) == 1 else None
        if app_dir:
            info_name = app_dir + "Info.plist"
            if info_name not in names:
                print(f"[check] ✗ {info_name} 不存在")
                bad += 1
            else:
                info = plistlib.loads(z.read(info_name))
                exe = info.get("CFBundleExecutable")
                exe_name = app_dir + str(exe)
                if exe_name not in names:
                    print(f"[check] ✗ 可执行 {exe_name} 不存在")
                    bad += 1
                else:
                    head = z.read(exe_name)[:4]
                    kind = MACHO_MAGIC.get(head)
                    if kind:
                        print(f"[check] ✓ 可执行 {exe}: {kind}")
                    else:
                        print(f"[check] ✗ {exe} 不是 Mach-O（{head.hex()}）")
                        bad += 1
                print(f"[check] ✓ bundle {info.get('CFBundleIdentifier')} "
                      f"v{info.get('CFBundleShortVersionString', '?')}")
        print(f"[check] 条目 {len(names)} 个，大小 {os.path.getsize(path) / 1024:.0f} KiB")
    if bad == 0:
        print("[check] 结构合法")
    return 1 if bad else 0


def main() -> int:
    p = argparse.ArgumentParser(description="把 .app 打成 ipa / 校验 ipa")
    p.add_argument("app", nargs="?", help=".app 目录")
    p.add_argument("-o", "--out", default="dist/app.ipa", help="输出 ipa 路径")
    p.add_argument("--set-bundle-id", help="改写 Info.plist 的 CFBundleIdentifier")
    p.add_argument("--check", metavar="IPA", help="只校验一个现成 ipa")
    a = p.parse_args()

    if a.check:
        return check_ipa(a.check)
    if not a.app:
        p.error("要么给 .app，要么用 --check")
    build_ipa(a.app, a.out, a.set_bundle_id)
    return 0


if __name__ == "__main__":
    sys.exit(main())
