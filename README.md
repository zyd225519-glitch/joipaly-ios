# GameBox —— iOS 版 JoiPlay 类启动器

把 JoiPlay 的思路搬到 iPhone/iPad：一个 App，导入游戏压缩包，自动识别引擎并全屏运行。

## 当前状态（v0.1）

**已实现引擎（HTML5 系，不需要 JIT、不需要越狱）：**

| 引擎 | 识别方式 | 状态 |
|---|---|---|
| RPG Maker MV | `js/rpg_core.js` / `js/plugins.js` | ✅ |
| RPG Maker MZ | `js/rmmz_core.js` | ✅ |
| TyranoBuilder | `tyrano/` 目录 | ✅ |
| 通用 HTML5 | 有 `index.html` 即收 | ✅ |

**未实现（后续里程碑）：**

| 引擎 | 为什么难 | 计划 |
|---|---|---|
| Ren'Py | 需要把 Ren'Py iOS 引擎（Python + SDL）编进 App，且游戏与引擎版本绑定 | v2：Mac/Xcode 构建 renpy-ios，先支持单个游戏打包 |
| RPG Maker XP/VX/VX Ace（RGSS） | 需要移植 mkxp-z 这类 Ruby/OpenGL 解释器 | v3：评估 mkxp-z iOS 移植 |
| 任意 Android APK | iOS 沙盒不能执行任意 APK | 不承诺；Husk 这类翻译层是另一条路 |

## 使用

1. 把游戏打包成 zip（或直接选 apk，APK 本质是 zip，解压后自动找 `www/` 或 `assets/www/`）。
2. App 里「+」导入 → 自动解压、识别引擎。
3. 点游戏即全屏运行；存档保存在 App 沙盒内，删除 App 会清掉存档。

支持：音频自动播放、全屏/横竖屏、NW.js 垫片（`window.nw` / `process` / `require('fs')` 的 WebKit 兜底）。

## 构建（在 Windows 上无法本地编译 Swift，走云端）

把仓库推到 GitHub：

```bash
git init && git add -A && git commit -m "GameBox"
git branch -M main
git remote add origin https://github.com/<你的账号>/joiplay-ios.git
git push -u origin main
```

Actions（`.github/workflows/build-ipa.yml`）会：

1. 安装 XcodeGen，用 `project.yml` 生成工程
2. `xcodebuild` Release 构建（`CODE_SIGNING_ALLOWED=NO`）
3. 用 `tools/mkipa.py` 打包 + 校验
4. 上传 `GameBox.ipa` artifact

## 安装到 iPhone

- 下载 artifact 里的 `GameBox.ipa`（未签名）
- 用 **SideStore / AltStore** 或你自己的证书签名安装
- 本 App 只用到普通沙盒 API（文件导入 + WKWebView），不需要 JIT / 特殊 entitlement

## 已知限制

- MV/MZ 用 NW.js `fs` 写存档的版本：WebKit 垫片只兜底不崩溃，写文件类存档可能失败；优先用网页部署版（localStorage 存档）的游戏。
- Tyrano 视具体版本可能依赖旧式文件 API，遇到黑屏把游戏发我调垫片。
- 大 APK 解压慢、占空间大；导入进度条暂未做。
- 键盘/手柄映射、存档导出、缩放设置在路线图上。

## 目录

```
joiplay-ios/
├── project.yml                XcodeGen 工程定义
├── Sources/
│   ├── GameBoxApp.swift       App 入口
│   ├── LibraryView.swift      库界面 + 导入
│   ├── GameStore.swift        解压 / 引擎识别 / 持久化
│   ├── Game.swift             游戏模型
│   └── PlayerView.swift       全屏 WebView + NW.js 垫片
├── tools/mkipa.py             .app → ipa 打包 + 校验
└── .github/workflows/build-ipa.yml
```
