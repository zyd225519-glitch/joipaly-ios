# GameBox —— iOS 版 JoiPlay 类启动器

把 JoiPlay 的思路搬到 iPhone/iPad：一个 App，导入游戏压缩包，自动识别引擎并全屏运行。

## 当前状态（v0.2）

**已实现引擎（全部不需要 JIT、不需要越狱）：**

| 引擎 | 识别方式 | 状态 |
|---|---|---|
| RPG Maker MV | `js/rpg_core.js` / `js/plugins.js` | ✅ 内置 WKWebView |
| RPG Maker MZ | `js/rmmz_core.js` | ✅ 内置 WKWebView |
| TyranoBuilder | `tyrano/` 目录 | ✅ 内置 WKWebView |
| 通用 HTML5 | 有 `index.html` 即收 | ✅ 内置 WKWebView |
| Ren'Py | `Documents/renpygame/game` 存在 | ✅ 原生运行时（v0.2 新增） |

**未实现（后续里程碑）：**

| 引擎 | 为什么难 | 计划 |
|---|---|---|
| RPG Maker XP/VX/VX Ace（RGSS） | 需要移植 mkxp-z 这类 Ruby/OpenGL 解释器 | 后续：评估 mkxp-z iOS 移植 |
| 任意 Android APK | iOS 沙盒不能执行任意 APK | 不承诺 |
| Ren'Py 8.x 通用导入 | 目前 Ren'Py 游戏需要按下方方式准备数据；尚未在 App 内提供 Ren'Py APK 导入 | 后续：加入 Ren'Py ZIP/APK 导入 |

## Ren'Py 模式说明（v0.2 新增）

GameBox 的二进制里同时包含 SwiftUI 游戏库和 Ren'Py 8.5.3 原生运行时（renios 静态库 + MetalANGLE），通过 `Documents/renpy_mode` 标记文件在启动时切换：

- **普通模式**（默认）：进入 GameBox 游戏库，播放 HTML5 / MV / MZ / Tyrano。
- **Ren'Py 模式**：`main.m` 检测到 `Documents/renpy_mode` 后，启动 Ren'Py SDL 运行时；启动时会自动删除标记，下次重新打开默认回普通模式。
- 当 `Documents/renpygame/game/script.rpyc` 存在时，GameBox 首页会出现 **“Ren'Py 游戏”** 一行；点击后确认，App 退出，重新打开即进入 Ren'Py。
- 玩完回游戏库：从后台划掉 GameBox，再重新打开。

### Ren'Py 游戏数据准备

Ren'Py 8.5.3 运行时内置在 App 里，游戏数据放在 App 的Documents 下：

```
Documents/renpygame/game/   ← Ren'Py 的 game 目录内容（.rpyc / 图片 / 音频 / tl 等）
```

从 APK 提取时（例如本项目测试的《火影的养子 0.13》，`assets/x-game/...` 有 `x-` 前缀保护）：

```bash
python3 renpy/extract_renpy_apk.py game.apk /path/to/Documents/renpygame/game
```

该脚本会识别 `assets/x-game/` 或标准 `assets/game/`，去掉每层路径的 `x-` 前缀，跳过 cache / saves / exe 等。

当前限制：
- 同时只支持 **一个** Ren'Py 游戏（`Documents/renpygame` 固定位置）。
- 进入 Ren'Py 模式需要重启 App，不是同一进程内无缝跳转。
- 运行时要匹配脚本版本；本项目实测 7.4.11 与 8.x 混合脚本用 **Ren'Py 8.5.3** 可以加载（7.4.11 会在 `font_manager.rpyc` 等 5 字段脚本上失败）。

## 使用

1. 把游戏打包成 zip（或直接选 apk，APK 本质是 zip，解压后自动找 `www/` 或 `assets/www/`）。
2. App 里「+」导入 → 自动解压、识别引擎。
3. 点游戏即全屏运行；存档保存在 App 沙盒内，删除 App 会清掉存档。
4. Ren'Py 游戏按上面的方式放入 `Documents/renpygame/game` 后，在首页点“Ren'Py 游戏”。

## 构建（Windows 上无法本地编译 Swift，走 GitHub Actions）

`.github/workflows/build-ipa.yml` 会：

1. 下载 Ren'Py 8.5.3 SDK 和 renios
2. 用 `renpy/build_renpy_ios.sh` 组装 `renpy_runtime/`（base + prebuilt + MetalANGLE + ObjC 支持文件）
3. 安装 XcodeGen，用 `project.yml` 生成工程
4. `xcodebuild` Release 构建（`CODE_SIGNING_ALLOWED=NO`）
5. 用 `tools/mkipa.py` 打包 + 校验，上传 `GameBox.ipa`
6. 另构建模拟器版本，自动验证普通模式截图与 Ren'Py 模式（The Question）截图

RenPyBox 独立测试流水线（`.github/workflows/build-renpy.yml`）仍保留，用于单独验证 Ren'Py 8.5.3 iOS 运行时。

## 安装到 iPhone

- 下载 artifact 里的 `GameBox.ipa`（未签名）
- 用 **SideStore / AltStore** 或你自己的证书签名安装
- App 只用到普通沙盒 API（文件导入 + WKWebView + 内置 Ren'Py），不需要 JIT / 特殊 entitlement
- SideStore 免费账号有 3 个同时安装 App 名额；GameBox 本身已占一个，覆盖更新不增加名额

## 已知限制

- MV/MZ 用 NW.js `fs` 写存档的版本：WebKit 垫片只兜底不崩溃，写文件类存档可能失败；优先用网页部署版（localStorage 存档）的游戏。
- 某些 Mod 插件会在数据库加载前调用 `StorageManager`（例如《Unholy Maiden》的 `SOP_Achievements.js`），需要按游戏做延迟加载补丁；这是游戏 Mod 的浏览器模式问题，不是引擎普遍问题。
- Ren'Py 混合版本脚本需用 8.5.3；只有 7.4.11 运行时的备选不再使用。
- 大 APK 解压慢、占空间大；Ren'Py 数据目前需要手动放 Documents/renpygame。
- 键盘/手柄映射、存档导出、缩放设置在路线图上。

## 目录

```
joiplay-ios/
├── project.yml                XcodeGen 工程定义（含 Ren'Py 链接配置）
├── Sources/
│   ├── main.m                 双模式入口（GameBox / Ren'Py）
│   ├── GameBoxApp.swift       GameBox 的 UIKit AppDelegate
│   ├── LibraryView.swift      库界面 + 导入 + Ren'Py 入口
│   ├── GameStore.swift        解压 / 引擎识别 / 持久化
│   ├── Game.swift             游戏模型
│   ├── PlayerView.swift       全屏 WebView + MZ 全屏缩放修正
│   └── LocalHTTPServer.swift  127.0.0.1 本地静态服务
├── renpy/
│   ├── build_renpy_ios.sh     组装 Ren'Py iOS 工程/base
│   ├── extract_renpy_apk.py   Ren'Py APK 解包 + x- 前缀处理
├── tools/mkipa.py             .app → ipa 打包 + 校验
└── .github/workflows/
    ├── build-ipa.yml          合并版 GameBox 构建 + 模拟器验证
    └── build-renpy.yml        独立 RenPyBox 构建 + 模拟器验证
```
