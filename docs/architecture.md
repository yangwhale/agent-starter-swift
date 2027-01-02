# App 代码结构：现状、目标结构与分批计划

> 状态：设计稿（2027-01-02，基于 `main` 的 `7481712`）。**只审计、不改 App 代码。** 执行的人照第六节分批做，
> 每批做完回来在第十节打勾、写实际情况。
>
> 配套文件：
> - [`tools/arch-deps.py`](../tools/arch-deps.py)：文件级依赖、环、按搬迁表预演模块级依赖与分层违规（只用 Python 标准库，不编译、不执行被分析的代码）
> - [`docs/architecture-moves.tsv`](architecture-moves.tsv)：逐文件搬迁对照表的机器可读版（236 行，一个源文件一行）
> - [`docs/architecture-baseline.tsv`](architecture-baseline.tsv)：分层违规基线，`tools/arch-deps.py check` 对照它（第 0 批加）
> - [`tools/run-offline-tests.py`](../tools/run-offline-tests.py)、[`tools/typecheck-rules.sh`](../tools/typecheck-rules.sh)：离线测试总入口、纯逻辑类型检查关卡（第 0 批加，基线见 [`docs/test-baseline.md`](test-baseline.md)）
>
> 服务端（CloseCrab 仓库）去年底做过同样的事，方法照搬：现状依赖 → 目标分层 → 逐文件对照表 → 分批 → 分层检查。
> 两端接口的正本在 CloseCrab 仓库 [`docs/livekit-cross-end-contract.md`](https://github.com/yangwhale/CloseCrab/blob/main/docs/livekit-cross-end-contract.md)，
> 聊天页消息流设计在 [`docs/app-chat-pipeline-design.md`](https://github.com/yangwhale/CloseCrab/blob/main/docs/app-chat-pipeline-design.md)。

## 零、一页纸结论

- **现状**：自己的代码 236 个 Swift 文件、79,905 行（不含 `Vendor/` 里原样引入的 A2UI，也不含测试）。
  iPhone / iPad / Mac / visionOS 共用的 `VoiceAgent` 一个 target 装了 229 个文件，其中 `VoiceAgent/CloseCrab/` 一个平铺目录就有 176 个文件、60,277 行。
  **全部代码在一个 Swift 模块里**，没有任何编译期边界。按「用到了别的文件里声明的名字」算，
  有 **90 个文件（44,084 行）互相可达**，是一个大环。
- **三个枢纽**把大环拧在一起：
  1. `CCRoomSlot`（在 `CCRooms.swift`）：一个房间的全部家当，**65 个文件**提到它 —— 功能对象挂在它身上，功能文件又反过来 `extension CCRoomSlot`；
  2. `CCStore` / `CloseCrabConfig`：配置层认识十来个功能的枚举（语音模式、讲课布局、活脸皮肤……），下层依赖上层；
  3. `CCAudioSessionPolicy`（2,179 行）：音频会话逐个点名本地播放器、外接麦、耳机手势、头部手势。
- **目标**：26 个模块、10 层，外加各 target 入口一层（第三节）。模块名用 `Crab` 前缀（`CrabChat`、`CrabPlayback`…），类型名保留 `CC` 前缀，**两者永不撞名**。
  每个模块内部固定分 `Rules/`（只依赖 Foundation，Linux 上能测）、`Live/`（LiveKit、音频、系统服务）、`Views/`（界面）。
- **载体不用本地 Swift Package，用 Xcode 原生静态库 target**。`Vendor/A2UI/VENDORED.md` 记着原因：受管控的 Mac 上要避免 SwiftPM 生成并执行
  `*-manifest` 可执行文件。A2UI 的 9 个静态库 target 已经在那台 Mac 上编过、装过，是现成先例。模块边界和 Swift Package 一样，只是装在 Xcode 工程里。
- **分三个阶段，不求一次到位**：
  - **A 只分目录**（第 0～7 批）：还在一个 target 里，`git mv` 加机械拆文件，**不加 `public`、不改逻辑**。
    工程用的是 Xcode 16 的同步文件夹，目录里的文件自动进 target，工程文件只需改 12 条扩展 / 手表的成员例外路径。
  - **B 依赖倒置**（第 8～13 批）：一条反向依赖一批，真重构，碰热路径的要实机回归。
  - **C 切 target**（第 14 批起）：自下而上，某个模块向上的违规清零了才切成静态库，从此由编译器守边界。
- **按搬迁表预演**：只搬不拆时，模块之间还有 **74 对违规（170 对文件）**。其中 50 对是 R1（`CCRoomSlot`），
  其余按第五节 R2～R11 分批消掉。
- **验证**：能编译、能装机的只有一台 Mac。Linux 上能做的是纯逻辑：现有 74 个离线测试（docker `swift:6.2-noble`），
  外加本次实测的一条新关卡 —— **74 个只依赖 Foundation 的文件（约 2 万行）可以一起在 Linux 上通过类型检查**（第七节）。
- **待拍板**见第九节。头一条：旧聊天页和第 0 步原型还留着（约 2,800 行），要不要删。

---

## 一、现状

### 1.1 怎么算的

```bash
python3 tools/arch-deps.py stats      # 文件 / 行数 / 平台分叉 / 单例 / 测试覆盖 / 框架 import
python3 tools/arch-deps.py files      # 文件级出度入度
python3 tools/arch-deps.py cycles     # 文件级强连通分量
python3 tools/arch-deps.py modules --planned docs/architecture-moves.tsv --edges 5   # 按搬迁表预演模块级依赖与违规
python3 tools/arch-deps.py why CCStore.swift CCLook.swift                          # A 用到了 B 的哪些名字
```

整个 App 是一个模块，文件之间没有 `import`，只能近似：先扫每个文件在花括号深度 0 声明的类型 / 函数 / 全局变量（`#if` 块里的也算），
再加上 `extension` 里声明的环境值和方法（短名字不收）；然后把每个文件去掉注释和字符串后切标识符，命中别的文件声明的名字就记一条边。
同名局部变量会误报，`extension X` 算作依赖 `X` 所在文件（这本来就是真依赖）。**数字看量级和方向，精确边界以编译器为准**，第 C 阶段切了 target 以后编译器会替我们查。

### 1.2 数字（2027-01-02，`main` `7481712`）

**Target**

| target | 平台 | 自己的文件 | 说明 |
|---|---|---|---|
| `VoiceAgent` | iOS / iPadOS / macOS / visionOS 26 | 229 个，77,959 行 | 主 App。`VoiceAgent/` 是同步文件夹，目录里的 `.swift` 自动进来 |
| `CloseCrabWatch` | watchOS 26 | 2 ＋ 共享 2 | 另外从主 App 目录借编 `CCVoiceNoteRules`、`CCWatchProtocol`（成员例外） |
| `CloseCrabWatchWidget` | watchOS 26 | 1 | 表盘组件 |
| `CloseCrabActivity` | iOS 26 | 3 ＋ 共享 10 | 锁屏卡片 / 灵动岛；借编活脸 4 个、锁屏类型 2 个、`CCQuickReply` 等 10 个文件 |
| `BroadcastExtension` | iOS / visionOS | 1（9 行） | 上游屏幕共享扩展，没用到，README 说删 target 要在 Xcode 界面上做所以留着 |
| A2UI 9 个静态库 | 同主 App | `Vendor/A2UI/` | 原样引入，不用 SwiftPM（见 `VENDORED.md`） |
| 界面回归 | iOS | `UITests/`（独立工程） | XCUITest，真机跑，不引用 App 源文件路径 |

**第三方**：LiveKit SDK 用自己的 fork（`client-sdk-swift`，钉 `cf47515`，基于官方 2.17.0；上游 starter 已经升到 2.21.0，升级流程见 `docs/livekit-sdk-upgrade.md`）；
`components-swift` 0.1.7；A2UI `v0.14.0+swift` 及其依赖 `swift-json-schema`、`swift-collections`（vendored）；
内嵌 JS：highlight.js 11.12.0、marked 18.4.1（作为 Swift 字符串，`CCHighlightJS.swift` 1,488 行、`CCMarkedJS.swift`）。
工程设置：Swift 6、**默认隔离 `MainActor`**（`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`）、全部部署目标 26.0（README 里写的 iOS 18 / macOS 15 已过时）。

**文件与行数**

| 目录 | 文件 | 行数 |
|---|---|---|
| `VoiceAgent/CloseCrab/` | 176 | 60,277 |
| `VoiceAgent/Chat/`（含 `Spike/` 6 个、`UITest/` 4 个） | 34 | 15,439 |
| `VoiceAgent/` 其余（入口 ＋ 上游留下的 App / ControlBar / Helpers / Interactions / Media / AudioOptions） | 19 | 2,242 |
| 手表 / 表盘 / 锁屏扩展 / 屏幕共享 | 7 | 1,946 |
| `Tests/`（离线纯逻辑测试） | 74 | 17,993 |
| `UITests/`（XCUITest） | 4 | 1,223 |

≥1,000 行的 12 个：`HeadGestureDetector` 2,895、`CCAudioSessionPolicy` 2,179、`ChatView` 2,051、`CCRooms` 1,625、`CCHighlightJS` 1,488（第三方）、
`CCStepsView` 1,398、`CCRootView` 1,372、`CCBubbleText` 1,271、`CCSettingsPages` 1,186、`CCMacChatLayout` 1,143、`CCChatList` 1,105、`CCFaceMotion` 1,065。
改得最勤的也是它们：12 月以来 `ChatView` 81 次提交、`CCRooms` 58、`CCRootView` 56、`CCVoiceNote` 53、`CCAudioSessionPolicy` 52。

**平台分叉**：111 个文件里有 `#if os(...)`，共 586 处；整个文件只编一个平台的：只 iOS 19 个、只 macOS 9 个。
`os(visionOS)` 单独出现 10 处、`os(iOS) || os(visionOS)` 35 处 —— 没人装 visionOS 版（待拍板）。

**全局单例**：`static let shared` 43 个，分布在 39 个文件；自家单例的 `.shared` 调用 672 处、分布在 82 个文件（不含 `UIApplication.shared` 这类系统单例）。
被提到最多的：`CCRoomSlot` 65 个文件、`CCRooms` 43、`CCDiagLog` 34、`CCAudioSessionPolicy` 28、`CCStore` 26、`CCLocalReplyPlayer` 23（含注释里提到的）。

**LiveKit 接触面**：46 个文件 `import LiveKit`；直接调 RPC / 文本流 / 字节流 / 属性接口（`performRpc`、`registerRpcMethod`、`registerTextStreamHandler`、`sendFile`……）
的有 **47 处，分散在 22 个文件**。没有一层把它们收起来，升级 SDK 时要挨个看。

**跨端名字**：源码里 `"cc.*"` 字面量 98 个、46 个文件，其中一部分是本地键（UserDefaults、界面测试的 accessibility id）。
和契约文档对了一遍，有两个 RPC 名字契约文档里没有：`cc.ping`（探活，故意调一个服务端没注册的方法，回 1400 就算活着）和 `cc.label`（运动采集模式，App 注册给服务端调）。

**测试**：`Tests/` 74 个文件，每个是一个独立的可执行程序（`main.swift` ＋ 手写 `check()`，约 4,800 处断言），
没有 XCTest target、不进 CI、没有总入口；每个文件头上写着要把哪几个源文件拷到一起编，路径写死 `VoiceAgent/CloseCrab/…`，有 12 个文件没写跑法。
有同名测试的源文件 68 个、22,346 行；只 import Foundation 的源文件 76 个、21,081 行。

**CI**：`.github/workflows/ci.yaml` 会在托管 macOS 上编三个平台 ＋ SwiftLint / SwiftFormat。
实际上 12-07 手动触发过 8 次，**runner 一次都没排上**（报 "The job was not acquired by Runner"），之后 push 也没产生过运行记录。等于没有 CI。

### 1.3 环

- **文件级**：最大的强连通分量 **90 个文件、44,084 行**（另有三个两文件小环：手表两文件、`AudioOptions` ⇄ `CCStore`、原型两文件）。
- 拉成大环的边几乎都经过三个枢纽：
  - 功能对象 → `CCRoomSlot`：附件、引用、表情、名片、历史音频、回放、讲课、诊断……拿到槽位再 `slot.session.room` 去发 RPC；
    槽位反过来持有这些对象（`let attach: CCAttachSender`、`let feed: CCChatFeed`……）。
  - `CCStore` → 功能枚举：`CCVoiceMode`、`CCStageLayout`、`CCFaceSkin`、`VoiceProcessingMode`、`CCAppearance`、`CCIdleSleepPolicy`、`CCRoomSelection`、`CCDeviceAuthRules`。
  - `CCAudioSessionPolicy` / `CCPTTPause` → 每个播放器：`CCLocalReplyPlayer`、`CCPlaySyncDriver`、`CCCardAudio`、`CCHistoryAudio`、`CCLiveTimeshift`，以及 `CCExternalMic`、`CCHeadsetMute`、`CCNowPlaying`、`HeadGestureDetector`。

### 1.4 结构性问题（按影响排）

| # | 问题 | 数字 | 后果 |
|---|---|---|---|
| P1 | 一个模块、一个平铺目录 | 176 个文件一个目录；0 条编译期边界 | 找代码靠记忆；任何文件能用任何东西，依赖只增不减 |
| P2 | `CCRoomSlot` 是万能上下文 | 65 个文件提到 | 改槽位牵动全 App；功能没法单独测 |
| P3 | 配置层认识功能 | `CCStore` 依赖 8 个功能类型 | 加一个设置就要动最底层 |
| P4 | 音频会话点名所有播放器 | `CCAudioSessionPolicy` 2,179 行、出度 14 | 加一种播放就要改音频会话；语音热路径上的改动都挤在这个文件 |
| P5 | 两套聊天页并存 | 旧 `ChatView` 列表约 790 行 ＋ 第 0 步原型 6 个文件 1,979 行 | `CCChatRowView` 和旧列表里有成对的同名小函数（`mine`、`theirs`、`bubbleLimit`、`quoteAction`……）；新页默认开，旧页只靠 `cc.chatPipelineOff` 开关留着 |
| P6 | 没有传输层 | 22 个文件 47 处直接调 LiveKit 数据接口 | SDK 升级、fork 补丁的影响面摸不清 |
| P7 | 跨端名字散落 | 98 个 `"cc.*"` 字面量在 46 个文件；2 个 RPC 名不在契约里 | 服务端改名时 App 这边靠 grep |
| P8 | 扩展 / 手表靠「成员例外」借编文件 | 12 条路径写在工程文件里 | 被借的文件一旦引用了别的文件，扩展就编不过，只有在 Mac 上才发现 |
| P9 | 测试没有总入口 | 74 个程序，各自写死路径 | 搬任何文件都要手改测试头；没人能一键跑全 |
| P10 | 开发期代码在正式 target | 原型 ＋ 界面测试入口 10 个文件 2,817 行 | `ChatView` 里挂着原型的探针 `CCSpikeMarker` |

值得保留、要写进规矩的好习惯：**「动手那一层 ＋ `XxxRules` 纯规则」成对出现**（`CCVoiceNote` / `CCVoiceNoteRules`、`CCAttention` / `CCAttentionRules`……），
纯规则只依赖 Foundation、有离线测试、做过变异测试；文件头写清「为什么」。目标结构把这个习惯变成目录：`Rules/`。

---

## 二、约束

1. **能编译、能装机的只有一台受管控的 Mac。** Linux 开发机上没有 Xcode，SwiftUI、UIKit、AppKit、LiveKit 一行都编不了。
2. **Santa 管着那台 Mac。** 已知事实：
   - Debug 构建的 App 可执行文件只是一个启动壳，业务代码在旁边的 `*.debug.dylib` 里，由 `dlopen` 加载，不走 `execve`；壳的哈希跨构建不变，所以批过一次一直能跑。
     按这个机制，**静态库会链进这个 dylib，不新增可执行文件**，应该不影响这条（第 14 批第一次切静态库时在 Mac 上亲眼确认）。
   - 本地 Swift Package 会让 SwiftPM 生成并执行 `*-manifest` 可执行文件，`VENDORED.md` 明确为此避开了 SwiftPM。**所以不用本地 Swift Package。**
   - 动态 framework 会多出新的 Mach-O 文件，没验证过，**不用**。
   - 模拟器也被拦，界面回归只能真机；Mac 上不跑 XCUITest。
3. **iPhone 和 Mac 两端一起改、一起装**（仓库惯例）。每批的验证都是两端。
4. **工程文件别用命令行大改。** README 里记着：命令行改 `.pbxproj` 容易改出打不开的工程。新建 target、删 target 在 Xcode 界面上做；
   A 阶段只允许改成员例外路径这种一行的文本改动，改完在 Xcode 里打开确认。
5. **默认隔离 `MainActor`。** 新建的静态库 target 要设同样的 `SWIFT_DEFAULT_ACTOR_ISOLATION` 和 Swift 版本，否则同一段代码搬过去语义会变。
   Linux 上编要加 `-default-isolation MainActor`（`Tests/README.md` 已写）。
6. **改动频繁。** 两周 210 次提交，热文件就是大文件。搬家批次要挑没有并行分支的时候，一批一天内合进 `main`。

---

## 三、目标结构

### 3.1 一览

```
VoiceAgent/                       iPhone / iPad / Mac App target（目录名是上游留下的，不改，改了要动一堆构建设置）
├── VoiceAgentApp.swift            [10] @main，只做装配
├── Info.plist, Assets…            资源原地不动
├── DevOnly/                       [10] 界面回归入口、（待删的）原型；后续包进 #if DEBUG
└── Modules/                       A 阶段：分目录，仍由 VoiceAgent target 编；C 阶段：逐个挪到仓库根 Modules/ 并切成静态库
    ├── CrabFoundation/            [0]  诊断日志、启动参数、配置读写（CCStore）、耗电计数、纯工具
    ├── CrabContract/              [1]  跨端契约：地址拼装与签名、签票错误码、RPC / topic / 属性名（新增 CCWire）、回复元数据、状态行
    ├── CrabDesign/                [1]  颜色、字、主题、背景、触感、点击区、在线点、看图、通用导航环境值、聊天排版令牌
    ├── CrabVoiceCore/             [1]  按住说话的纯规则、手机↔手表消息格式（手表也链它）
    ├── CrabGestureCore/           [1]  头部手势的滤波 / 分类 / 答题臂 / 遥测（纯逻辑）
    ├── CrabTransport/             [2]  房间连接（从 CCRoomSlot 拆出的 CCRoomConnection）、取票、重连 / 探活策略、麦克风策略、音频选项
    ├── CrabFace/                  [2]  活脸（锁屏扩展也链它）
    ├── CrabActivityShared/        [3]  锁屏卡片 App 与扩展共用的类型、快捷回复规则
    ├── CrabAudio/                 [3]  音频会话、让麦、后台麦、选麦规则、按住说话暂停播放、提示音、音量柱、语音模式控件
    ├── CrabChat/                  [4]  消息模型与仓库、补拉、引用、表情、步骤、处理中卡片规则、附件元数据、聊天 LiveKit 接入（CCChatFeed）
    ├── CrabPlayback/              [4]  回复语音：本地队列、本地回放、服务端播放状态同步、遥控、时移、历史音频、播放条
    ├── CrabLecture/               [5]  讲课画板模型与规则（界面在 CrabLectureUI）
    ├── CrabRooms/                 [5]  房间目录、选择、本机一键版发现、房间图标、bot 名片、bot 状态
    ├── CrabVoiceInput/            [5]  按住说话、录音留档、外接麦静音键、耳机静音手势、语音附件合并
    ├── CrabFiles/                 [5]  附件收发与缓存、文件查看、分享、Quick Look、内嵌 JS
    ├── CrabLiveActivity/          [5]  锁屏卡片 App 这一半
    ├── CrabLocation/              [5]  位置
    ├── CrabWatchLink/             [5]  手表 App 这一半
    ├── CrabCards/                 [6]  A2UI 卡片仓库、主题、卡片里的媒体和录音
    ├── CrabChatUI/                [7]  聊天页：列表、气泡、输入栏、步骤页、引用 / 菜单、Mac 聊天头和输入框
    ├── CrabLectureUI/             [8]  讲课全屏画板、投屏
    ├── CrabRoomList/              [8]  会话列表、房间抽屉、顶部方块、Mac 左栏
    ├── CrabSidebar/               [8]  右侧栏（Mac / iPad）
    ├── CrabSettings/              [8]  设置页、扫码配对、音色试听
    ├── CrabDiagnostics/           [8]  诊断页、日志导出与上传、外设输入日志、运动采集
    └── CrabAppShell/              [9]  CCRoomSlot 装配 ＋ CCRooms 槽位管理、根视图与三种布局、闲置休眠、注意力、
                                          本地通知、系统媒体中心、头部手势运行时、Mac 菜单 / 窗口
CloseCrabWatch/ CloseCrabWatchWidget/ CloseCrabActivity/ BroadcastExtension/   [10] 各 target 入口，原地不动
Tests/<模块>/                     离线纯逻辑测试，按模块分目录
```

方括号是层号。**上层可以依赖下层，下层不许依赖上层，同层之间也不许**（例外登记在 `tools/arch-deps.py` 的 `SAME_LAYER_OK`，目前为空）。
分层表写在 `tools/arch-deps.py` 顶部的 `LAYERS`，**改分层先改那里，再改本节**。

依赖方向一句话：**契约和设计系统在最下面；领域（聊天、播放、房间、语音）在中间，不碰界面；界面功能块在上面，彼此不引用；App 壳把它们接起来。**
扩展 target 只链最下面几层：锁屏扩展链 `CrabDesign` ＋ `CrabFace` ＋ `CrabActivityShared`，手表链 `CrabVoiceCore`（C 阶段切出来以后，12 条成员例外全部删掉）。

### 3.2 每个模块放什么、不放什么

| 模块 | 放 | 不放 | 判据 |
|---|---|---|---|
| `CrabFoundation` | `CCDiagLog`、启动参数（`CCPowerTest`）、`CCStore` 的通用读写、`CCPowerCount`、链接安全判定这类纯工具 | 任何功能的键和类型（B 阶段 R2 以后） | 换一个 App 也能原样用 |
| `CrabContract` | 跟服务端说好的东西：名字、编码、错误码、签名规则 | 什么时候发、发给谁 | 对着契约文档能逐条对上 |
| `CrabDesign` | 颜色、字号、间距、形状、按钮样式、触感、看图、通用小件；聊天的排版令牌（`CCChatType`、`CCChatLook`） | 读房间、读配置、读 LiveKit | 锁屏扩展能链 |
| `CrabVoiceCore` | 按住说话的状态机、判定、文案、手表协议 | 录音、LiveKit | 手表能链、Linux 能测 |
| `CrabGestureCore` | 头部手势从传感器样本到「点头 / 摇头」的全部计算 | 播放、按住说话、提示音播放 | Linux 能测（现在就有 884 行测试） |
| `CrabTransport` | 唯一一份房间连接：连、断、重连、探活、取票、在线状态；`CCRoomContext`（B 阶段新增，给功能用的窄接口） | 任何业务 RPC 的内容 | 换一个用 LiveKit 的产品也能用 |
| `CrabFace` | 活脸的模型、画法、提示音 | 读房间 | 锁屏扩展能链 |
| `CrabActivityShared` | 锁屏卡片的 `ActivityAttributes`、`ContentState`、快捷回复规则 | 开卡关卡的决策（那是 `CrabLiveActivity`） | App 和扩展两边都编 |
| `CrabAudio` | `AVAudioSession` 的一切、麦克风占用与让出、提示音、音量表 | 具体是哪个播放器在播（B 阶段 R3 以后改成登记） | 删掉全部播放功能它也能编 |
| `CrabChat` | 消息从服务端进来到仓库里的全过程，和界面要的派生数据 | SwiftUI | 删掉聊天界面，它还能被测试驱动 |
| `CrabPlayback` | 回复语音在本机怎么播、怎么跟服务端播放状态对齐 | 锁屏 / 手表 / 系统媒体中心的展示（R11：它们订阅） | — |
| `CrabLecture` | 讲课画板的数据契约、版式规则、高亮进度模型 | 画板界面 | — |
| `CrabRooms` | 有哪些房间、每个房间是谁（名片、图标、音色）、bot 在忙什么 | 连接本身（`CrabTransport`） | — |
| `CrabVoiceInput` | 所有「开始 / 结束按住说话」的入口和录音的去向 | 音频会话类别（`CrabAudio`） | — |
| `CrabFiles` | 附件从选取、压缩、上传、缓存到查看、分享 | 聊天气泡本身 | — |
| `CrabCards` | A2UI Surface 仓库、主题、卡片里的图片 / 视频 / 录音 | 聊天行（`CCUISurfaceRow` 在 `CrabChatUI`） | — |
| `CrabChatUI` 等界面块 | 一个功能的全部界面 | 别的功能的视图（要用时由 App 壳经环境值注入，见 3.5） | 同层互不引用 |
| `CrabAppShell` | 装配：`CCRoomSlot` 持有各功能对象、`CCRooms` 管槽位、根视图、生命周期、跨功能的系统集成 | 领域逻辑 | 越薄越好 |

**为什么不拆得更细**：`CrabChat` 31 个文件，84% 是纯逻辑，互相依赖多，再分只会多一层目录。`CrabChatUI` 1.1 万行是最大的一块，
但它是一个界面，拆成子模块的收益要等第 6 批把大文件拆完再评估。

### 3.3 模块内部

```
Modules/CrabPlayback/
├── README.md        放什么、不放什么、入口类型、对应契约章节、测试怎么跑（建目录那一批一起写，十几行就够）
├── Rules/           只 import Foundation。XxxRules、纯模型、纯状态机。Linux 上 docker 编得过
├── Live/            有副作用的：LiveKit、AVFoundation、系统服务、@Observable 控制器
└── Views/           SwiftUI / UIKit / AppKit。整文件只属于一个平台的放 Views/iOS/、Views/macOS/
```

`docs/architecture-moves.tsv` 的 `new_path` 已经按 import 自动分好了子目录（有界面框架 → `Views/`，只有 Foundation 一类 → `Rules/`，其余 → `Live/`），
执行时看一眼，明显放错的改掉。

### 3.4 命名约定

- **模块**：`Crab` ＋ 名词（`CrabPlayback`）。不用 `CC` 前缀：`CCDiagnostics`、`CCLiveActivity`、`CCWatchLink` 都是现成的类型名，模块同名会让 `模块.类型` 解析出歧义。
- **类型**：保留 `CC` 前缀，**搬家和拆文件批次一律不改类型名**（改名另起一批，且只改名不副实的）。
- **文件**：一个文件一个主类型，文件名 ＝ 类型名；同一个类型拆开用 `类型+方面.swift`（`CCAudioSessionPolicy+Recovery.swift`）。
  纯规则继续叫 `XxxRules.swift`，跟「动手那一层」`Xxx.swift` 成对。
- **不改的字符串**：UserDefaults / Keychain 键名、诊断日志的标签、accessibility identifier（`UITests/` 按它找控件）、跨端名字。搬家不动这些。
- **生成的文件**：`CCEmojiData.swift`、`CCWittyTips.swift` 由 `tools/generate-*.py` 生成，搬了要同时改脚本里的输出路径。

### 3.5 依赖规则怎么守住

1. **下层要上层的东西，用注入，不用单例。** 三种现成写法，按优先级：
   - 环境值闭包：`ccOpenAttachment`、`ccOpenLocalPage` 已经这么做（聊天页要打开附件，右侧栏 / App 壳提供实现）。**钩子定义在使用方所在的模块，实现由 App 壳注入。**
   - 登记：下层暴露 `register(_:)`，上层启动时把自己登记进去（R3 的播放器登记、R11 的播放状态订阅）。
   - 窄接口：功能对象拿 `CCRoomContext`（房间名、连接、发 RPC），不拿整个 `CCRoomSlot`（R1）。
2. **`.shared` 只允许在本模块内部和 App 壳里用。** 跨模块要用，先问能不能改成注入。
3. **`Rules/` 只 import Foundation。** 确需系统库的登记例外（现在有 `CCDeviceAuthRules`、`CCFileShareRules` 用 CryptoKit，`CCMotionCaptureRules` 用 zlib）。
4. **跨端名字只写在 `CrabContract`。** 第 13 批以后，`"cc.` 字面量出现在别的模块里算违规（界面测试的 accessibility id 和本地键除外，改成别的前缀或登记）。

---

## 四、逐文件搬迁对照表

### 4.1 表

机器可读版是 [`architecture-moves.tsv`](architecture-moves.tsv)：236 行，列为 旧路径 / 目标模块 / 层 / 第一阶段新路径 / 动作 / 行数 / 备注。
动作分五种：`move` 整文件搬 174 个；`split` 拆 22 个（备注写去向）；`invert` 要做依赖倒置 4 个；`keep` 只搬不拆或原地不动 29 个；`delete?` 待定删除 7 个。

按模块汇总（「有测试」是有同名离线测试的文件行数占比，「纯」是只 import Foundation 的行数占比）：

| 层 | 模块 | 文件 | 行数 | 有测试 | 纯 | `#if os` |
|---|---|---|---|---|---|---|
| 0 | `CrabFoundation` | 6 | 1,433 | 25% | 40% | 3 |
| 1 | `CrabContract` | 4 | 585 | 76% | 59% | 0 |
| 1 | `CrabDesign` | 22 | 2,645 | 17% | 17% | 27 |
| 1 | `CrabGestureCore` | 1 | 2,895 | 100% | 0%（拆完约 2,050 行纯） | 1 |
| 1 | `CrabVoiceCore` | 5 | 1,212 | 56% | 100% | 0 |
| 2 | `CrabFace` | 6 | 1,763 | 71% | 76% | 4 |
| 2 | `CrabTransport` | 4 | 697 | 34% | 34% | 1 |
| 3 | `CrabActivityShared` | 3 | 477 | 24% | 66% | 1 |
| 3 | `CrabAudio` | 9 | 4,805 | 28% | 31% | 36 |
| 4 | `CrabChat` | 31 | 7,527 | 77% | 84% | 4 |
| 4 | `CrabPlayback` | 14 | 4,739 | 33% | 33% | 14 |
| 5 | `CrabFiles` | 11 | 5,813 | 20% | 45% | 46 |
| 5 | `CrabLecture` | 2 | 1,245 | 56% | 56% | 1 |
| 5 | `CrabLiveActivity` | 2 | 1,042 | 37% | 37% | 1 |
| 5 | `CrabLocation` | 2 | 963 | 63% | 36% | 6 |
| 5 | `CrabRooms` | 8 | 2,946 | 20% | 20% | 21 |
| 5 | `CrabVoiceInput` | 8 | 2,213 | 25% | 25% | 27 |
| 5 | `CrabWatchLink` | 1 | 525 | 0% | 0% | 1 |
| 6 | `CrabCards` | 5 | 1,364 | 0% | 5% | 11 |
| 7 | `CrabChatUI` | 21 | 11,440 | 4% | 0% | 108 |
| 8 | `CrabDiagnostics` | 9 | 3,308 | 39% | 15% | 29 |
| 8 | `CrabLectureUI` | 4 | 1,662 | 0% | 0% | 23 |
| 8 | `CrabRoomList` | 4 | 1,929 | 0% | 0% | 28 |
| 8 | `CrabSettings` | 5 | 1,879 | 0% | 0% | 36 |
| 8 | `CrabSidebar` | 4 | 2,832 | 24% | 24% | 33 |
| 9 | `CrabAppShell` | 27 | 7,008 | 7% | 8% | 96 |
| 10 | 主 App 入口 / 手表 / 表盘 / 锁屏扩展 / 屏幕共享 / DevOnly | 18 | 4,958 | — | — | 28 |

（`CrabChat` 里有 22 个既是纯 Foundation、又有同名离线测试的文件，搬完全在 `Rules/` 下，是 Linux 上最容易保持全绿的一块。）

### 4.2 拆文件的通用规则

1. **只按现有类型 / `extension` / `MARK` 边界切，不改函数体。** 要改的只有：`private` 改 `fileprivate` 或去掉（同一类型拆到多个文件时，原来的 `private` 成员跨文件就看不见了）；
   嵌套在别的类型里的小类型提成顶层时补上原来的外层名作前缀或 `typealias`。
2. **一个 commit 只做一件事**：先 `git mv`（纯改名），再拆（纯移动代码），最后改引用。`git log --follow` 能接上，review 也好看。
3. **拆文件不加 `public`。** A 阶段还在一个模块里，`internal` 就够了。
4. **`#if os(...)` 整段跟着走。** 一个类型的 iOS 实现和 Mac 实现拆成 `Views/iOS/Xxx.swift`、`Views/macOS/Xxx.swift`，文件内保留 `#if`，
   这样「这一改只动了一端」在目录上就看得见。
5. **测试不改断言**，只改测试头的依赖列表（第 0 批以后按文件名找，搬家不用改）。

### 4.3 大文件拆分方案

行号以 `7481712` 为准，执行时以类型名为准。

#### 4.3.1 `CCRooms.swift`（1,625 行）→ 三份（第 7 批）

| 新文件 | 内容 | 模块 |
|---|---|---|
| `CCRoomConnection.swift` | `CCRoomSlot` 里跟连接有关的部分：`session`、`localMedia`、在线点与连接质量、探活（`CCProbeGate`）、断线与卡住回调、派生镜像 | `CrabTransport/Live` |
| `Session+CloseCrab.swift` | `extension Session`：`ccBotParticipants`、`ccBotAudioTracks`、`ccIsSpeaking` | `CrabTransport/Live` |
| `CCRoomSlot.swift` | 装配：持有 `botStatus`、`playback`、`voiceNote`、`chatSync`、`attach`、`feed`、`uiStore` 等，引用 / 草稿状态，扬声器压低与静音的组合 | `CrabAppShell/Live` |
| `CCRooms.swift` | 槽位增删、连接、断线重连、网络切换、探活调度、切换房间、麦克风总闸 | `CrabAppShell/Live` |

第 7 批只做机械拆分（`CCRoomSlot` 暂时仍持有 `connection`，对外属性用转发保持原名，调用方一行不改）。R1 在第 11 批做。

#### 4.3.2 `ChatView.swift`（2,051 行）

| 新文件 | 内容 | 模块 |
|---|---|---|
| `ChatView.swift` | 旧聊天列表（第 4–787 行），只在 `cc.chatPipelineOff` 打开时用 | 先 `CrabChatUI/Views/Legacy/`；拍板后删 |
| `CCChatRowView.swift` | 新聊天页的行（第 1360–1876 行） | `CrabChatUI/Views/Rows/` |
| `CCVoiceBubbles.swift` | `CCRemoteVoiceBubble`、`CCVoiceBubbleBody`、`CCVoiceResendClock` | `CrabChatUI/Views/Rows/` |
| `CCReplyControls.swift` | 回复下面那排播放控制、`CCHoverReader` | `CrabChatUI/Views/Rows/` |
| `CCRowBadges.swift` | `CCReactionPills`、`CCEmojiGlyph`、`CCQueuedBadge`、`CCLocalDeleteLink`、`CCCancelledLine`、`CCCachedFrame`、`CCMaxWidth` | `CrabChatUI/Views/Rows/` |
| `CCChatLook.swift` | `CCChatLook`、`Color` 扩展、`CCBubbleTail` | `CrabDesign/Views/Chat/`（R7：卡片、附件、按住说话条、时移条、位置都在用） |

`CCSpikeMarker`（原型探针）的引用随第 1 批包进 `#if DEBUG`。

#### 4.3.3 `CCRootView.swift`（1,372 行）

`CCShell` 一个 struct 约 1,200 行，按布局函数拆成 `CCShell` 的 extension：`CCShell+Wide.swift`（`wideLayout`，约 270 行）、`CCShell+Touch.swift`（`touchLayout`，约 180 行）、
`CCShell+Tiles.swift`（`tileLayout`、`pager`、`pages`）、`CCShell+Chrome.swift`（菜单按钮、底栏、错误与重连提示）；
`CCAudioRecoveryBanner`、`CCMicOnlyNoticeBanner` 单独成文件。全部在 `CrabAppShell/Views/Root/`。

#### 4.3.4 `HeadGestureDetector.swift`（2,895 行）

第 1–2054 行全是 `nonisolated` 纯类型，按职责拆进 `CrabGestureCore/Rules/`：
`HeadGestureConfig.swift`（配置）、`HeadGestureFilters.swift`（重力投影、One-Euro 滤波、样本）、`HeadGestureGait.swift`（走路状态、步态缓冲）、
`HeadGestureClassifier.swift`（画圈跟踪、分类器、事件 / 拒绝 / 输出）、`HeadGestureAnswer.swift`（答题臂、房间状态、开关、模式）、
`HeadGestureTelemetry.swift`（速率审计、遥测窗口、调试行、提示音规则）。
第 2055 行起的 `HeadGestureEarcon` 和 `HeadGestureDetector` 运行时（约 840 行）搬到 `CrabAppShell/Live/HeadGesture/` —— 它同时驱动回放、按住说话、闲置休眠，本来就是跨功能的集成（R4）。
`Tests/HeadGestureDetectorTests.swift` 只测纯逻辑部分，拆完依赖列表换成 6 个新文件。

#### 4.3.5 `CCAudioSessionPolicy.swift`（2,179 行，语音热路径）

一个类，按 `MARK` 拆成 extension 文件：主体（类别、激活、开关状态，第 78–733 行）/ `+PushToTalk`（第 734–1266 行）/ `+Recovery`（第 1267–1459 行）/
`+Yield`（第 1460–1899 行，「已让出」不抢焦点）/ `+Observer`（第 1900 行起，引擎观察者）。文件头那段 SDK 源码分析（第 11–77 行）原样留在主体文件。
第 7 批只拆文件；对播放器和外设的点名在第 10 批（R3）改成登记。

#### 4.3.6 其他

| 文件 | 拆法 | 批 |
|---|---|---|
| `CCStepsView.swift` 1,398 | `CCStepsPage` / `CCStepsTerminal` ＋ `CCTermLook` / `CCStepsPhonePage` / `CCStepsEntry` ＋ 徽章 / 小件（`CCStepsLook`、`CCStepsDot`、`CCTurnHeading`…） | 6 |
| `CCBubbleText.swift` 1,271 | 样式与测量（`CCBubbleTextStyle`、`CCTextMeasurer`、选择）/ `Views/iOS/CCBubbleTextCore` / `Views/macOS/CCBubbleTextCore` ＋ `CCBubbleNSTextView` / `CCMarkdownTableView` ＋ `CCTableGridLayout` / `CCCodeBlockView`；`CCWindowMenu` → `CrabDesign` | 6 |
| `CCSettingsPages.swift` 1,186 | 一节一个文件；`CCVoiceModeControl`、`CCVoiceModePalette` → `CrabAudio/Views`（会话列表菜单也用） | 5（挪控件）、6 |
| `CCMacChatLayout.swift` 1,143 | `CCMacRail`、`CCMacChatList`、`CCMacChatRow` → `CrabRoomList/Views/macOS`；`CCMacChatHeader`、`CCMacComposer`、`CCComposingTextView`、`CCMacTextView` → `CrabChatUI/Views/macOS`；`CCMacLook`、`CCWindowDragArea` → `CrabDesign` | 5 |
| `CCChatList.swift` 1,105 | `CCChatLayout` / `CCChatListController`（约 920 行，内部先不拆）/ `CCChatTimelineView` ＋ 注册表 | 6 |
| `CCFaceMotion.swift` 1,065 | 不拆：移植代码 ＋ 纯逻辑，锁屏扩展也编，有测试 | — |
| `CCHighlightJS.swift` 1,488 | 不拆：第三方 JS 原样内嵌。可选：改成 `.js` 资源（要确认资源进了正确的 target） | — |
| 小拆分（R6、R7、R9） | `CCPowerCount`、`CCChatLook`、`CCBotName` ＋ `CCMyAvatar`、`CCWindowID`、`CCPTTSound`、`CCQuickLookView`、`CCTokenError`、`deceptiveLink` ＋ `warnURL`、`CCFileImageCache`、`CCStageCompactShowRow` ＋ `CCTrimmedStageButton`、`ccDone` ＋ `ccSubpage`、`CCMacSurface` ＋ `ccFlatBar`、`CCIconPickerSheet`；去向见 tsv 备注 | 5 |

---

## 五、反向依赖清单

按搬迁表预演（`python3 tools/arch-deps.py modules`），只搬不拆时还有 74 对模块违规、170 对文件（初稿写成 173，第 0 批用 `check` 复核为 170）。按根因分：

| # | 依赖 | 文件对 | 根因 | 处理 | 批 |
|---|---|---|---|---|---|
| R1 | 功能 → `CCRoomSlot` / `CCRooms` | 50 | 槽位既是装配中枢又被当成万能上下文；功能还 `extension CCRoomSlot`（附件、名片、引用、表情） | `CrabTransport` 加 `CCRoomContext`（房间名、连接、bot 身份、能力位、发 RPC）；功能对象构造时拿 context；`extension CCRoomSlot` 挪到 `CrabAppShell`；需要「当前房间」的地方注入查询闭包。**逐功能一个 commit** | 7（拆文件）、11 |
| R2 | `CCStore` / `CloseCrabConfig` → 功能类型 | 14 | 配置层集中定义了所有功能的键和枚举 | `CCStore` 只留通用读写（`bool/string/raw<T: RawRepresentable>` ＋ Keychain）；每个功能在自己模块里 `extension CCStore { var voiceMode … }`；`CloseCrabConfig` 同样按模块拆；改设置的副作用改成订阅。**键名逐字不变**，加一个 Linux 测试比对全部键名快照 | 8 |
| R3 | `CCAudioSessionPolicy`、`CCPTTPause` → 各播放器和外设 | 15 ＋ 播放器互相 6 | 音频会话要知道「现在有没有人在播 / 在录」，于是逐个去问 | `CrabAudio` 定义「播放 / 录音活动」登记表和暂停协议；播放器、卡片录音、外接麦、耳机手势启动时登记；`CCPTTPause` 遍历登记表暂停 / 恢复 | 10 |
| R4 | `HeadGestureDetector` 运行时 → 音频、回放、按住说话、闲置、运动采集、聊天开关 | 10 | 纯逻辑和运行时写在一个文件 | 拆文件（4.3.4），运行时进 App 壳，就不再是违规；再把它找单例的地方收成构造参数 | 6、12 |
| R5 | 功能 → `CCIdleSleep` / `CCAttention` | 9 | 「用户动了一下」这个信号由各功能直接通知闲置休眠 | `CrabFoundation` 加一个用户动作信号（发布 / 订阅），闲置休眠和注意力在 App 壳里订阅 | 9 |
| R6 | 聊天 / 播放 / 房间 → `CCPowerMeter` 的 `CCPowerCount` | 8 | 计数器放在诊断文件里 | `CCPowerCount` 下沉到 `CrabFoundation` | 5 |
| R7 | 各处 → 界面文件里的样式令牌和常量（`CCChatLook`、`CCBotName`、`CCMyAvatar`、`CCMacSurface`、`ccFlatBar`、`CCWindowID`、`CCMacColumns`、`ccDone`） | 19 | 共用的令牌写在了第一个用它的界面文件里 | 拆出来下沉到 `CrabDesign`（名片相关的到 `CrabRooms`） | 5 |
| R8 | 聊天行 / 卡片 / 附件 → 讲课界面（投屏、旋转看图、讲课小件） | 6 ＋ 讲课模型 → 回放 4 | 讲课功能的入口散在各处 | 聊天行里的讲课小件挪到 `CrabChatUI`；打开投屏改成环境值 `ccOpenProjector`；讲课模型放第 5 层（在回放之上） | 5、12 |
| R9 | 同层功能互借视图（会话列表 → 设置页的语音模式控件和音色试听；附件 → 位置分享、引用、右侧栏的 Quick Look；Mac 聊天布局 → 会话列表行、侧栏按钮） | 约 20 | 没有「谁提供视图」的约定 | 通用的下沉（Quick Look → `CrabFiles`，语音模式控件 → `CrabAudio`）；其余环境值注入（3.5 第 1 条） | 5、12 |
| R10 | 开发期代码挂在正式代码里（`ChatView` → `CCSpikeMarker`、App 入口 → `CCLaunchRoot`） | 2 | 原型期的探针没收 | 包进 `#if DEBUG`；原型拍板后删 | 1 |
| R11 | 播放 → 系统媒体中心、房间图标 ⇄ 手表、音量柱 → 回放 | 约 8 | 播放状态由播放器「推」给展示方 | 播放器发布状态，`CCNowPlaying`、锁屏卡片、手表、音量柱订阅 | 9 |

另有几对是搬迁表本身的取舍，拆文件时顺手消掉：`CCEndpoint` → `CCTokenError`（错误码挪进契约）、`CCChatType` → `deceptiveLink`（挪进 Foundation）、
`CCZoomImage` → `CCFileImageCache`、`CloseCrabTokenSource` → `CCLocalStack`（本机版的密钥改由房间层注入给取票）。

**每批做完跑一次 `python3 tools/arch-deps.py check`，违规只许降不许升。** 基线第 0 批已经生成（`docs/architecture-baseline.tsv`，第八节），新增的反向依赖直接报出来。

---

## 六、分批计划

### 6.1 每批都一样的流程

1. 从最新 `main` 切分支，**一批一天内合回**，避开有并行功能分支的时候（搬家和功能改动同时进行必然冲突）。
2. 先 `git mv`，再拆，再改引用，分开 commit。commit message 写清是哪一批、哪条 R。
3. Linux 上跑三道关卡（第七节）：`python3 tools/run-offline-tests.py`（和 `docs/test-baseline.md` 比，通过数不少）、`tools/typecheck-rules.sh`（0 错误）、`python3 tools/arch-deps.py check`（违规不比基线多）。
4. Mac 上：编四个 target（主 App 的 iOS 和 macOS、手表、锁屏扩展），两端装机（**只覆盖安装，绝不卸载**，卸载会清掉设置和本地数据），跑本批的回归。
5. 改文档：本文件第十节打勾；README 和 `docs/*.md`、`Tests/README.md` 里的旧路径当批改掉（`grep -rn "VoiceAgent/CloseCrab/<文件名>" README.md docs Tests tools`）。
6. 一批单独可回滚：回滚就是 `git revert` 这一批的 commit。

### 6.2 批次

「热路径」指录音、出声、播放控制、音频会话、连接。碰到的批次要跑 6.3 的完整实机回归。

| 批 | 内容 | 怎么验证 | 风险 |
|---|---|---|---|
| **0** | 准备，不碰 App 代码：本分支的 `tools/arch-deps.py` 和两份文档；加 `tools/run-offline-tests.py`（解析每个测试头的依赖，**按文件名而不是路径**在仓库里找源文件，docker 里逐个编、逐个跑，汇总）；74 个测试头统一成这种写法，补齐 12 个没写跑法的；跑一遍记基线；把「纯 Foundation 文件整体类型检查」加进脚本。可选：CI 换一个 runner 规格再试一次编译（能排上就多了一道不依赖那台 Mac 的编译关） | Linux：全部离线测试 ＋ 整体类型检查 | 低 |
| **1** | 开发期代码归位：`Chat/Spike/`、`Chat/UITest/` → `VoiceAgent/DevOnly/`；`ChatView`、App 入口里对它们的引用包进 `#if DEBUG`（R10） | Mac 编译；iPhone 上带 `-ccUITest YES` 跑一遍界面回归，确认测试入口还在 | 低 |
| **2** | 底层整文件搬：`CrabFoundation`、`CrabContract`、`CrabDesign`、`CrabVoiceCore`、`CrabFace`、`CrabActivityShared` 到 `VoiceAgent/Modules/`；改工程文件里手表和锁屏扩展的 12 条成员例外路径（一行一条，改完在 Xcode 里打开确认）；生成脚本改输出路径 | 四个 target 编译；两端装机冒烟：手表按住说话、锁屏卡片和灵动岛出现、活脸在动 | 低（路径错了编译期就报） |
| **3** | 领域层整文件搬：`CrabTransport` 到 `CrabCards` 共 12 个模块，纯 `git mv` | 编译 ＋ 两端冒烟 ＋ 6.3 的短版（发一句语音、听到回复、暂停继续） | 低：一个模块里搬文件不改语义 |
| **4** | 界面层和壳整文件搬：`CrabChatUI` 到 `CrabAppShell`、`DevOnly`；写各模块 `README.md` | 编译 ＋ 两端冒烟 ＋ 界面回归 | 低 |
| **5** | 小拆分（4.3.6 最后一行、`CCMacChatLayout`、`CCSettingsPages` 挪控件），消 R6、R7、R9 的机械部分 | 编译 ＋ 预演违规下降 ＋ 两端把改到的界面各点一遍（设置页、会话列表、Mac 聊天头和输入框） | 低 |
| **6** | 非热路径大文件拆分：`ChatView`、`CCRootView`、`CCStepsView`、`CCBubbleText`、`CCSettingsPages`、`CCChatList`、`HeadGestureDetector` 纯逻辑部分；拆完生成分层基线 | 编译 ＋ 界面回归（聊天页滚动、长按菜单、步骤页、三种布局）＋ 头部手势离线测试全跑 | 中：这几个文件改得最勤，合并冲突是主要风险 |
| **7** | 热路径机械拆分：`CCAudioSessionPolicy` 按 extension 拆；`CCRooms` 拆成连接 / 槽位 / 槽位管理；`HeadGestureDetector` 运行时进 App 壳 | **6.3 完整实机回归** | 中高 |
| **8** | R2 配置按模块拆（键名快照测试先行） | Linux：键名快照；Mac：覆盖安装后设置一项不丢（语音模式、讲课布局、背景、闲置档、服务器地址、密钥） | 中：错了会丢设置 |
| **9** | R5 用户动作信号；R11 播放状态改成订阅 | **实机**：锁屏卡片进度、耳机按键、手表遥控、后台闲置休眠到点 | 中高 |
| **10** | R3 播放 / 录音活动登记，音频会话不再点名播放器 | **6.3 完整实机回归** ＋ 让麦（开着 App 切到别的输入法语音）＋ 来电打断恢复 | 高 |
| **11** | R1 `CCRoomContext`，逐功能迁（附件、引用、表情、名片、历史音频、回放、讲课、诊断……一功能一 commit） | 每个功能各自的实机回归；多房间切换 | 中 |
| **12** | R4 收尾、R8 / R9 的环境值注入 | 编译 ＋ 界面回归 ＋ 头部手势实机（点头摇头答题） | 中 |
| **13** | 跨端名字集中到 `CrabContract` 的 `CCWire`；补一个脚本把契约文档里的名字表和 `CCWire` 对一遍（现在就会报出 `cc.ping`、`cc.label` 两个契约里没有的）；契约文档那边同步补上 | Linux：名字对照脚本 ＋ 离线测试；Mac：冒烟 | 低 |
| **14 起** | 切 target，自下而上，一批一个或几个模块：`CrabFoundation` → `CrabContract` → `CrabVoiceCore`（删掉手表的成员例外）→ `CrabDesign` ＋ `CrabFace` ＋ `CrabActivityShared`（删掉锁屏扩展的成员例外）→ 领域层 → 界面层。**前提：该模块在预演里向上的违规为 0。** 在 Xcode 里新建静态库 target、设 `MainActor` 默认隔离和 Swift 6、把目录挪到仓库根 `Modules/`；被别的模块用到的声明加 `public`（预演显示全部模块合计约 340 个顶层名字，外加它们被用到的成员） | 四个 target 编译；两端装机；**第一次切出静态库那批在 Mac 上确认 App 能启动**（静态库进 debug dylib，不应新增要批的可执行文件，但要亲眼看一次） | 中：`public` 改动量大；Santa 要确认一次 |
| 收尾 | 删 `BroadcastExtension` target（在 Xcode 里删）；删 visionOS（若拍板）；删旧聊天页和原型（若拍板）；删本文件的搬迁表和 `--planned` 说明 | 编译 ＋ 两端装机 | 低 |

**节奏建议**：第 0 批随时可做；第 1～5 批每批一天；第 6、7 批各占一个整天、白天做、当天回归；B 阶段一条 R 一批，热路径的挑能完整回归的日子；C 阶段等 B 阶段做完再开始。

### 6.3 实机回归清单（热路径批次必跑，iPhone 和 Mac 各一遍）

- 连上房间，按住说话发一段，bot 回复有声音；松手发送的提示音、发送成功的震动 / 「咻」；
- 播放中：暂停 / 继续 / 重播 / 前进后退 10 秒；播放条和气泡上的控制一致；
- 两台设备同时在房间里：一边暂停另一边跟着停（服务端播放状态同步）；
- 本地回放（气泡上点播放）期间 bot 又说新话：时移缓冲生效、不串音；
- 历史记录补拉，旧的语音行能播；卡片里的讲解录音能播；
- iPhone：锁屏卡片和灵动岛的进度、快捷回复；AirPods 双击 / 捏一下；外接麦静音键按住说话；手表按住说话和四角遥控；
- 让麦：不说话时切到别的 App 用语音输入，麦能立刻拿到；来电打断后自己恢复；
- 切房间、断网再连（Wi-Fi ↔ 蜂窝），连着但不通时的强制重连；
- 三档语音模式各切一次；头部控制档下点头 / 摇头答题。

---

## 七、验证：受限环境下每批怎么验

| 在哪 | 能验什么 | 怎么做 |
|---|---|---|
| Linux（docker `swift:6.2-noble`） | 纯逻辑正确性；纯逻辑层有没有被界面 / LiveKit 污染 | ① 离线测试：`python3 tools/run-offline-tests.py`（第 0 批加的，基线见 `docs/test-baseline.md`）。② **纯 Foundation 文件整体类型检查**（本次实测可行，见下）。③ `tools/arch-deps.py modules` 看违规数 |
| Linux | 工程文件改得对不对 | 只能做文本检查：成员例外里的每条路径都指向存在的文件（`grep` 出路径逐个 `test -f`）。打不打得开只有 Xcode 说了算 |
| 装机的 Mac | 编译、链接、签名、Santa、真机行为 | 四个 target 编译；两端覆盖安装；iPhone 上 XCUITest 界面回归；热路径批次跑 6.3 |
| GitHub 托管 macOS | 编译 | 目前 runner 排不上（1.2）。第 0 批可选再试一次；能用的话每批 push 就能先知道编不编得过，不用等那台 Mac |

**整体类型检查的实测**（2027-01-02；第 0 批已做成 `tools/typecheck-rules.sh`，清单和排除原因写在脚本里）：把 76 个只 import Foundation 的文件放进一个目录，

```bash
docker run --rm -v "$PWD":/w -w /w swift:6.2-noble \
  swiftc -typecheck -swift-version 6 -default-isolation MainActor *.swift
```

只有两个文件报错：`CCEndpoint.swift`（用 `URLSession`，Linux 上在 `FoundationNetworking` 里；还引用了 `CCStore`、`CCTokenError`）和 `CCPTTPause.swift`（直接点名各个播放器和 `CCRoomSlot`，就是 R3）。
**去掉这两个，其余 74 个文件约 2 万行一起通过，0 个错误。** 这说明纯逻辑层今天就基本是干净的，可以直接作为一道关卡：以后每批都跑，新冒出来的错误就是有人让纯逻辑文件依赖了非纯的东西。
搬家以后改成按模块跑：`Modules/<模块>/Rules/*.swift` ＋ 下层模块的 `Rules/`。

---

## 八、分层检查

```bash
python3 tools/arch-deps.py modules                                   # 按 docs/architecture-moves.tsv 预演，列模块依赖、环、违规
python3 tools/arch-deps.py modules --edges 5                          # 每条违规列前 5 对文件和用到的名字
python3 tools/arch-deps.py cycles                                     # 文件级环（搬家不改变它，R1～R5 做完才会变小）
python3 tools/arch-deps.py check                                      # 和 docs/architecture-baseline.tsv 比，变多就退出 1（每批的关卡）
```

- 分层规则在脚本顶部的 `LAYERS`、`SAME_LAYER_OK`。
- A 阶段目录就是模块，预演和搬完以后的实际结果应该一致；搬完以后可以把脚本改成直接按 `Modules/<模块>/` 目录判定模块，不再读 tsv。
- 基线文件 `docs/architecture-baseline.tsv`（第 0 批生成，74 对模块）。`python3 tools/arch-deps.py check` 出现基线以外的违规模块对、或总数变多就退出 1；B 阶段每消掉一条就跑 `check --update` 重写基线、和代码一起提交。
- 搬迁表按 `old_path`、`new_path` 或**文件名**都能对上，所以 A 阶段 `git mv` 之后不用改表；拆出来的新文件要在表里加一行，否则 `check` 报「搬迁表缺」。
- C 阶段切出来的 target 由编译器守边界，这个脚本只管还没切的部分。

---

## 九、待拍板的事

1. **旧聊天页和第 0 步原型删不删。** 新聊天页默认开，旧页只靠 UserDefaults 开关 `cc.chatPipelineOff` 留着做后备；原型只在 `-ccSpike` 下出现。
   删掉约 2,800 行（旧 `ChatView` 列表约 790 ＋ `Spike/` 1,979 ＋ 探针），`ChatView.swift` 里成对的重复代码随之消失。建议：新页再稳定一段时间后一起删，删之前界面回归全绿。
2. **visionOS 还要不要。** 主 App 和屏幕共享扩展都声明支持，CI 也配了 visionOS 编译，但没有人装。删掉能去掉 45 处 `#if`（`os(visionOS)` 10 ＋ `os(iOS) || os(visionOS)` 35）。
3. **屏幕共享扩展 `BroadcastExtension` 删不删。** 9 行，没用到，README 记着是怕命令行改坏工程才留的。C 阶段在 Xcode 里删最稳。
4. **CI 要不要再救一次。** 托管 macOS 一直排不上；能救活的话，它是唯一不依赖那台 Mac 的编译验证。
5. **C 阶段的 `public` 成本。** 预演显示约 340 个顶层名字被跨模块使用，再加它们的成员，改动以千行计。
   如果到时候觉得不值，A、B 两个阶段本身已经拿到了大部分收益（目录清楚、依赖单向、纯逻辑可测），C 阶段可以只切最底下几层（`CrabFoundation`、`CrabContract`、`CrabVoiceCore`、`CrabDesign`、`CrabFace`、`CrabActivityShared`）——
   这几层正好能把手表和锁屏扩展的 12 条成员例外换掉。

---

## 十、执行记录

| 批 | 状态 | 分支 / commit | 实际情况 |
|---|---|---|---|
| 0 | 完成（已合入 `main`） | `refactor/batch0-20270102`（随 `aee0d1c` 合入） | 见下方「第 0 批」；2 个 `needs-mac` 于第 1 批在 Mac 补齐 |
| 1 | 完成（已合入 `main`，待实机交互冒烟） | `refactor/batch1-20270102`（ff `7481712..aee0d1c`） | 删旧聊天页与第 0 步原型、去 visionOS、删 `BroadcastExtension`、CI 换 `xcode-27` 试跑（含 A2UI 外链图放大 `aee0d1c`）；见下方「第 1 批」 |
| 2 | 完成（已合入 `main`，待实机交互冒烟） | `refactor/batch2-20270102`（ff `aee0d1c..35548ba`） | 底层 6 个模块共 46 个文件 `git mv` 至 `VoiceAgent/Modules/`，更新工程 12 条成员例外与旧路径文档；见下方「第 2 批」 |
| 3 | 完成（已合入 `main`，待实机短版音频冒烟） | `refactor/batch3-20270102`（ff `35548ba..16ef0eb`） | 领域层 12 个模块（`CrabTransport`～`CrabCards`）共 98 个文件 `git mv` 至 `VoiceAgent/Modules/`，更新生成脚本输出路径与旧路径文档；见下方「第 3 批」 |
| 4 | 完成（已合入 `main`，待实机短版音频冒烟与 XCUITest） | `refactor/batch4-20270102`（ff `16ef0eb..1c7e885`） | 界面层、壳、`DevOnly` 与 `CrabGestureCore` 共 77 个文件 `git mv`；补齐 27 份模块 `README.md` 与工程排除；重写根目录 `README.md`；见下方「第 4 批」 |
| 5 | 完成（已合入 `main`，待双端解锁人工点验） | `refactor/batch5-20270102`（ff `a9ad001..8726001`） | 小拆分（R6/R7/R8/R9）、`CCMacChatLayout` 拆 5 文件、`CCVoiceModeControl` 下沉 `CrabAudio`；违规 **72 → 57**（168 → 143 对文件）；见下方「第 5 批」 |
| 6 | 完成（已合入 `main`，待人工点验长按/步骤/布局与 Mac 解锁交互） | `refactor/batch6-20270102`（ff `8726001..16acc33`） | 7 个非热路径大文件拆分（含 `HeadGestureDetector` 纯逻辑 6 文件，运行时留待第 7 批）；刷新 57 条基线（参考文件对 143 → 156）；iPhone XCUITest U5/U6 5/5 通过；见下方「第 6 批」 |
| 7 | 待 Chris 完整实机回归（**未合入 `main`**） | `refactor/batch7-20270102`（`32bd7b5`、`3397447`、`99272dd`、`83f3b1b` 等） | 热路径机械拆分：`HeadGestureDetector` 运行时进 `CrabAppShell`（R4）、`CCAudioSessionPolicy` 拆 5 文件、`CCRooms` 拆 4 文件；违规 **57 → 52**（参考文件对 156 → 169）；双端已覆盖安装；见下方「第 7 批」 |
| 8～13 | 未开始 | | |
| 14 起 | 未开始 | | |

### 第 0 批（2027-01-02）

- `tools/run-offline-tests.py`：自动发现 `Tests/*.swift`，按测试头的 `// deps:`（只写文件名）在仓库里找源文件，docker 里逐个编、逐个跑。
  74 个测试头全部统一成这种写法，写死 `VoiceAgent/CloseCrab/…` 的旧跑法删掉。
  **基线：72 通过（含 1 个基准程序）、0 失败、2 个需要 Mac**（`CCDeviceAuthRulesTests`、`CCFileShareRulesTests`，用 CryptoKit）。详见 `docs/test-baseline.md`。
  顺带查出 6 个测试头的依赖早已过期（`CCChatSyncRules` 后来用上了 `CCReactionRules`），照原跑法编不过；已补。
- `tools/typecheck-rules.sh`：74 个纯 Foundation 文件（20,802 行）一起 `swiftc -typecheck`，**0 错误**；排除 `CCEndpoint`、`CCPTTPause`（原因在脚本头）。
  清单按文件名找，搬目录不用改；新的纯 Foundation 文件不在清单里会提醒。
- `tools/arch-deps.py check` ＋ `docs/architecture-baseline.tsv`：**74 对模块违规（170 对文件）** 为基线。搬迁表改成按文件名也能对上。
- `tools/linux-shims/`：Linux 上补 `zlib`、`CoreGraphics` 两个模块，让 `CCMotionCaptureRules`、`CCPhoneTextView` 的测试能在 Linux 跑。
- 没做：CI 换 runner 重试（可选项，要在 GitHub 上操作，留给有 Mac / 仓库设置权限的人）；Mac 上跑那 2 个需要 Mac 的测试。

### 第 1 批（2027-01-02）

按 09:16 拍板先清理三块旧代码（原计划中的第 1 批 `DevOnly` 归位顺延），分支 `refactor/batch1-20270102`（基于 `refactor/batch0-20270102` `7e37e19`，不动 `main`）：

- **Mac 工具适配（`0c9f57b`）**：`tools/typecheck-rules.sh` 兼容 macOS bash 3.2（去掉 `mapfile` / `declare -A`）并允许 `CoreGraphics`；`tools/run-offline-tests.py` 在 macOS 本地先 `xcrun swiftc -typecheck` 再经 `xcrun swift -` 解释执行（避免 Santa Lockdown 拦截临时二进制）；补齐 `CCFileShareRulesTests` 缺失的 `deps`、`CCFaceMotionTests` 的 `canImport(SwiftUI)` `ccAnimation` 桩，以及 `CCMessageMenuRules` / `CCHitRulesTests` 的 `canImport(CoreGraphics)` 导入；Mac 上全跑 **74/74 通过**（含 `CCDeviceAuthRulesTests` 75 断言、`CCFileShareRulesTests` 23 断言），已补进 `docs/test-baseline.md`。
- **删旧聊天页与第 0 步原型（`c146f38`）**：删 `VoiceAgent/Chat/Spike/`（6 文件 1,979 行）、`TextInteractionView.swift`、`UITests/CCChatUITests/CCSpikeUITests.swift`（共 8 文件），删 `ChatView.swift` 中的旧 `struct ChatView`（781 行，保留 `CCChatRowView` 与 `CCSpikeMarker` 供 `CCUITestScreen` 使用），移除 `CCChatPipeline` / `cc.chatPipelineOff` 开关及所有旧分支（`+113 / -3,163`）。`arch-deps.py check` 违规从 **74** 降至 **72**（168 对文件；消掉 `CrabChatUI → DevOnly`、`CrabGestureCore → CrabChat`），已 `--update` 更新基线。
- **移除 visionOS（`13ebbed`）**：删 `VisionInteractionView.swift` 与 `AppIcon.solidimagestack`（共 8 文件），简化 13 个文件 35 处 `#if os(iOS) || os(visionOS)` 为 `#if os(iOS)`，清理独立 `visionOS` 分支与 `CCBubbleText` 的 `#else` 兜底，工程配置去掉 `xros` / `xrsimulator`、`XROS_DEPLOYMENT_TARGET` 与 `TARGETED_DEVICE_FAMILY` 中的 `7`（`+86 / -281`）。
- **删 `BroadcastExtension`（`64aa18f`）**：删 `BroadcastExtension/` 目录与 `BroadcastExtension.xcscheme`（共 4 文件），从 `project.pbxproj` 移除对应 target / `ReplayKit.framework` / 依赖与配置（保留共享的 `Embed Foundation Extensions` 与 `Frameworks` 组），`CCRooms.swift` 移除硬编码 `useBroadcastExtension: true`，同步更新 `tools/arch-deps.py`、`docs/architecture-moves.tsv` 与 `README.md`（`+3 / -323`）。三块合计删 20 个文件（Swift 源文件 236 → 227），`+197 / -3,762`（净 `-3,565` 行）。
- **验证与安装**：每删一块均在 Mac 上通过 iOS（含 `CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`）与 macOS 构建、74/74 离线测试、`typecheck-rules.sh`（74 文件 20,805 行，0 错误）、`arch-deps.py check`（72 条，0 新增）。已覆盖安装（未卸载）Mac（`/Applications/CloseCrab.app`，ad-hoc 启动壳哈希未变）与 iPhone 17 Pro Max（14 个 Mach-O + 4 个 bundle 验签通过，`PlugIns/` 仅剩 `CloseCrabActivity.appex`）。
- **CI（`1f0dd28`）**：`.github/workflows/ci.yaml` 移除 `visionOS Simulator`，改为 `platform=macOS` 与 `generic/platform=iOS`，`runs-on` 切至 `xcode-27`（去掉写死的 `xcode-version: 26.5`）。run `53230641797`（`Xcode 27.1 27A9275` / `Swift 6.4`）实测对照：
  - `Build (iOS)`（`xcode-27`）：排队 10m05s、编译 4m32s → **通过**（日志确认含 `CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`）。
  - `Build (macOS)`（`xcode-27`）：排队 10m18s、编译 4m13s → **通过**。
  - `Lint`（未改，仍 `macos-latest`）：排队 15m00s 后 `cancelled`（`The job was not acquired by Runner of type hosted even after multiple attempts`，同 2026-12-07 报错）。

### 第 2 批（2027-01-02）

先将 `refactor/batch1-20270102`（含第 0 批与已装机的 A2UI 外链图放大 `aee0d1c`）快进合入 `main`（`7481712..aee0d1c`，合前在 Mac 复跑四 target 编译与三道检查均通过），再从 `main` 切出 `refactor/batch2-20270102` 执行底层 6 个模块搬迁（不改逻辑、不改类型名）：

- **纯 `git mv`（`3d27de8`）**：按 `docs/architecture-moves.tsv` 整文件迁入 `VoiceAgent/Modules/` 共 **46 个文件**（46/46 100% 重命名，`0 insertions / 0 deletions`）：`CrabFoundation`（6）、`CrabContract`（4）、`CrabDesign`（22）、`CrabVoiceCore`（5）、`CrabFace`（6）、`CrabActivityShared`（3）。
- **工程例外与工具路径（`36e3e84`）**：更新 `VoiceAgent.xcodeproj/project.pbxproj` 中 12 条 `PBXFileSystemSynchronizedBuildFileExceptionSet` `membershipExceptions`（`CloseCrabWatch` 2 条、`CloseCrabActivity` 10 条，一行一条）；同步更新 `tools/facebench/swift/build.sh` 与 `tools/facebench/tools/port_render.py` 中的 `CCPresence` / `CCFace*` 路径。经 `plutil -lint`、`xcodebuild -list -skipPackagePluginValidation` 与四 target 编译确认工程解析正常（未弹窗打开 Xcode GUI）。`tools/generate-emoji-catalog.py`（`CCEmojiData.swift`）与 `tools/generate-witty-tips.py`（`CCWittyTips.swift`）均属 `CrabChat`（第 3 批），本批未迁、保持不变。
- **文档与注释旧路径（本提交）**：更新 `README.md`、`Tests/README.md`、`UITests/CCChatUITests/CCPowerUITests.swift`、`UITests/run-power-ab.sh`、`docs/visual-redesign-2026.md` 中的已迁文件路径，并补齐本节记录；`Tests/CCStepsTabsTests.swift:298` 为历史日志夹具字符串，保留不动。
- **验证**：
  - iOS 构建（`-scheme VoiceAgent -destination 'generic/platform=iOS'`）：通过，覆盖 `VoiceAgent`、`CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`。
  - macOS 构建（`-scheme VoiceAgent -destination 'platform=macOS'`）：通过，启动壳 `Contents/MacOS/VoiceAgent` SHA-256 保持 `6f4a7b8674baa5a77bc10e99f755071617123d059dc70a21f3341c7cdde38cc7` 不变。
  - `python3 tools/arch-deps.py check`：违规模块对 **72 条**（168 对文件；文件 228 个，搬迁表缺 0 个），新增 0、消掉 0，基线无需改动。
  - `tools/typecheck-rules.sh`：纳入 **75 个文件（20,900 行）**，排除 2 个（`CCEndpoint.swift`、`CCPTTPause.swift`），**0 错误**。
  - `python3 tools/run-offline-tests.py`：**75/75 通过**（含基准程序 1 个，失败 0、编不过 0、需要 Mac 0）。
- **安装（覆盖安装，未卸载）**：
  - iPhone 17 Pro Max：14 个 Mach-O + 4 个 bundle 验签通过（企业开发证书，`PlugIns/` 仅剩 `CloseCrabActivity.appex`，内嵌 `CloseCrabWatch.app` 与 `CloseCrabWatchWidget.appex`），启动后 `VoiceAgent`（PID `61989`）与 `CloseCrabActivity.appex`（PID `61990` / `61993`）均存活；Apple Watch Ultra 查见手表端 `1.0 (1)`。
  - Mac：`/Applications/CloseCrab.app` `rsync` 覆盖（保持 ad-hoc 未签名，启动壳 SHA-256 一致），启动后进程（PID `43882`）存活。
  - 手表按住说话、锁屏卡片 / 灵动岛视觉、活脸动画与按住说话语音回复待真机人工交互确认。

### 第 3 批（2027-01-02）

从 `main`（`35548ba`）切出 `refactor/batch3-20270102`，按第六节将领域层 12 个模块整文件迁入 `VoiceAgent/Modules/`（不改逻辑、不改类型名）：

- **纯 `git mv`（`ec2c1f7`）**：共 **98 个文件**（98/98 100% 重命名，`+0/-0`）：`CrabTransport`（4）、`CrabAudio`（9）、`CrabChat`（31）、`CrabPlayback`（14）、`CrabFiles`（11）、`CrabLecture`（2）、`CrabLiveActivity`（2）、`CrabLocation`（2）、`CrabRooms`（8）、`CrabVoiceInput`（8）、`CrabWatchLink`（1）、`CrabCards`（6）。
- **生成脚本与引用路径（`fff83d0`）**：更新 `tools/generate-emoji-catalog.py`（`CCEmojiData.swift`）与 `tools/generate-witty-tips.py`（`CCWittyTips.swift`）输出路径至 `VoiceAgent/Modules/CrabChat/Rules/`；同步 `THIRD_PARTY_LICENSES/highlight.js-BSD-3-Clause.txt`、`README.md`、`docs/sidebar-design.md`、`docs/power-background-2026-12.md`、`docs/chat-redesign-and-local-replay-2026-12.md` 及 `CCLocationRules.swift` 文档注释（`+14/-14`）。
- **验证**：
  - iOS 构建（`-scheme VoiceAgent -destination 'generic/platform=iOS'`）：通过，覆盖 `VoiceAgent`、`CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`。
  - macOS 构建（`-scheme VoiceAgent -destination 'platform=macOS'`）：通过，启动壳 `Contents/MacOS/VoiceAgent` SHA-256 保持 `6f4a7b8674baa5a77bc10e99f755071617123d059dc70a21f3341c7cdde38cc7` 不变。
  - `python3 tools/arch-deps.py check`：违规模块对 **72 条**（168 对文件；文件 228 个，搬迁表缺 0 个），新增 0、消掉 0。
  - `tools/typecheck-rules.sh`：纳入 **75 个文件（20,900 行）**，排除 2 个（`CCEndpoint.swift`、`CCPTTPause.swift`），**0 错误**。
  - `python3 tools/run-offline-tests.py`：**75/75 通过**（含基准程序 1，失败 0、编不过 0、需要 Mac 0）。
- **安装（覆盖安装，未卸载）**：
  - iPhone 17 Pro Max：14 个 Mach-O + 4 个 bundle 验签通过，`VoiceAgent`（PID `62226`）与 `CloseCrabActivity.appex`（PID `62229` / `62232`）存活；Apple Watch 同步列表本次 `devicectl` 返回空（内嵌手表与表盘扩展已随包验签）。
  - Mac：`/Applications/CloseCrab.app` `rsync` 覆盖（保持 ad-hoc 未签名，启动壳 SHA-256 一致），PID `57757` 存活。
  - `tommy` 日志确认双端于 `19:40:35` 与 `19:40:59` 重连并完成 `cc.history` 补拉，0 `ERROR` / 0 `WARNING`。
  - 6.3 短版语音交互（发一句语音、听到回复、暂停再继续）待真机人工确认。

### 第 4 批（2027-01-02）

从 `main`（`16ef0eb`）切出 `refactor/batch4-20270102`，完成界面层、装配壳、`DevOnly` 整文件搬迁，补齐全部模块 `README.md` 并重写根目录 `README.md`（不改逻辑、不改类型名）：

- **纯 `git mv`（`41103c2`）**：共 **77 个文件**（77/77 100% 重命名，`+0/-0`）：`CrabChatUI`（21）、`CrabDiagnostics`（9）、`CrabLectureUI`（4）、`CrabRoomList`（4）、`CrabSettings`（5）、`CrabSidebar`（4）、`CrabAppShell`（25）、`DevOnly`（4），并顺手迁入此前未归位的 L1 模块 `CrabGestureCore`（`HeadGestureDetector.swift`，1 个）。迁移后 `VoiceAgent/` 下除 `VoiceAgentApp.swift` 外全部业务/测试源码均在 `Modules/`（217）与 `DevOnly/`（4），并移除 7 个已空旧目录（`App`、`Chat`、`CloseCrab`、`ControlBar`、`Helpers`、`Interactions`、`Media`）。
- **模块 README 与工程排除 / 旧路径（`7842753`）**：新增 `VoiceAgent/Modules/*/README.md`（26 份）与 `VoiceAgent/DevOnly/README.md`，写明职责边界、层级、文件清单、对应契约章节与测试跑法；在 `VoiceAgent.xcodeproj/project.pbxproj` 的 `VoiceAgent` target `membershipExceptions` 中排除全部 27 份 `README.md`（防止被拷贝进 `.app` 产生同名资源冲突）；同步 `Tests/README.md`、`CCLaunchRoot.swift` / `CCActiveTurns.swift` 注释及 `docs/` 剩余设计文档的已迁路径（保留历史日志夹具 `CCStepsTabsTests.swift:298` 与已删文件引用）。
- **根目录 README 重写（`7f8c4db`）**：删除已归档的「为什么不用网页版」与过时「还差什么」条目；移除个人域名与负载均衡 / IAP / Caddy 等内部细节，改为占位地址并链接至 CloseCrab 跨端契约 1.0 文档；配对说明更新为按设备签发 `device_hmac`（iPhone App 内扫码 / Mac 手填，Keychain 不同步，旧 `shared_hmac` 标废弃且仅用于本地一键版）；相对上游改动表改为按模块概述；补齐现役功能清单与核实后的部署目标（iOS / macOS / watchOS 26.0）；保留第三方许可（含 AgentTouch PolyForm Noncommercial 1.0.0 Required Notice）。
- **验证**：
  - iOS 构建（`-scheme VoiceAgent -destination 'generic/platform=iOS'`）：通过，覆盖 `VoiceAgent`、`CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`；`.app` 内 `README.md` 数量为 **0**。
  - macOS 构建（`-scheme VoiceAgent -destination 'platform=macOS'`）：通过，启动壳 `Contents/MacOS/VoiceAgent` SHA-256 保持 `6f4a7b8674baa5a77bc10e99f755071617123d059dc70a21f3341c7cdde38cc7` 不变；`.app` 内 `README.md` 数量为 **0**。
  - `python3 tools/arch-deps.py check`：违规模块对 **72 条**（168 对文件；文件 228 个，搬迁表缺 0 个），新增 0、消掉 0。
  - `tools/typecheck-rules.sh`：纳入 **75 个文件（20,900 行）**，排除 2 个（`CCEndpoint.swift`、`CCPTTPause.swift`），**0 错误**。
  - `python3 tools/run-offline-tests.py`：**75/75 通过**（含基准程序 1，失败 0、编不过 0、需要 Mac 0）。
  - 界面回归（`CCChatUITests/testU5BlankIphone5Rounds`）：`CCChatUITests-Runner` 于 `19:46:10` 启动进入 `Running tests...`，随后于 `19:47:10` 因 `Timed out while enabling automation mode` 超时（iPhone 已自动锁屏 `passcodeRequired: true`，需人工解锁并确认自动化模式提示，未执行到用例主体）。
- **安装（覆盖安装，未卸载）**：
  - iPhone 17 Pro Max：14 个 Mach-O + 4 个 bundle 验签通过，`VoiceAgent`（PID `62272`）与 `CloseCrabActivity.appex`（PID `62273` / `62275`）存活；Apple Watch Ultra 查见手表端 `1.0 (1)`。
  - Mac：`/Applications/CloseCrab.app` `rsync` 覆盖（保持 ad-hoc 未签名，启动壳 SHA-256 一致），PID `63043` 存活。
  - `tommy` 日志确认双端于 `19:45:34` 与 `19:45:44` 重连并完成 `cc.history` 补拉，0 `ERROR` / 0 `WARNING`。
  - 6.3 短版语音交互（发一句语音、听到回复、暂停再继续）与上述 XCUITest 待真机解锁人工配合确认。

### 第 5 批（2027-01-02）

从 `main`（`a9ad001`）切出 `refactor/batch5-20270102`，执行 §4.3.6 末尾小拆分、`CCMacChatLayout` 拆分与 `CCSettingsPages` 语音模式控件下沉（仅机械搬移与必要的调用点/转发桩更新，不改业务逻辑与类型名）：

- **小拆分与 `CCMacFlat` 迁移（`bc12970`）**：
  - `CCPowerMeter` → `CrabFoundation/Rules/CCPowerCount.swift`（R6）。
  - `ChatView` → `CrabDesign/Views/Chat/CCChatLook.swift`（`CCChatLook`、`Color.ccAdaptive`、`CCBubbleTail`，R7）。
  - `CCChatListStyle` → `CrabDesign/Rules/CCChatTime.swift`（纯 Foundation）与 `CrabRooms/Views/CCBotIdentity.swift`（`CCBotName`、`CCAvatarTint`、`CCSquareAvatar`、`CCMyAvatar`，R7；注：`CCSquareAvatar` 依赖 `CCRoomIcons`、`CCAvatarTint` 依赖 `CCWatchProtocol`，放 `CrabRooms` 而非 `CrabDesign` 以免引入 `CrabDesign → CrabRooms / CrabVoiceCore` 新违规）；`CCChatListStyle.swift` 仅留 `CCMyAvatarButton` 与 `CCFeatures`。
  - `CCMacFlat.swift` 整文件 `git mv` 至 `CrabDesign/Views/macOS/CCMacFlat.swift`（100% 重命名，R7）。
  - `CCMenuBar` → `CrabDesign/Rules/CCWindowID.swift`（R9）；`Environment` → `CrabDesign/Views/CCNavigationEnv.swift`（`ccDone` / `ccSubpage`，R7）。
  - `CCVoiceNote` → `CrabAudio/Live/CCPTTSound.swift`；`CCSidebarContent` → `CrabFiles/Views/macOS/CCQuickLookView.swift`（R9）；`CloseCrabTokenSource` → `CrabContract/Rules/CCTokenError.swift`。
  - `CCSidebarRules` → `CrabFoundation/Rules/CCLinkSafetyRules.swift`（`looksLikeHost`、`deceptiveLink`、`warnScheme`、`warnURL`、`parseWarnURL`）；在 `enum CCSidebarRules` 内保留 5 条一行转发桩（不改测试断言），`CCChatType` 改为直接调用 `CCLinkSafetyRules`。
  - `CCA2UIFileMedia` → `CrabDesign/Live/CCFileImageCache.swift`（仅依赖 `Foundation` / `ImageIO`，放 `CrabDesign` 而非 `CrabFiles` 以免引入 `CrabDesign → CrabFiles` 新违规，同时消掉 `CrabDesign → CrabCards`）。
  - `CCLectureStageView` → `CrabChatUI/Views/CCStageCompactRow.swift`（`CCStageCompactShowRow`、`CCStageMiniThumb`、`CCTrimmedStageButton`，R8）；`CCRoomIcons` → `CrabRoomList/Views/CCIconPickerSheet.swift`。
  - 注：`CCWindowMenu`（位于 `CCBubbleText.swift`）依赖 `CrabChatUI` 的 `CCMessageMenuHost` / `CCMessageMenuOverlay`，下沉 `CrabDesign` 会新增 `CrabDesign → CrabChatUI` 违规，留待第 6 批随 `CCBubbleText` 一并拆留在 `CrabChatUI`。
- **`CCMacChatLayout` 与 `CCVoiceModeControl`（`e58dcf3`）**：
  - `CCMacChatLayout.swift` 拆为 5 个文件并删除原文件：`CrabDesign/Views/CCMacLook.swift`（`CCMacLook`、`CCWindowDragArea`）、`CrabRoomList/Views/macOS/CCMacChatList.swift`（`CCMacMyAvatar`、`CCMacRail`、`CCMacChatList`、`CCMacChatRow`）、`CrabChatUI/Views/macOS/CCMacChatHeader.swift`（`CCMacChatHeader`、`CCHeaderStatusLine`）、`CrabChatUI/Views/macOS/CCMacComposer.swift`（`CCMacComposer`、`CCMacMicButton`）、`CrabChatUI/Views/macOS/CCMacTextView.swift`（`CCMacPasteboardIntake`、`CCComposingTextView`、`CCMacComposerKey`、`CCMacTextView`）。
  - `CCSettingsPages` 拆出 `CrabAudio/Views/CCVoiceModeControl.swift`（`CCVoiceModePalette`、`CCVoiceModeControl`、`CCVoiceModeRow`、`CCGestureCheckChip`，R9）。
- **元数据与基线（`7c5d1fa`）**：更新 `docs/architecture-moves.tsv`（新增 19 条、移除 `CCMacChatLayout.swift`）、`tools/typecheck-rules.sh`（新增 4 个纯 Foundation 文件：`CCChatTime`、`CCLinkSafetyRules`、`CCPowerCount`、`CCWindowID`；`CCTokenError.swift` 因引用含 `CryptoKit` 的 `CCDeviceAuthRules.ErrorKind` 列入 `EXCLUDED`）、`Tests/CCSidebarRulesTests.swift` 与 `Tests/CCFileShareRulesTests.swift` 依赖头、受影响 12 个模块 `README.md` 文件清单，并以 `arch-deps.py check --update` 重写基线。
- **验证**：
  - `python3 tools/arch-deps.py check`：违规模块对 **72 → 57 条**（文件对 **168 → 143**，净降 **15** 条 / **25** 对；Swift 文件 250 个，搬迁表缺 0 个）。消掉 **16** 条：`CrabCards → CrabChatUI`、`CrabChat → CrabDiagnostics`、`CrabChatUI → CrabSettings`、`CrabContract → CrabTransport`、`CrabDesign → CrabCards`、`CrabDesign → CrabSidebar`、`CrabFiles → CrabSidebar`、`CrabLiveActivity → CrabChatUI`、`CrabLocation → CrabChatUI`、`CrabLocation → CrabDiagnostics`、`CrabPlayback → CrabChatUI`、`CrabPlayback → CrabDiagnostics`、`CrabRooms → CrabChatUI`、`CrabRooms → CrabDiagnostics`、`CrabVoiceInput → CrabChatUI`、`CrabWatchLink → CrabChatUI`；迁移 **1** 条同层边：`CrabVoiceInput[5] → CrabRooms[5]`（1 对文件 `CCHoldToTalk → CCBotIdentity: CCBotName`，由原 `CrabVoiceInput[5] → CrabChatUI[7]` 下移而来，待第 11 批 R1 `CCRoomContext` 消除）。
  - iOS 构建（`-scheme VoiceAgent -destination 'generic/platform=iOS'`）：通过，覆盖 `VoiceAgent`、`CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`；`.app` 内 `README.md` 为 **0**。
  - macOS 构建（`-scheme VoiceAgent -destination 'platform=macOS'`）：通过，启动壳 `Contents/MacOS/VoiceAgent` SHA-256 保持 `6f4a7b8674baa5a77bc10e99f755071617123d059dc70a21f3341c7cdde38cc7` 不变；`.app` 内 `README.md` 为 **0**。
  - `tools/typecheck-rules.sh`：纳入 **81 个文件（21,152 行）**，排除 3 个（`CCEndpoint.swift`、`CCPTTPause.swift`、`CCTokenError.swift`），**0 错误**。
  - `python3 tools/run-offline-tests.py`：**77/77 通过**（含基准程序 1，失败 0、编不过 0、需要 Mac 0）。
- **安装与自测（覆盖安装，未卸载）**：
  - iPhone 17 Pro Max：14 个 Mach-O + 4 个 bundle 验签通过，`VoiceAgent`（PID `63170`）与 `CloseCrabActivity.appex`（PID `63171`）存活。
  - Mac：`/Applications/CloseCrab.app` `rsync` 覆盖（保持 ad-hoc 未签名，启动壳 SHA-256 一致），PID `13998` 存活；主窗口（1254×734）与经菜单栏「Settings…」打开的设置窗口（550×812）均正常渲染无崩溃；8 个房间均连接至 `excellent`，诊断日志自 `21:30` 起 0 报错。因 Mac 当前锁屏（`CGSSessionScreenIsLocked=1`），macOS 屏蔽了窗口内 `AXUIElement` 子树枚举，且 iPhone 处于锁屏状态，设置页内部切 tab / 会话列表 / 聊天头 / 输入框逐项人工点验待双端解锁后确认。
  - `tommy` 日志确认双端于 `21:30:32` 与 `21:31:01` 重连并完成 `cc.history` 补拉。

### 第 6 批（2027-01-02）

从 `main`（`8726001`）切出 `refactor/batch6-20270102`，按 §4.3.2–4.3.6 与 §6.2 拆分 7 个非热路径大文件（仅按既有类型 / 布局 / 分节 / `MARK` 边界机械拆分，按需放宽跨文件 `private` 为 `internal`，不改函数体与类型名）：

- **`HeadGestureDetector` 纯逻辑（`9523266`）**：
  - 将前 2,044 行 `nonisolated` 纯逻辑拆入 `CrabGestureCore/Rules/` 6 个文件：`HeadGestureConfig.swift`、`HeadGestureFilters.swift`、`HeadGestureGait.swift`、`HeadGestureClassifier.swift`、`HeadGestureAnswer.swift`、`HeadGestureTelemetry.swift`。
  - `HeadGestureDetector.swift` 保留 `HeadGestureEarcon` 与 `HeadGestureDetector` 运行时（852 行），严格按 §6.2 留待第 7 批迁入 `CrabAppShell/Live/HeadGesture/`（R4）。
  - 同步更新 `Tests/HeadGestureDetectorTests.swift` 依赖头为上述 6 个纯逻辑文件（断言未改）。
- **`CrabChatUI` 四个大文件（`2cc65ae`）**：
  - `ChatView.swift` → `Views/Rows/`：`CCChatRowView.swift`、`CCVoiceBubbles.swift`、`CCReplyControls.swift`、`CCRowBadges.swift`（4 文件）。
  - `CCBubbleText.swift` → `Views/BubbleText/`：`CCBubbleTextStyle.swift`、`CCBubbleText.swift`、`CCCodeBlockView.swift`、`CCMarkdownTableView.swift`、`iOS/CCBubbleTextCoreiOS.swift`、`macOS/CCBubbleTextCoreMac.swift`、`iOS/CCWindowMenu.swift`（7 文件；因 `arch-deps.py` / `typecheck-rules.sh` 要求全仓文件名唯一，iOS/macOS 文本控件分别命名为 `CCBubbleTextCoreiOS.swift` / `CCBubbleTextCoreMac.swift`；`CCWindowMenu` 因依赖 `CCMessageMenuHost` / `CCMessageMenuOverlay` 留在 `CrabChatUI`）。
  - `CCStepsView.swift` → `Views/Steps/`：`CCStepsPage.swift`、`CCStepsTerminal.swift`、`CCStepsPhonePage.swift`、`CCStepsEntry.swift`（4 文件）。
  - `CCChatList.swift` → `Views/ChatList/`：`CCChatLayout.swift`、`CCChatListController.swift`（925 行，内部暂不拆）、`CCChatTimelineView.swift`（3 文件）。
- **`CCRootView` 与 `CCSettingsPages`（`d7970f5`）**：
  - `CCRootView.swift` → `CrabAppShell/Views/Root/`：`CCRootView.swift`、`CCShell+Wide.swift`、`CCShell+Touch.swift`、`CCShell+Tiles.swift`、`CCShell+Chrome.swift`、`CCRootBanners.swift`（6 文件）。
  - `CCSettingsPages.swift` → `CrabSettings/Views/Sections/`：`CCSettingsHome.swift`、`CCAppearanceSection.swift`、`CCSoundSection.swift`、`CCIdleSleepSection.swift`、`CCConnectionSection.swift`、`CCAdvancedSection.swift`（6 文件）。
- **元数据与基线（`795d4ae`）**：更新 `docs/architecture-moves.tsv`（登记 36 个新文件、更新 `HeadGestureDetector.swift` 行数与备注、移除 6 个已拆原文件条目）、`tools/typecheck-rules.sh`（纳入 6 个 `HeadGesture*` 纯 Foundation 文件）、刷新 4 个受影响模块 `README.md` 文件清单，并以 `arch-deps.py check --update` 刷新第 6 批分层基线。
- **验证**：
  - `python3 tools/arch-deps.py stats`：全仓 **280 个 Swift 文件**（77,885 行，**0 重名**），`≥1000` 行文件仅剩 4 个：`CCAudioSessionPolicy.swift`（2,179）、`CCRooms.swift`（1,628，第 7 批）、`CCHighlightJS.swift`（1,488，不拆）、`CCFaceMotion.swift`（1,065，不拆）。
  - `python3 tools/arch-deps.py check`：违规模块对保持 **57 条**（新增 0、消掉 0，搬迁表缺 0 个）；参考文件对因同模块内单文件拆多文件由 143 增至 **156**（仅 `CrabChatUI → CrabAppShell` 13→20、`CrabLectureUI → CrabAppShell` 3→4、`CrabSettings → CrabAppShell` 3→8 三项）。
  - iOS 构建（`-scheme VoiceAgent -destination 'generic/platform=iOS'`）：通过，覆盖 `VoiceAgent`、`CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`；`.app` 内 `README.md` 为 **0**。
  - macOS 构建（`-scheme VoiceAgent -destination 'platform=macOS'`）：通过，启动壳 `Contents/MacOS/VoiceAgent` SHA-256 保持 `6f4a7b8674baa5a77bc10e99f755071617123d059dc70a21f3341c7cdde38cc7` 不变；`.app` 内 `README.md` 为 **0**。
  - `tools/typecheck-rules.sh`：纳入 **87 个文件（23,201 行）**，排除 3 个（`CCEndpoint.swift`、`CCPTTPause.swift`、`CCTokenError.swift`），**0 错误**。
  - `python3 tools/run-offline-tests.py`：**77/77 通过**（含基准程序 1，失败 0、编不过 0、需要 Mac 0）；其中 `HeadGestureDetectorTests` 全量通过（**188 passed, 0 failed**）。
- **安装与回归（覆盖安装，未卸载）**：
  - Mac：`/Applications/CloseCrab.app` `rsync` 覆盖（保持 ad-hoc 未签名，启动壳 SHA-256 一致），PID `21006` 存活，主窗口（1254×734）正常显示，8 个房间全部连接至 `excellent`，诊断日志自 `21:36:49` 起 0 报错；`tommy` 日志确认 `21:36:56` 完成 `cc.history` 补拉。因 Mac 处于锁屏状态（`CGSSessionScreenIsLocked=1`），macOS 屏蔽了窗口内 `AXUIElement` 子树，Mac 界面逐项交互点验待解锁后确认。
  - iPhone 17 Pro Max：14 个 Mach-O + 4 个 bundle 验签通过，已完成覆盖安装（版本 `1.0 (1)`，Apple Watch Ultra 查见 `1.0 (1)`）；解锁后成功拉起并于 `21:38:22–21:38:23` 完成 `cc.history` 补拉。随后实跑真机 XCUITest `CCChatUITests/testU5BlankIphone5Rounds`：**5/5 通过**（`61.020s`，`** TEST EXECUTE SUCCEEDED **`；U6 冷启动首次进 213–225 ms / 300 ms，U5 切走切回 71–92 ms / 150 ms，全程 0 帧空白）。测试后已按正常模式重启 `VoiceAgent`（PID `63275`）与 `CloseCrabActivity.appex`（PID `63276` / `63278`），无残留 `CCChatUITests-Runner`。长按菜单、步骤页与三种布局的目视交互待真机人工顺手确认。

### 第 7 批（2027-01-02，待实机回归，暂未合入 `main`）

从 `main`（`16acc33`）切出 `refactor/batch7-20270102`，按 §4.2、§4.3.1、§4.3.4、§4.3.5 与 §6.2 执行热路径机械拆分（不改业务逻辑与类型名，仅做访问控制放宽、`import` 补齐与 `CCRoomConnection` 同步钩子/转发）：

- **`HeadGestureDetector` 运行时迁移（`32bd7b5`，R4）**：纯 `git mv` 将 `CrabGestureCore/Views/HeadGestureDetector.swift` 迁至 `CrabAppShell/Live/HeadGesture/HeadGestureDetector.swift`（852 行，`+0/-0`，100% 重命名），删除已空的 `CrabGestureCore/Views/` 目录。
- **`CCAudioSessionPolicy` 按 `MARK` 拆 5 文件（`3397447`）**：
  - `CrabAudio/Views/CCAudioSessionPolicy.swift`（741 行，主体：状态、配置、切档；因 Swift 限制将 `idleSuspended` 存储属性与 `private init()` 保留在主类体）
  - `CrabAudio/Views/CCAudioSessionPolicy+PushToTalk.swift`（536 行）
  - `CrabAudio/Views/CCAudioSessionPolicy+Recovery.swift`（203 行）
  - `CrabAudio/Views/CCAudioSessionPolicy+Yield.swift`（450 行，含 `CallObserverRelay`）
  - `CrabAudio/Views/CCAudioSessionPolicy+Observer.swift`（286 行，含 `Observer`）
  - 归一化逐行比对（去空行 / `import` / `#if` 壳 / 跨文件 `private` 修饰）：`missing=0, extra=0`。
- **`CCRooms` 按 §4.3.1 拆 4 文件（`99272dd`）**：
  - `CrabTransport/Live/Session+CloseCrab.swift`（27 行，`extension Session`）
  - `CrabTransport/Live/CCRoomConnection.swift`（441 行，`@MainActor @Observable CCRoomConnection` ＋ `CCProbeGate`，通过 `onBeforeRefresh` / `onUpdateSpeaking` / `onBotPresentChanged` / `onAfterBotPresence` 4 个同步钩子将业务侧刷新交回 `CCRoomSlot`，不引入 `CrabTransport` 向上依赖）
  - `CrabAppShell/Live/CCRoomSlot.swift`（557 行，槽位装配、转发属性与静音/压低；对外属性与方法名原样保留，调用方 0 改动；紧跟 `CCRoomConnection` 初始化执行 `reassertMuteMode` 与 `dropAlwaysPrepared`）
  - `CrabAppShell/Live/CCRooms.swift`（692 行，`CCRooms` 槽位管理、重连、探活与麦克风总闸）
  - 删除原 `CrabAppShell/Views/CCRooms.swift`；R1（`CCRoomContext`）留待第 11 批。归一化逐行比对仅 3 处闭包内加 `self.` 前缀差异与新增的转发/钩子壳。
- **元数据与基线（`83f3b1b`）**：更新 `docs/architecture-moves.tsv`（新增 7 条、更新 3 条）、刷新 `CrabGestureCore` / `CrabAudio` / `CrabTransport` / `CrabAppShell` 四份模块 `README.md`，并以 `arch-deps.py check --update` 重写基线。
- **验证**：
  - `python3 tools/arch-deps.py stats`：全仓 **287 个 Swift 文件**（78,011 行，**0 重名**），`≥1000` 行文件仅剩 2 个显式不拆的文件：`CCHighlightJS.swift`（1,488）与 `CCFaceMotion.swift`（1,065）。
  - `python3 tools/arch-deps.py check`：违规模块对 **57 → 52 条**（新增 **0**、消掉 **5** 条：`CrabGestureCore` 向 `CrabAppShell` / `CrabAudio` / `CrabDiagnostics` / `CrabPlayback` / `CrabVoiceInput` 的全部违规；`CrabGestureCore` 移出模块级强连通分量，SCC 由 25 缩至 **24** 个模块；搬迁表缺 0）。参考文件对因单文件拆多文件由 156 变为 **169**。
  - iOS 构建（`-scheme VoiceAgent -destination 'generic/platform=iOS'`）：通过，覆盖 `VoiceAgent`、`CloseCrabActivity`、`CloseCrabWatch`、`CloseCrabWatchWidget`；`.app` 内 `README.md` 为 **0**。
  - macOS 构建（`-scheme VoiceAgent -destination 'platform=macOS'`）：通过，启动壳 `Contents/MacOS/VoiceAgent` SHA-256 保持 `6f4a7b8674baa5a77bc10e99f755071617123d059dc70a21f3341c7cdde38cc7` 不变；`.app` 内 `README.md` 为 **0**。
  - `tools/typecheck-rules.sh`：纳入 **87 个文件（23,201 行）**，排除 3 个（`CCEndpoint.swift`、`CCPTTPause.swift`、`CCTokenError.swift`），**0 错误**。
  - `python3 tools/run-offline-tests.py`：**77/77 通过**（含基准程序 1，失败 0、编不过 0、需要 Mac 0）；`HeadGestureDetectorTests` 单独复核 **188 passed, 0 failed**。
- **安装与冒烟（覆盖安装，未卸载；待按 §6.3 完整人工回归）**：
  - Mac：`/Applications/CloseCrab.app` `rsync` 覆盖（保持 ad-hoc 未签名，启动壳 SHA-256 一致），PID `34177` 存活，主窗口（1254×734）正常显示；诊断日志确认 `CCMacMicRelease` 静音模式 `restart` 与关闭录音预热生效、8 个房间全部连接至 `excellent` 并各自拉取 26 条斜杠命令、位置上报成功，0 报错；`tommy` 日志确认 `21:51:32` 完成 `cc.commands`（26 条）与 `cc.history` 补拉。因 Mac 锁屏（`CGSSessionScreenIsLocked=1`），未做窗口内点击。
  - iPhone 17 Pro Max：14 个 Mach-O + 4 个 bundle 验签通过，覆盖安装并拉起成功，`VoiceAgent`（PID `63383`）与 `CloseCrabActivity.appex`（PID `63384`）存活，Apple Watch Ultra 查见 `1.0 (1)`；`tommy` 日志确认 `21:51:53` 完成 `cc.history` 与 `cc.commands`（26 条）。拉取真机诊断日志确认 `[CCHeadGesture]` 正常启动并连上耳机运动传感器、`[audio]` 路由变化观察者（`+Recovery`）正常触发、`[CCRooms]` 全部 7 个远端房间建连且 bot 进房；仅见 1 条锁屏期粗定位回调错误 `kCLErrorDomain error 1`（非本批改动）。因涉及真实麦克风、耳朵监听、蓝牙耳机、锁屏/灵动岛与双手操作，且 iPhone 随后处于锁屏状态，发语音/听回复/暂停续播/按住说话/锁屏卡片/外接麦等物理交互项待 Chris 按 §6.3 完整清单实测后合入 `main`。
