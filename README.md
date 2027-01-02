# CloseCrab App（iOS / macOS / watchOS）

Fork 自 [livekit-examples/agent-starter-swift](https://github.com/livekit-examples/agent-starter-swift)，
改造成连接 CloseCrab 常驻房间的原生多端客户端。上游 README 见 `upstream/main`。

## 主要功能

- **多房间切换**：一个 bot 对应一个常驻房间；房间列表从服务端 `/api/rooms` 拉取并带本地缓存，会话中途可随时切换，在线 / 忙碌 / 离线 / 未知状态一目了然。
- **文字聊天**：流式消息展示、Markdown 与代码块渲染、断线后按序号补拉历史记录、任务步骤详情与工作卡片。
- **回复播放控制**：本地缓存回放、暂停 / 继续 / 重播 / 前进后退 10 秒 / 跳过本段、直播时移缓冲、多端播放状态同步，以及过期历史语音重新生成。
- **图片和文件**：选取、压缩与上传附件，下载缓存、全屏缩放查看、代码语法高亮 / Markdown 预览与系统分享。
- **引用和表情回应**：长按消息引用回复、查看与发送表情回应，支持消息选中与拷贝。
- **A2UI 卡片**：基于官方 Swift 渲染器（`Vendor/A2UI/`）渲染升级版选项卡、操作确认卡与场景卡（看板、讲课、清单、表格、投屏），支持外链图点击全屏放大与磁盘缓存，以及讲课投屏画板。
- **三档语音模式与头部手势**：支持按住说话（含外接麦克风物理静音键与 AirPods 耳机静音手势）、语音常开等模式切换，以及基于 AirPods 运动的头部手势（点头 / 摇头确认）。
- **本地一键版本机发现**：配合 CloseCrab 本地一键版自动探测 `http://127.0.0.1:17880/api/local/info`，无需云端依赖即可在 Mac 上接入本机 bot。
- **watchOS 与锁屏卡片（Live Activity）**：内置 Apple Watch 端（按住录音发送与快捷遥控）及表盘组件，iPhone 端支持锁屏实时活动、灵动岛进度、活脸动画与快捷回复。

## 代码结构（相对上游的改动）

业务逻辑与界面已按分层收拢到 `VoiceAgent/Modules/`（26 个模块）与 `VoiceAgent/DevOnly/`，
主入口仅保留 `VoiceAgent/VoiceAgentApp.swift`，与上游文件的冲突面极小。
各模块职责、文件清单与对应契约见对应目录下的 `README.md`，完整分层设计见 [`docs/architecture.md`](docs/architecture.md)。

| 层级 | 模块 | 概述 |
|---|---|---|
| 0–1 底层与契约 | `CrabFoundation`、`CrabContract`、`CrabDesign`、`CrabGestureCore`、`CrabVoiceCore` | 持久化与诊断日志、跨端签名与元数据契约、设计系统与通用组件、头部手势核心、按住说话与手表协议规则 |
| 2–3 传输与音频基础 | `CrabFace`、`CrabTransport`、`CrabActivityShared`、`CrabAudio` | 活脸模型与绘制、取票与重连策略、锁屏扩展共享模型、`AVAudioSession` 策略与硬件路由 |
| 4–6 领域层 | `CrabChat`、`CrabPlayback`、`CrabFiles`、`CrabLecture`、`CrabLiveActivity`、`CrabLocation`、`CrabRooms`、`CrabVoiceInput`、`CrabWatchLink`、`CrabCards` | 聊天仓库与同步、回放与时移、附件收发与预览、讲课模型、锁屏活动控制、定位、房间与名片、语音输入、手表桥接、A2UI 卡片仓库与媒体 |
| 7–8 界面层 | `CrabChatUI`、`CrabDiagnostics`、`CrabLectureUI`、`CrabRoomList`、`CrabSettings`、`CrabSidebar` | 聊天页与步骤页、诊断与电量、讲课投屏画板、房间列表、设置与扫码配对、侧边栏容器 |
| 9 装配壳 | `CrabAppShell` | 多房间槽位装配、根视图、配置观察层、闲置休眠、通知、系统媒体中心与 Mac 菜单栏/窗口命令 |
| 开发与扩展 | `VoiceAgent/DevOnly/`、`CloseCrabActivity/`、`CloseCrabWatch/`、`CloseCrabWatchWidget/` | 界面回归测试入口、iOS 锁屏实时活动扩展、watchOS App 与表盘组件 |

此外移除了上游的官网演示连接器、visionOS 支持、未使用的屏幕共享扩展及 `com.apple.developer.networking.multipath` 权限；保留了预连接音频缓冲。

## 怎么构建

1. 使用 Xcode 打开 `VoiceAgent.xcodeproj`（工程采用 `PBXFileSystemSynchronizedRootGroup`，目录内 `.swift` 自动加入对应 target）。
2. 在各 target 的 Signing & Capabilities 中选择自己的开发团队并按需修改 Bundle Identifier（`DEVELOPMENT_TEAM` 已留空）。
3. 连接真机后选择 `VoiceAgent` scheme 编译运行。

**部署目标**（以 `VoiceAgent.xcodeproj/project.pbxproj` 为准）：

- iOS 26.0
- macOS 26.0
- watchOS 26.0

## 离线测试与检查

无需连接真机即可验证纯逻辑与分层约束（Linux 需安装 docker，自动使用 `swift:6.2-noble`；macOS 直接使用本机 Swift 工具链）：

```bash
python3 tools/run-offline-tests.py   # 全部离线测试（Tests/ 下每个文件一个程序），汇总通过 / 失败 / 需要 Mac
tools/typecheck-rules.sh             # 纯 Foundation 源文件整体类型检查，要求 0 错误
python3 tools/arch-deps.py check     # 分层违规不得超过 docs/architecture-baseline.tsv
```

基线数据见 [`docs/test-baseline.md`](docs/test-baseline.md)，测试编写与 iPhone 真机界面回归见 [`Tests/README.md`](Tests/README.md)，
架构与分批重构计划见 [`docs/architecture.md`](docs/architecture.md)。

## 第一次运行与配对

打开设置页完成服务端地址与设备配对：

- **服务器地址**：填写你的 CloseCrab 签票服务入口，例如 `https://<your-server>/native`。
- **信令地址覆盖**：通常留空，由服务端按入口返回对应 WebSocket 地址（例如 `wss://<your-server>/native/lk`）；仅在需要临时切换域名时填写。
- **设备配对（`device_hmac`）**：
  - 线上取票采用**按设备签发**的 `device_hmac`（请求头 `X-CC-Device`、`X-CC-Ts`、`X-CC-Sig`），设备 ID 需匹配 `^[A-Za-z0-9_-]{1,64}$`，密钥为 64 位小写十六进制字符串。
  - **iPhone**：在设置页使用 **App 内扫码配对**扫描配对二维码（密钥全程不出 App，不经由自定义 URL scheme 跳转）；也支持手动填写。
  - **Mac**：在设置页手动填写设备 ID 与密钥。
  - 密钥存储在系统 Keychain（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），不跨设备同步。
  - 旧的共享密钥签法（`shared_hmac`）在契约 1.0 中已标记**废弃**，仅保留用于本地一键版（`127.0.0.1:17880`）。
- **设备时钟**：签名包含秒级时间戳，服务端校验时间窗（±300 秒），请开启系统自动对时。

## 服务端与跨端契约

本客户端对接 [CloseCrab](https://github.com/yangwhale/CloseCrab) 服务端，所有 HTTP 取票、RPC、参与者属性、数据消息、文本流与字节流均以跨端契约 1.0 为准：

- 接口说明与时序：[`docs/livekit-cross-end-contract.md`](https://github.com/yangwhale/CloseCrab/blob/main/docs/livekit-cross-end-contract.md)
- 机器可读正本：[`contracts/app-livekit.v1.json`](https://github.com/yangwhale/CloseCrab/blob/main/contracts/app-livekit.v1.json)
- Swift 端对拍说明：[`docs/app-contract-swift.md`](https://github.com/yangwhale/CloseCrab/blob/main/docs/app-contract-swift.md)

## 跟上游同步

```bash
git fetch upstream
git merge upstream/main    # 改动集中在 VoiceAgent/Modules/ 与 VoiceAgent/DevOnly/，冲突面很小
```

## 第三方许可

bot「活脸」（`VoiceAgent/Modules/CrabFace/`）的眼睛轮廓、眼皮切法、头饰与动作节奏移植自第三方项目，
**许可与本仓库的 MIT 不同**：

| 来源 | 用在哪 | 许可 | 全文 |
|---|---|---|---|
| [AgentTouch](https://github.com/wentong2022-arch/agenttouch)（`firmware/src/face.cpp` 等） | `CCFaceMotion.swift`、`CCFaceView.swift`、`CCFaceGlyph.swift`、`CCFaceGrokEyes.swift` | PolyForm Noncommercial 1.0.0 —— **仅限非商业用途**。Required Notice: Copyright (c) 2026 yuwentong (https://github.com/wentong2022-arch/agenttouch) | [`THIRD_PARTY_LICENSES/AgentTouch-PolyForm-Noncommercial-1.0.0.txt`](THIRD_PARTY_LICENSES/AgentTouch-PolyForm-Noncommercial-1.0.0.txt) |
| [GrokBot](https://github.com/nasawz/GrokBot)（grok 皮肤的 25 组眼睛坐标，经 AgentTouch 转录） | `CCFaceGrokEyes.swift` | BSD-3-Clause，Copyright (c) 2026, nasawz | [`THIRD_PARTY_LICENSES/GrokBot-BSD-3-Clause.txt`](THIRD_PARTY_LICENSES/GrokBot-BSD-3-Clause.txt) |
| [marked](https://github.com/markedjs/marked) v18.4.1（Markdown → HTML，npm 包 lib/marked.umd.js 原样内嵌） | `CCMarkedJS.swift` | MIT，Copyright (c) 2018+ MarkedJS、(c) 2011-2018 Christopher Jeffrey；含 Markdown 原作 BSD 声明 (c) 2004 John Gruber | [`THIRD_PARTY_LICENSES/marked-MIT.txt`](THIRD_PARTY_LICENSES/marked-MIT.txt) |
| [highlight.js](https://github.com/highlightjs/highlight.js) v11.12.0（代码配色，npm 包 `@highlightjs/cdn-assets` 的 highlight.min.js「common」36 种语言 ＋ 11 个语法文件原样内嵌；GitHub / GitHub Dark 主题配色） | `CCHighlightJS.swift`、`CCFileViewerRules.swift`（主题颜色） | BSD-3-Clause，Copyright (c) 2006, Ivan Sagalaev；(c) 2006-2026 Josh Goebel and other contributors | [`THIRD_PARTY_LICENSES/highlight.js-BSD-3-Clause.txt`](THIRD_PARTY_LICENSES/highlight.js-BSD-3-Clause.txt) |

分发包含这些文件的构建时，需一并附带对应许可条款与上述 Required Notice。

## 文档

- [`docs/architecture.md`](docs/architecture.md) — 模块分层架构与分批重构记录
- [`docs/ios-mic-indicator.md`](docs/ios-mic-indicator.md) — 麦克风橙点排查记录
- [`docs/power-profile-2026-09-22.md`](docs/power-profile-2026-09-22.md) — 电量实测结论
- [`docs/mac-audio-input-devices.md`](docs/mac-audio-input-devices.md) — Mac 麦克风输入设备切换实测存档
- [`docs/apple-platform-notes-2026.md`](docs/apple-platform-notes-2026.md) — Apple 平台适配笔记
- [`docs/visual-redesign-2026.md`](docs/visual-redesign-2026.md) — 视觉改版记录
