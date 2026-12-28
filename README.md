# GameBox —— iOS 版 JoiPlay 类启动器

把 JoiPlay 的思路搬到 iPhone/iPad：一个 App，导入游戏压缩包，自动识别引擎并全屏运行。

## 当前状态（v0.4.0）

**已实现引擎（全部不需要 JIT、不需要越狱）：**

| 引擎 | 识别方式 | 状态 |
|---|---|---|
| RPG Maker MV | `js/rpg_core.js` / `js/plugins.js` | ✅ 内置 WKWebView |
| RPG Maker MV + ModManager | `js/modManager.js` + `mods/`（如 Karryn's Prison 整合包） | ✅ 浏览器 Mod 兼容模式（v0.2.2） |
| RPG Maker MZ | `js/rmmz_core.js` | ✅ 内置 WKWebView |
| TyranoBuilder | `tyrano/` 目录 | ✅ 内置 WKWebView |
| 通用 HTML5 | 有 `index.html` 即收 | ✅ 内置 WKWebView |
| Ren'Py | 导入 APK/ZIP（`game/*.rpyc` / `.rpa`，支持 `assets/game`、`assets/x-game`、PC `game/`） | ✅ 原生运行时（Ren'Py 8.5.3，多游戏） |

**未实现（后续里程碑）：**

| 引擎 | 为什么难 | 计划 |
|---|---|---|
| RPG Maker XP/VX/VX Ace（RGSS） | 需要移植 mkxp-z 这类 Ruby/OpenGL 解释器 | 后续：评估 mkxp-z iOS 移植 |
| 任意 Android APK | iOS 沙盒不能执行任意 APK | 不承诺 |

## Ren'Py 模式说明（v0.2.1：通用多游戏）

GameBox 的二进制里同时包含 SwiftUI 游戏库和 Ren'Py 8.5.3 原生运行时（renios 静态库 + MetalANGLE）。Ren'Py 游戏和 MV/MZ/HTML5 一样进入同一个游戏库：

- 用「+」导入 **Ren'Py APK 或 ZIP**（支持 `assets/game/`、带 x- 前缀的 `assets/x-game/`、PC 的 `game/` 目录；APK 里若脚本在 `.rpa` 也可识别）
- 解压到 `Documents/RenPyGames/<游戏ID>/game/`，自动加入 `games.json`；可导入多个 Ren'Py 游戏，每个游戏独立目录与存档
- 点列表里的 Ren'Py 游戏 → 确认「退出并重启」→ App 退出，重新打开即进入 Ren'Py 8.5.3，并加载该游戏
- 玩完回游戏库：从后台划掉 GameBox 再重新打开（`renpy_mode` 标记已在进入 Ren'Py 时被消费）

启动切换细节：

- `Documents/renpy_mode`：`main.m` 检测到后用 SDL 启动 Ren'Py 模式，并立即删除该标记
- `Documents/renpy_target`：写入所选 Ren'Py 游戏相对 Documents 的路径（如 `RenPyGames/<uuid>`）；内嵌的 `base/main.py` 会读取它，找不到时回退到旧的 `Documents/renpygame`
- 存档隔离：`base/main.py` 把 iOS 的存档目录重定向到 `Documents/RenPySaves/<游戏键>/`，避免多个 Ren'Py 游戏共用同一存档目录
- 旧版遗留的 `Documents/renpygame` 会在首次启动时自动迁移成 `RenPyGames/<id>` 并加入游戏库

当前 Ren'Py 限制：
- 运行时固定为 **Ren'Py 8.5.3**（兼容大量 7.x/8.x 的 `.rpyc`；极老或依赖 Python 2 私有行为的游戏可能失败）
- 进入 Ren'Py 模式需要重启 App，不是同进程无缝跳转
- 目前不支持同时在后台运行两个 Ren'Py 游戏；也不支持在 App 内切换 Ren'Py 运行时版本 / RGSS / 原生 Android APK

## Mod 兼容模式（v0.2.2，针对带 ModManager 的 NW.js / MV 游戏）

像 Karryn's Prison 这类游戏，`www/js/main.js` 会在 `Scene_Boot` 之前调用：

```js
ModManager.getModsList()
ModManager.loadMods(mods)
```

原版 `modManager.js` 是 NW.js 的 Node 程序，在 WKWebView 里会因 `require('fs'/'path'/'process'/'util')` 失败而卡在启动前。GameBox 的处理方式：

- 自动识别：游戏的入口目录下同时存在 `js/modManager.js` 和 `mods/` 目录时，列表里显示 **“Mod 兼容”**
- 本地 HTTP 服务把对 `js/modManager.js` 的请求替换为 GameBox 的浏览器版 **ModManager 桥**
- 桥会读取 `mods/*.js` 里的 `// #MODS TXT LINES: ... END` 元数据，得到 Mod 名称、参数、依赖关系，按依赖顺序加载 `mods/<声明名>.js`；声明名可以带子目录（如 `KP_mod/KP_mod`、`CC_Mod/CC_Mod`）
- 加载前安装精简的 Node 兼容层：`require('fs' / 'path' / 'process' / 'util' / 'events' / 'os' / 'crypto' / 'nw.gui')`。读取类 fs API（`existsSync`、`readdirSync`、`readFileSync`、`statSync`、promises/回调版本）通过本地 HTTP 服务读取游戏目录
- 强制把 RPG Maker 的 `Utils.isNwjs()` 设为 `false`，避免核心的存档系统切到 Node fs；存档仍走 WebKit 浏览器存储
- 在游戏库长按游戏 → 可手动开关 **Mod 兼容模式**。

已通过模拟器端到端验证的 fixture：`ModsSettings → Alpha → Beta → sub/Gamma` 依赖顺序正确加载，`fs.existsSync`/`fs.readFileSync` 成功，`Utils.isNwjs() === false`。对 Karryn's Prison 整合包的元数据扫描得到 42 个 Mod（含子目录 Mod），依赖拓扑排序在 Node 测试中通过。

限制：
- 这是浏览器版兼容层，不是完整 Node.js。写文件/目录变更只在本次会话内保存；`crypto` 哈希为占位实现；使用原生模块或复杂 Node API 的 Mod 可能失败
- 原 ModManager 的 Mod 管理 UI 不提供；要关 Mod 可在长按菜单关闭 Mod 兼容模式（会走回原版 ModManager，通常仍卡启动）
- 特殊 ModManager 版本、非 `js/modManager.js` 路径需要在检测/桥接里加适配

## 固定辅助层：虚拟手柄 / 全键盘（v0.3.0，JoiPlay 风格）

辅助功能从 HTML5 专用改成 GameBox 的固定公共能力，HTML5 / RPG Maker MV/MZ / Tyrano 和 Ren'Py 原生模式都使用同一套控件、设置和按键模型：

- **左侧**：十字方向键（可滑动斜向，中心为确认）
- **右侧**：Z / X / CTRL_LEFT / SHIFT_LEFT / Q / R 圆形键
- **上方两侧**：ENTER / F2 / F8 / ESCAPE 长方形键
- 顶部固定控制：左上角退出、顶部中间箭头菜单、右上角键盘/齿轮设置
- 全键盘包含 QWERTY、数字、符号、F1–F12、方向/PgUp/PgDn/Home/End；Shift 可输入大写/符号
- 虚拟手柄与键盘设置按游戏保存在 `games.json`：启停、方向键/辅助键开关、透明度、按键大小、10 键映射、恢复默认
- **HTML5 系**：`WebController` 通过 JS 合成 `keydown`/`keyup` 注入页面
- **Ren'Py 原生模式**：`SDLAssistController` 通过 `SDL_PushEvent` 注入键盘事件和 `SDL_TEXTINPUT`；输入层放在 SDL 画面上方，并确保空白区域的触摸继续传给游戏
- Ren'Py 模式下也会显示顶部箭头/键盘/齿轮和右上角退出按钮；退出后重新打开 GameBox 会回到游戏库
- 新增游戏引擎时，只需要实现 `AssistInputSink`（keyDown/keyUp/tap/releaseAll/inputAction），并挂载辅助层即可复用这套功能

实现分层：

- `AssistInputSink`：引擎无关的输入接口
- `VirtualGamepadOverlay` / `FullKeyboardPanel` / `AssistGameMenu` / `AssistSettingsView`：公共 SwiftUI 控件
- `AssistOverlayHost`：SwiftUI 页面内嵌的完整辅助层（HTML5 使用）
- `NativeAssistOverlayController`：给原生/UIKit 画面上的分体式辅助层（Ren'Py 使用，空白区域触摸可穿透）

## 后台与内存（v0.3.3 / v0.3.4）

- 切到后台时暂停 WebAudio/HTML 媒体，避免后台继续发声
- **自动进度快照恢复已经从运行时移除**：旧版本会在崩溃或后台回收后用 `DataManager.makeSaveContents` 的快照自动回到地图；这种自动注入在 Mod 或插件在 SaveContents 之外维护状态时容易和真实存档不一致，已停用
- WebContent 被系统回收后，GameBox 仍会自动重新加载页面，但只回到游戏标题界面，由游戏自己的存档槽读取真实存档，不自动读取任何快照
- 页面启动时会清理旧版本遗留的 `__gamebox_bg_snapshot_v1`（localStorage）和 `__gamebox_bg_resume_v1`（IndexedDB）自动恢复快照
- v0.4.0 在内存警告后将新图片并发限制为 1，持续 15 秒。队列清空后补做 MV 缓存回收，MZ 保留在用位图。
- 监听 iOS 内存警告并清空 RPG Maker 图片缓存；进入后台时也清理一次未引用位图，降低 WebContent 内存压力
- 其它 HTML5/Tyrano 游戏没有统一的存档接口，只做后台音频暂停和通用内存调优

## 运行时内存优化（v0.3.5）

不跳过任何 Mod，也不修改游戏资源或画质，只优化 GameBox 持有的缓存生命周期：

- 收到 iOS 内存警告时：
  - 调用 `ImageManager.clear()` 清空 RPG Maker 图片缓存
  - 调用引擎自身的 `Graphics.callGC()` / `textureGC.run()` 触发纹理回收
  - 发送 WebKit `org.WebKit.lowMemory` Darwin 通知，触发 WebContent 的 `MemoryPressureHandler`
  - 通过 WKWebView/WKProcessPool 私有 selector 清理 BFCache、WebProcess 缓存并请求 JS 对象回收
  - 释放 GameBox 宿主的 `NSURLCache` 并调用 `malloc_zone_pressure_relief`
- 进入后台时执行较轻的同类清理，使用 `org.WebKit.memoryWarning`
- v0.3.6 起，游戏前台运行时每 20 秒主动发送一次 `org.WebKit.lowMemory`，不再只依赖 iOS 内存警告通知（真机日志显示 WebContent 可能在未发出 App 级内存警告时直接被回收）
- v0.3.7 改用常驻 `WebController` 内的 `Timer` 管理周期触发（SwiftUI `onReceive` 定时器在实际会话里未能触发），并记录 `periodic memory timer started/stopped`
- v0.3.8 在周期触发中增加 GameBox 深度清理：启动后前 3 个周期（约 20/40/60 秒）执行 `ImageManager.clear()` + `Graphics.callGC()`，之后每 60 秒执行一次；用来覆盖真机上 40–50 秒就被 WebContent 回收、又收不到 App 内存警告的启动阶段
- v0.3.8 给 RPG Maker MV/MZ 的 `Bitmap.load` 加全局并发限制：普通模式最多同时加载 4 张图片，低内存安全模式最多 2 张，降低标题/地图加载阶段的解码峰值；返回对象仍是原有异步 Bitmap，Mod 可继续用 `addLoadListener`
- v0.3.9 分别接入 MV 和 MZ 的原生图片请求入口，保留 Bitmap 构造、解码和监听流程；正在加载时暂停图片缓存驱逐，MV 按引擎的缓存预算回收，MZ 运行中的位图保留，两个引擎继续回收空闲 GPU 纹理
- v0.3.9 优化文件清单生成、断开的 HTTP 请求清理、大文件 Range 读取和大型压缩包导入；播放器退出时释放网络和 WebView 资源，诊断预览仅加载日志尾部
- v0.3.9 手动快照恢复请求仅消费一次，快照索引成功保存后才清理旧记录
- 日志会记录 `memory: trim image=... texture=...`、`memory warning: webkit pressure posted code=...`、`periodic memory pressure posted code=...`，以及带 GameBox 版本的 `player start`，便于验证效果
- 这些措施只降低峰值、减少缓存滞留，不能改变 iOS 对 WebContent 的进程内存上限

## 历史快照（v0.3.4）

- 仅对 RPG Maker MV/MZ 启用
- 进入地图后每 60 秒用 `DataManager.makeSaveContents` 拍一份快照，最多保留最近 10 份（约最近 10 分钟）
- 快照数据存在该游戏源的 IndexedDB（`__gamebox_snapshot_history_v1`），轻量索引存在 localStorage（`__gamebox_snapshot_index_v1`）
- 顶部中央箭头按钮旁新增历史快照按钮；点击打开列表，可查看时间、地图、游玩时间、大小
- 选择“读取”会先弹确认，确认后写入待恢复 id 并**重新加载整个页面**，让 Mod 和引擎重新初始化，然后再应用该快照并跳回地图
- 只有用户手动选择并确认才会恢复；闪退/WebContent 回收/重新打开 App 都不会自动使用历史快照
- 历史快照不替代游戏自身存档；加载后如果需要保存，建议使用游戏自身的存档槽

## 音频兼容（v0.2.11）

- RPG Maker 在手机 UA 下会按 `.m4a` / `.rpgmvm` 找音频，但很多 PC 包只带 `.ogg` / `.rpgmvo`
- GameBox 本地服务器在请求文件不存在时会尝试等价音频扩展回退（如 `.rpgmvm` → `.rpgmvo`、`.m4a` → `.ogg`），让 WebAudio 仍能加载并解密
- GameBox 启动时把 AVAudioSession 设为 `.playback`（可混音），静音拨片开启时游戏声音仍可播放
- 音频会话和回退只作用于播放器页面，不改动游戏目录里的原始文件

## 设置与诊断（v0.3.1）

游戏库右上角新增齿轮入口，进入统一的 GameBox 设置页；以后的通用功能都放在这里。

- **画质与内存（RPG Maker MV/MZ，下次启动生效）**
  - 默认原画，保留原始分辨率。原画、均衡、极限省内存分别并发加载 3、2、1 张图片，兼容的缓存 TTL 上限为 45、30、15 秒。
  - 均衡与极限模式在兼容的 PIXI 渲染器上缩小部分图片、标题和远景的显示纹理，目标最长边分别为 2048 和 1024 像素。保留原始解码图，缩放时可能额外占用画布内存。若出现显示异常，请切回原画。
- **自动跳过高内存 Mod（独立开关，升级时继承旧低内存开关）**
  - 默认关闭，由 `AppSettings` 持久化到 UserDefaults
  - 开启后对所有 RPG Maker MV/MZ 游戏生效，下次启动游戏时读取
  - 带 ModManager 的游戏在每次启动时分析每个 Mod：脚本体积，以及 `ImageManager`/`Bitmap` 等图片操作、缓存/预载、画布/纹理、批量文件扫描相关代码量；达到阈值的 Mod 自动跳过，不依赖固定名单
  - 被跳过的 Mod 和评分指标会写入 `gamebox-debug.log`，同时会连带跳过已经跳过 Mod 下的嵌套子模块
  - Ren'Py 与其他原生引擎的等效优化留待后续接入
- **诊断与日志**
  - 显示版本、设备、游戏数量、画质与 Mod 筛选状态、日志大小、可用空间
  - 预览最近 200 行 `gamebox-debug.log`
  - 导出诊断报告（设备/游戏摘要 + 完整日志）或原始日志文件，可经系统分享发送
  - 一键清空日志，不影响游戏数据和设置

## 使用

1. 把游戏打包成 zip（或直接选 apk，APK 本质是 zip，解压后自动找 `www/` 或 `assets/www/`）。
2. App 里「+」导入 → 自动解压、识别引擎。
3. 点游戏即全屏运行（HTML5 系）或重启进入 Ren'Py 模式（Ren'Py 游戏）；存档保存在 App 沙盒内，删除 App 会清掉存档。
4. Ren'Py 游戏导入后直接显示在游戏列表中，无需手动放入固定目录。

> 从电脑侧工具准备 Ren'Py 数据仍可用 `renpy/extract_renpy_apk.py`（它会把 APK 解成标准 `game/` 目录），但这不是 App 内导入的必要步骤。

## 构建（Windows 上无法本地编译 Swift，走 GitHub Actions）

`.github/workflows/build-ipa.yml` 会：

1. 下载 Ren'Py 8.5.3 SDK 和 renios
2. 用 `renpy/build_renpy_ios.sh` 组装 `renpy_runtime/`（base + prebuilt + MetalANGLE + ObjC 支持文件）
3. 安装 XcodeGen，用 `project.yml` 生成工程
4. `xcodebuild` Release 构建（`CODE_SIGNING_ALLOWED=NO`）
5. 用 `tools/mkipa.py` 打包 + 校验，上传 `GameBox.ipa`
6. 在 Actions 手动运行 `build-ipa` 并开启 `simulator_smoke`（默认开启），额外构建模拟器并执行普通模式、Ren'Py 和 Mod 冒烟测试；普通 push 直接生成 IPA

流水线缓存 Ren'Py 8.5.3 下载包、取消同一分支同类触发的过期任务，并在模拟器测试开始前上传 IPA。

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
- 大 APK 解压慢、占空间大；Ren'Py 只内置 8.5.3 一个运行时版本，尚未按游戏切换 7.x/8.x。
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
│   ├── ModManagerBridge.swift 浏览器版 ModManager + Node fs 兼容层
│   └── LocalHTTPServer.swift  127.0.0.1 本地静态服务 + Mod 桥接入口
├── tests/make_modgame_fixture.py  带 ModManager 的 MV 测试包生成器
├── renpy/
│   ├── build_renpy_ios.sh     组装 Ren'Py iOS 工程/base
│   ├── extract_renpy_apk.py   Ren'Py APK 解包 + x- 前缀处理
├── tools/mkipa.py             .app → ipa 打包 + 校验
└── .github/workflows/
    ├── build-ipa.yml          合并版 GameBox 构建 + 模拟器验证
    └── build-renpy.yml        独立 RenPyBox 构建 + 模拟器验证
```
