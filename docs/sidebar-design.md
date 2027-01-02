# CloseCrab App · 右侧 sidebar 设计（参考 Antigravity）

> 设计稿 2026-12-14。**Chris 已拍板：Q1–Q12 全按推荐，外加文首三条。第一期已实现**（实现跟本文不一致的地方见文末「第一期实现备注」）。
> HTML 版（带三端线框图）：https://cc.higcp.com/pages/app-sidebar-design-20261214-184739.html
> 任务原话（Chris 12-14 18:42 HKT）：「咱们右边的部分统一就叫 sidebar。App 头部放一个 sidebar 的开关，就是 Antigravity App 那种。sidebar 里可以显示现在的 sub agent 和 steps，也可以打开文件，比如 md、pdf、表格，或者直接打开一个 Chrome 浏览器也行。你看看好不好弄。sidebar 上面可以有多个 tab，还能挨个关掉。」

## 一句话

能做，内容都能复用，要换的只是外壳。现在步骤详情页已经是右侧一栏（系统 `.inspector`，窄时盖在聊天上）。这次在 **Mac 和 iPad** 上把这一栏升级成**带 tab 的 sidebar**，里面放四种 tab：步骤、后台任务、文件、浏览器，外加一个「＋」启动页。sidebar 不限宽度，也可以全屏。外壳从 `.inspector` **换成自己写的分栏**，理由见 §3.0。**iPhone 不做 tab**：一次只显示一个全屏页（§3.3）。

**第一期**做这些（Mac / iPad）：自定义分栏（拖动不限宽、全屏）、tab 栏、头部开关和快捷键、步骤 tab（现有页面搬进来）、文件 tab（现有查看器搬进来，再加 PDF 和图片）、浏览器 tab（WKWebView）、最简启动页。iPhone 上点步骤、附件、链接，各推入一个单页。**服务端协议不用改**。

### 已拍板（Chris 12-14 18:47 / 18:48）

1. **iPhone 一次只显示一个页面**：不做多 tab，没有 tab 栏，没有启动页。点步骤图标、附件或链接，推入一个单独的全屏页，看完返回聊天。同一时间只有一个页面。多 tab、关闭 tab、启动页只在 Mac 和 iPad 上做。
2. **sidebar 不限宽度**（Mac / iPad）：去掉现在 inspector 最大 560 的限制。拖分隔条可以把 sidebar 拉得很宽，只给聊天栏留一个最小宽度：**360pt**。这个数沿用现在的 `CCMacColumns.chatMin`，iPhone 竖屏聊天页就是这个量级，气泡、五颗播放键、处理中卡片在这个宽度都排得下。
3. **sidebar 能全屏**（Mac / iPad）：tab 栏右上角放一颗全屏按钮。点一下 sidebar 占满整个窗口，聊天栏隐藏；再点一下恢复。Mac 配快捷键 **⌘⌥M**，**Esc 也能退出**。

「Chrome 浏览器」要说实话：App 里嵌不进真正的 Chrome。iOS 上所有浏览网页的 App 都必须用 WebKit。Mac 上我们用 WebKit 内嵌，再加一个「在 Chrome 中打开」的按钮。

---

## 0. 现状（读代码得来的）

| 现在的东西 | 在哪 | 怎么出现 |
|---|---|---|
| 步骤详情页（主助手 / 子助手 tab ＋ 终端风格步骤） | `Modules/CrabChatUI/Views/CCStepsView.swift`：`CCStepsPage`（共用内容）、`CCStepsInspectorHost`（Mac / iPad）、`CCStepsPhoneHost`（iPhone） | Mac / iPad：系统 `.inspector`，宽 320–560；聊天页宽度 ≥ `chatMin 360 + inspectorMin 320`（回差 24）才并排，否则盖在聊天页上（`CCMacColumns.inspectorInline`）。iPhone：同一个 NavigationStack 推一层 |
| 入口 | 回复气泡最右的「列表」图标（`CCStepsEntry`，有蓝色角标）、「处理中」卡片 | 走环境值 `ccOpenSteps(CCStepsRoute)`。开着时点同一个入口会收起 |
| 三栏响应式 | `CCMacColumns.layout`，`CCRootView.macChatLayout` | 图标栏 60 ＋ 会话列表 180–380（可拖，默认 250）＋ 聊天 ≥ 360；Mac 宽度 < 600 变单栏（iPad < 612）。iPad 只有 regular 宽度才走这套，compact 就换手机布局 |
| 文件查看 | `CCAttachViews.swift` 的 `CCAttachFileCard`；`CCFileViewer.swift`；分流规则在 `CCFileViewerRules.kind` | md / json / 代码日志 / html 走自己的查看器（WKWebView，禁 JS、CSP 禁外连、点链接交给系统浏览器），用 **sheet** 打开；其余类型（PDF、Office、CSV……）走 `.quickLookPreview` |
| 图片 | `CCAttachImageBubble` → `CCAttachViewer` | Mac 用 sheet（720×540 起），iOS 用 `fullScreenCover` |
| 聊天里的链接 | `CCChatType` 用 `AttributedString(markdown:)` 渲染，没有自定义 `openURL` | 交给系统默认处理，也就是打开默认浏览器 |
| 后台子助手数据 | `CCBotStatus`：`cc.bot.state.tasks[]`（每条有 `tu / bg / st / what / act / sec / n / last / par`），`jobsByTu` 最多存 300 条 | 目前只用在步骤图标的角标和步骤页的 tab 上，**没有一个总览页** |
| Mac 已占用的快捷键 | `CCMacCommands.swift` / `CCMenuBar.swift` | ⌘T 字幕、⌘⌥D 诊断、⌘⇧H 挂断全部、⌘K 去哪个房间、⌘⇧M 静音、⌥↑/↓ 切房间、⌘1–9、⌘,、⌘Q |

### 0.1 Antigravity 的 side panel 是怎么做的（官方文档）

出处：[Side panel and Overview panel](https://antigravity.google/docs/side-panel)、[快捷键速查](https://antigravity.google/docs/cheatsheet)、[Side question (/btw)](https://antigravity.google/docs/commands/btw)。

- **叫法跟我们正好相反**：Antigravity 把左边的会话列表叫 sidebar（⌘B），右边叫 **side panel**（⌘⇧B）。Chris 定了我们右边就叫 sidebar，下文都按这个说。
- 右边每样东西各开一个 tab：artifact、文件、diff、终端、子 agent 的对话、网页。窗口右上角有 **Toggle Side Panel** 按钮。
- 「＋」新建 tab，或者按 ⌘T。启动页最上面是「Search or enter a URL」，可以搜已经开着的 tab、项目文件、子 agent、后台任务，也可以直接输网址或搜索词。下面是 Review / Open File / Terminal / Browser 几个入口，再往下是 Overview 的各个分组（截图里是 Background Tasks）。
- **预览 tab**：从搜索或文件树打开的文件是预览 tab，名字用斜体显示，再开下一个文件会替换掉它；双击 tab 就固定下来。（**我们不照这条做**，12-14 22:55 起取消了预览 tab，见 §1「打开规则」。）
- 关 tab：鼠标移上去点 ×、中键点击、或者 ⌘W。**关掉最后一个 tab，side panel 也跟着关**。右键可以关其他 tab、关左边或右边的。⌘⇧T 按原位置和原滚动位置重开刚关掉的 tab。tab 可以拖动排序，⌃Tab / ⌃⇧Tab 切换。
- **最大化**（⌘⇧M）：side panel 盖住整个对话，底部浮起一个输入框胶囊，能看 agent 状态、发追问。
- Side Question：把对话 fork 一份、只读地回答一个问题，答案在 side panel 的一个 tab 里显示，可以继续追问，也可以「Continue as a New Conversation」。
- Background Tasks：后台任务列表，点一个在 tab 里打开；鼠标移上去可以 Cancel Task。运行中的总是显示，跑完的要点 See all 才出来。

---

## 1. 命名和结构

```
 聊天页                              │ sidebar
┌──────────────────────────────────┐┌─────────────────────────────────────────┐
│ Jarvis   ⏱45s·ctx74%…   📞  ⋯     ││ [≣ 第12轮 ×][⚙ 后台任务 ×][📄 x.md ×] ＋  ⤢ ◨│ ← tab 栏（高 52，跟聊天标题栏齐平）
│                                  ││─────────────────────────────────────────│
│  气泡 …                           ││   当前 tab 的内容                         │
│                                  ││                                         │
└──────────────────────────────────┘└─────────────────────────────────────────┘
       sidebar 关着时，◨ 在聊天标题栏最右（⋯ 的右边）；开着时移到 tab 栏最右，⤢ 是全屏（已拍板）
```

- **名字**：界面上统一叫「sidebar」（中文界面也直接写 sidebar，菜单项叫「显示 sidebar / 隐藏 sidebar」）。代码里叫 `CCSidebar*`。现有的 `CCRoomSidebar` 是左边的老房间栏，眼下只有 visionOS 那套布局在用，**建议改名成 `CCRoomList` 免得混**（待拍板 Q1）。
- 本节和 §2、§4 说的 tab 都**只在 Mac / iPad 上有**。iPhone 见 §3.3。
- **开关的位置和图标**跟 Antigravity 一样放右上角，SF Symbol 用 `sidebar.right`。sidebar 关着时，按钮在聊天标题栏最右（`CCMacChatHeader` 的 ⋯ 右边）。开着时 sidebar 占满聊天区右侧的整个高度（现在 inspector 就是这样），按钮移到 tab 栏最右，左边再放一颗全屏 `⤢`（SF Symbol `arrow.up.left.and.arrow.down.right`；全屏时换成 `arrow.down.right.and.arrow.up.left`），跟截图一致。sidebar 关着、但还有后台子助手在跑时，按钮上挂一个蓝色数字角标（跟步骤图标的角标同一个样式）。
- **tab 栏**：每个 tab 是「图标 ＋ 标题 ＋ ×」。× 平时压淡，鼠标移上去或者是当前 tab 才变实（Mac）。iPad 上 × 一直显示，点按区域 44pt。tab 太多就横向滚动，最右边固定一个「＋」。**关掉最后一个 tab，sidebar 也跟着关**（照 Antigravity）。
- **打开规则**（12-14 22:55 Chris 改定，取代原来照 Antigravity 做的「预览 tab」）：**没有预览 tab**，不斜体、不原位替换、也没有「固定」操作，所有 tab 都是普通 tab。
  - 聊天里点一个附件：这个附件还没开过 ⇒ **在 tab 栏最后新开一个 tab** 并切过去；已经开着 ⇒ 切到那个 tab，不重复开。
  - 点回复下面的步骤图标 / 处理中卡片：这一轮已经有 tab ⇒ 聚焦；没有 ⇒ 在最后新开。
  - 点聊天里的链接：同一个网址已经开着 ⇒ 聚焦；否则新开浏览器 tab。
  - 「是不是同一个」：附件按 att id，步骤按 turn log id，浏览器按网址（只对从聊天点进来的链接去重，启动页新开的浏览器每次都是新的）。
  - **新 tab 放最后，不插在当前 tab 右边**：tab 顺序 ＝ 打开顺序，新开的永远在最右，用户不用找；从聊天里自上而下挨个点，tab 栏顺序跟聊天里卡片的顺序一致。插在当前右边（Chrome 点链接的做法）只在「先切回前面某个 tab 再点新文件」时才跟放最后有区别，那时新 tab 会夹在中间、顺序就乱了。
  - **Mac 上按住 ⌥ 点附件**：不新开，原位换掉当前 tab（被换掉的进「最近关闭」，⌘⇧T 能找回）；要开的已经开着时照旧只聚焦。iPad 不看修饰键。
  - 数量上限、超了怎么办见 §4.3 ①。tab 多了 tab 栏横向滚动；每个 tab 的标题宽度有上下限（36–170pt），太长中间截断。
- **拖动排序**：第二期做。Mac / iPad 用 SwiftUI 的 `.draggable` / `.dropDestination`。
- **快捷键（Mac）**：

| 动作 | 推荐 | 理由 |
|---|---|---|
| 显示 / 隐藏 sidebar | **⌘⇧B** | Antigravity 官方就是这个键，肌肉记忆通用；我们的 App 里没被占用。Chris 提的 ⌘\ 和 ⌘⌥S 也都没被占用，可以再加 ⌘\ 当别名（Q2） |
| 新建 tab（启动页） | ⌘⌥T | Antigravity 用 ⌘T，但我们的 ⌘T 已经是「显示 / 隐藏字幕」（`CCMacCommands`）。不抢（Q2） |
| 关当前 tab | ⌘W（**仅 sidebar 开着时**） | sidebar 关着时 ⌘W 照旧关窗口，跟 Antigravity 一样：side panel 关着时 ⌘W 才去关别的东西 |
| 重开刚关掉的 tab | ⌘⇧T | 没被占用 |
| 下一个 / 上一个 tab | ⌃Tab / ⌃⇧Tab | 同 Antigravity |
| sidebar 全屏 / 还原 | **⌘⌥M**（已拍板要有快捷键） | Antigravity 的「最大化」用 ⌘⇧M，但我们的 ⌘⇧M 已经是「静音当前房间」；保留字母 M，换成 ⌥。⌃⌘F 是系统的窗口全屏，不能占 |
| Esc | 全屏或浮层状态下回到聊天 | 已拍板；现在的步骤页也是这样。焦点在浏览器地址栏时，Esc 先退出地址栏编辑，再按一次才退出全屏 |

> 系统自带的 `InspectorCommands` 用的是 ⌃⌘I 开关 inspector（[Apple 文档](https://developer.apple.com/documentation/swiftui/inspectorcommands)）。我们不挂它，免得同一个 sidebar 有两套键。

---

## 2. tab 类型

先统一一条：**每个 tab 有一个去重键**。同一个键再打开一次，就聚焦到已有的 tab，不会再开一个。

| tab | 去重键 | 图标 | 标题 |
|---|---|---|---|
| 步骤 | `steps:<日志 id>` | `list.bullet.rectangle` | 「第 N 轮 · 9 步」，跑着的时候前面有转圈 |
| 后台任务 | `tasks`（每个会话只有一个） | `square.stack.3d.up` | 「后台任务 2」，后面的数字是正在跑的个数 |
| 文件 | `file:<att id>` | 按类型来（复用 `CCAttachRules.fileSymbol`） | 文件名，中间截断 |
| 浏览器 | 每次新开都是新的（不去重）；**从聊天点同一个链接**时，如果已经有 tab 开着这个网址就聚焦它 | 网站 favicon，拿不到就用 `globe` | 网页标题，没有就用域名 |
| 启动页 | `launcher`（最多一个） | `plus` | 「新 tab」 |

### 2.1 步骤 / 子助手 tab

- **内容**：把现在的 `CCStepsPage` 原样搬进来，包括信息条、子助手 tab 行、终端和「↓ N 条新步骤」。只把顶上那一行（标题 / 复制 / ✕）去掉：标题挪到 tab 上，「复制当前 tab」挪进 tab 的右键菜单和内容区右上角的一个小按钮，✕ 由 tab 的 × 和 sidebar 开关来管。
- **从哪打开**：回复气泡上的步骤图标、处理中卡片、后台任务 tab 里的一行、启动页的「步骤」。
  - 这一轮的 tab 已经开着 ⇒ 聚焦它，sidebar 关着就打开。
  - 没开 ⇒ 在 tab 栏最后新开一个 tab（12-14 22:55 起不再替换别的 tab，见 §1「打开规则」）。
  - **行为变化**：现在「开着时再点同一个入口 ＝ 收起」，以后改成**只聚焦、不收起**。收起交给 sidebar 开关 / ⌘⇧B / Esc。原因：有了 tab 之后，「点一下关掉整个 sidebar」会把其他 tab 也一起藏起来，不符合预期（Q3）。
- **子助手**：第一期**保留 tab 里面那一行子助手 tab**（12-15 Chris 定的「一排 tab」），也就是 sidebar tab 栏下面还有一行内层 tab。右键菜单加一项「在新 tab 打开子助手」，留到第二期。Antigravity 是每个子 agent 各开一个 tab，我们暂时不这么做：后台子助手常常一轮派好几个，各开一个 tab 很快就满了（Q4）。
- **关闭后**：只是视图没了，步骤数据还在 `CCBotStatus.records` 里，再点入口立刻重开。终端滚动位置跟着 tab 走（见 §4），关了就不保留了，⌘⇧T 重开会恢复。

### 2.2 后台任务 tab（对应 Antigravity 的 Background Tasks）

- **内容**：这个会话**正在跑的**子助手和后台命令，分两组显示（协议本来就要求分开：`bot-state-protocol.md`「`subs` 和 `bg` 是两组数」）：

```
 子助手 · 2 在跑
 ● 甲：看系统状态             general-purpose · 5 步 · 1分12秒
   ⎿ Bash(df -h)                                        ›
 ● 乙：查日志                  …
 后台命令 · 1 在跑
 ● tail -f bot.log            32秒                        ›
 ─────────
 已完成（12）  展开 ▾                         ← 跑完的折起来，照 Antigravity「See all」
```

- **数据**：`cc.bot.state.tasks[]` 加上 `jobsByTu`（最多 300 条，已有），**不用新协议**。每行显示 `what`（派它去干什么）、`act` / `last`（正在干什么）、`n`（几步）、`sec`（多久），颜色和步骤页 tab 的状态点一致。
- **点一行**：打开派它的那一轮的步骤 tab，并直接选中这个子助手（`CCStepsRoute(log, sub: tu)`）。找「派它的那一轮」的办法：App 收到的 `cc.bot.step.spawn[]` 里有 `sub` 和 `log`。本机没有这条记录（比如 App 重启过、步骤还没拉过）时，只显示卡片本身，「›」变灰并提示「这一轮的步骤不在本机」。
- **从哪打开**：启动页的菜单、启动页下方的列表（截图那样）、sidebar 开关上的角标（点角标直接开这个 tab）。
- **停止按钮**：**第一期不做**。服务端现在没有「停掉某个子 agent」的接口，要加 RPC（第三期，Q9）。
- **关闭后**：没有任何代价，数据一直在 `CCBotStatus` 里更新。

### 2.3 文件 tab

聊天里点附件，Mac / iPad **默认在 sidebar 开 tab**（没开过就新开、开过就聚焦，§1「打开规则」），iPhone 推入单独的文件页，**都不再弹 sheet**。本地没有原件就先 `cc.file.get`，tab 里显示进度。原件过期了，tab 里写「原文件已过期」，图片如果还有缩略图就显示缩略图（跟现在的规则一样）。

| 类型 | 怎么显示 | 期 |
|---|---|---|
| md / json / 代码日志 / html | 现在的 `CCFileViewer` 搬进来：去掉 sheet 外壳，顶栏的「源文件 / 换行 / 存储 / 分享」挪到内容区顶上的一条细工具栏。**仍然禁 JS、禁外连**（§6） | 一 |
| PDF | **PDFKit 的 `PDFView`**，自己包一层 `UIViewRepresentable` / `NSViewRepresentable`。`PDFView` 自带选字、翻页、缩放、拷贝（[Apple：PDFView](https://developer.apple.com/documentation/pdfkit/pdfview)，iOS 11 / macOS 10.4 起）。第二期加页内搜索和缩略图栏 | 一 |
| 图片 | tab 里适配宽度显示，双指 / ⌘± 缩放。右上角一颗「全屏」，点了走现在的 `CCAttachViewer`。**iPhone 仍然直接全屏**，跟现在一样（§3.3） | 一 |
| csv / tsv | 自己解析（第一期先只读前 5000 行），用 SwiftUI **`Table`**（iOS 16 / macOS 12 起）。⚠️ Apple 文档写明：在 iPhone 和 compact 宽度下，`Table` 只显示第一列（[Apple：Table](https://developer.apple.com/documentation/swiftui/table)「Using tables on different platforms」）。所以 iPhone 不能用它，改成自己画的二维滚动网格（`ScrollView([.horizontal, .vertical])` ＋ 懒加载行）。第一期 csv 先照旧走 Quick Look | 二 |
| xlsx / docx / pptx / Keynote 等 | **Mac**：AppKit 的 **`QLPreviewView`**（Quartz / QuickLookUI，macOS 10.6 起）。官方说明就是「可以嵌进视图层级的 Quick Look 预览」（[Apple：QLPreviewView](https://developer.apple.com/documentation/quicklookui/qlpreviewview)），包一层 `NSViewRepresentable` 放进 tab 就行。**iOS**：`QLPreviewController` 官方只写了两种用法：模态 present，或者 push 进 `UINavigationController`（[Apple：QLPreviewController](https://developer.apple.com/documentation/quicklook/qlpreviewcontroller)「Presenting a preview controller」）。文档没写能当子视图控制器嵌进去，还写了 Mac Catalyst 下嵌进别的 VC 只显示缩略图。所以第一期 iOS 的 tab 里放一张文件卡片和一个「预览」按钮，点了走现在的模态 Quick Look。第二期花半天试试把 `QLPreviewController` 作为子 VC 嵌进 tab（`UIViewControllerRepresentable`），真机稳定才用 | Mac 一 / iOS 二 |
| 音视频 / 其他 | 跟上一行一样（Quick Look） | 一 |

- **关闭后**：网页视图释放，文件留在 `CCFileStore` 的缓存里（按 LRU 清，规则不变），重开不用再下载。

### 2.4 浏览器 tab

- **实话**：
  - **iOS / iPadOS**：App Store 审核指南 2.5.6 写着「浏览网页的 App 必须使用相应的 WebKit 框架和 WebKit JavaScript」。只有欧盟和日本可以申请权限用别的浏览器引擎（[App Review Guidelines 2.5.6](https://developer.apple.com/app-store/review/guidelines/)、[BrowserEngineKit](https://developer.apple.com/documentation/browserenginekit)，iOS 17.4 起）。我们不在那两个地区，也不是浏览器 App，所以**只能用 WebKit**。iPhone 上的 Chrome 本身也是 WebKit 内核。
  - **Mac**：技术上可以嵌 Chromium（比如 Chromium Embedded Framework），但要多带一整份 Chromium 进 App、自己跟进安全更新，**不推荐**。我们用 WKWebView，再加一个「在 Chrome 中打开」：调用 `NSWorkspace.open(_:withApplicationAt:configuration:completionHandler:)`（macOS 10.15 起，[Apple 文档](https://developer.apple.com/documentation/appkit/nsworkspace/open%28_:withapplicationat:configuration:completionhandler:%29)），App 路径用 `urlForApplication(withBundleIdentifier: "com.google.Chrome")` 找。没装 Chrome 就不显示这一项。
- **用什么写**：**`WKWebView` 包一层**（Mac 和 iOS 各写一个 Representable，跟现在的 `CCFileViewer` 一样的做法）。部署目标是 26，其实 SwiftUI 原生的 `WebView` ＋ `WebPage` 也能用（iOS / macOS 26 起，[Apple：WebView](https://developer.apple.com/documentation/webkit/webview-swift.struct)、[WebPage](https://developer.apple.com/documentation/webkit/webpage)），代码更少。但下面几样我们要用的东西，文档里能对上的是 WKWebView 的 API：`interactionState`（保存 / 恢复前进后退状态，iOS 15 / macOS 12 起）、`webViewWebContentProcessDidTerminate`（网页进程被系统杀掉的回调）、`takeSnapshot`（休眠时截图）。另外 `WebPage` 文档写明「同一时刻只能绑一个 `WebView`」，我们的 sidebar 有并排、浮层、全屏三种状态，要保证切换时不重新绑定。**结论：先用 WKWebView，第一天再花一小时看 WebPage 能不能覆盖这些，能的话再换**（实测项 T3）。
- **界面**：

```
 ‹  ›  ⟳   🔒 cc.higcp.com/pages/app-…          ⋯
 ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔ 加载进度条（2pt，珊瑚色）
 网页
 ⋯ 菜单：在默认浏览器打开 / 在 Chrome 中打开（Mac）/ 拷贝链接 / 分享 / 页内查找（二期）
```

  - 地址栏：输入网址就打开；输入的不像网址就用 Google 搜索。只允许 `http` / `https` / `about:blank`（§6）。
  - 左右滑动前进后退（`allowsBackForwardNavigationGestures`），Mac 上 ⌘[ / ⌘] 前进后退（只在浏览器 tab 有焦点时生效）。
  - `target=_blank` 和 `window.open`：在 sidebar 里新开一个浏览器 tab。
  - 下载、摄像头和麦克风权限：第一期一律拒绝，提示「请在外部浏览器打开」。
- **从哪打开**：启动页的地址栏或菜单「浏览器」；**聊天里点链接**（推荐默认在 sidebar 浏览器 tab 打开，Q5）；Mac 上 ⌘ 点击链接，或者右键选「在默认浏览器打开」，就走系统浏览器。
- **关闭后**：网页视图释放，进程跟着回收。⌘⇧T 重开时恢复网址和前进后退历史（在内存里留着 `interactionState`）。

### 2.5 启动页（「＋」）

```
 🔍 搜索或输入网址                                 ← 第一期：网址 / 搜索；第二期：同时搜已开的 tab、本会话的文件和链接、子助手
 ⚙ 后台任务
 📄 打开文件…        → 本会话收到 / 发出的附件列表（按时间倒序）＋「从本机选…」（fileImporter，只看不发）
 🌐 浏览器           → 空白浏览器 tab，光标进地址栏
 ≣ 步骤              → 最近 20 轮（有工具调用的），点一行开那一轮
 💬 Side Question    （第三期，见下）
 ─────────
 后台任务 · 2         ← 跟截图一样，直接列正在跑的，点一行开对应的步骤 tab
 最近关闭             ← 第二期，⌘⇧T 的可视版
```

Antigravity 里另外两项要不要做：

| 菜单项 | Antigravity 是什么 | 我们做不做 |
|---|---|---|
| **Terminal** | 在你的工作区开一个本机终端 | **不做（推荐）**。我们这边的「终端」只能是 bot 那台机器上的远程 shell：服务端要开 PTY、走 LiveKit 转发键盘输入，等于给手机一个服务器 root shell，安全面太大。而且 bot 本来就能替你跑命令。如果真想看，可以退一步做「只读日志」tab（tail `bot.log`，要加一个只读的服务端接口），放第三期以后 |
| **Side Question** | fork 一份当前对话，只读地回答一个问题，不打断主 agent，也不进主历史；在 tab 里继续追问；可以「转成新对话」 | **值得做，放第三期**。我们的痛点正好是 bot 忙着跑长任务的时候，插一句话会排队或者打断它。服务端有现成的底子：Claude CLI 有 `--fork-session`（resume 时生成新的 session id，本机 `claude --help` 确认过）。但要新加一个 RPC（比如 `cc.side.ask {log, text}`），另起一个 worker 进程，回复走 tab 自己的数据流，不进影子。App 这边要给 tab 加一个自己的输入框。服务端和 App 合计 4–6 天 |
| Review / Plugins | git diff 审阅 / 插件视图 | 不做，我们没有对应的东西 |
| （我们自己加的）**本会话的链接** | 对应 Antigravity Overview 里的 Links | **第二期**。bot 经常发 CC Pages 链接，汇总成一个列表，点了在浏览器 tab 打开 |

---

## 3. 三端适配

### 3.0 外壳：`.inspector` 做不到「不限宽」和「全屏」，换成自定义分栏

查过以后的结论：**`.inspector` 不满足 18:48 拍板的两条，推荐换成自己写的分栏（自己画分隔条），不用 `HSplitView`。**

| 要求 | `.inspector` 能不能做到 | 依据 |
|---|---|---|
| 不限宽、拖得很宽 | **没把握**。`inspectorColumnWidth(min:ideal:max:)` 的 max 可以填一个很大的数，但 Apple 文档原话是「只有部分平台支持可变宽度的 inspector 列；给了当前环境不支持的宽度，SwiftUI 可能改用别的宽度」。文档没写哪些平台支持。社区文章写的是「macOS 上」用户可以在范围内拖动，没说 iPad 也可以 | [Apple：inspectorColumnWidth](https://developer.apple.com/documentation/swiftui/view/inspectorcolumnwidth%28min:ideal:max:%29)；[Nil Coalescing：Inspectors in SwiftUI](https://nilcoalescing.com/blog/InspectorInSwiftUI) |
| 记住拖出来的宽度 | **有人报告不生效**。WWDC23 说系统会跨启动保留用户拖的宽度，但有开发者在 macOS 15.5 和 macOS 26 上实测都没有：每次都按最小宽度启动，双击分隔条也不回到 ideal | [Stack Overflow 79685342](https://stackoverflow.com/questions/79685342/swiftui-inspector-width-restoration)（社区报告，我们没复现） |
| 全屏（sidebar 占满窗口、聊天隐藏） | **做不到**。inspector 的接口只有「显示 / 隐藏」和列宽，没有「占满、把主内容藏起来」的模式。真要做，只能另外画一层盖住，也就是绕开 inspector | [Apple：inspector(isPresented:content:)](https://developer.apple.com/documentation/swiftui/view/inspector%28ispresented:content:%29) 的接口本身 |
| 稳定性 | 有人报告 iPadOS 26 上开着 inspector 调窗口大小，内容会卡死；macOS 上拖 inspector 宽度会崩溃、调窗口时 inspector 自己变宽 | [Reddit r/SwiftUI](https://www.reddit.com/r/SwiftUI/comments/1r35cyy/i_think_apple_needs_to_fix_swiftui_inspector_api)（**只是社区帖子，没核实，仅作风险参考**） |

**为什么也不用 `HSplitView`**：它**只有 macOS 有**（macOS 10.15 起，[Apple：HSplitView](https://developer.apple.com/documentation/swiftui/hsplitview)），iPad 用不了。文档里也没有读取或设置分隔条位置的接口，而我们要的「记住宽度」「先收会话列表」「全屏」都得自己控制宽度。

**自定义分栏怎么写**：

- 跟会话列表用同一个套路。会话列表右沿已经有一个自己写的拖把（`CCRootView.macListResizeHandle`，6pt 宽，全局坐标算位移，Mac 上悬停换成左右箭头光标），sidebar 左沿照抄一个，宽度存本机。
- 宽度规则写进 `CCMacColumns`（纯逻辑，离线可测），把现在的 `inspectorInline` 换掉：
  - sidebar 宽度 ∈ [`sidebarMin 320`, 页宽 − `chatMin 360`]，**没有固定上限**。
  - 拖到让聊天比 360 还窄，就停在 360（不会自动跳成全屏，避免误触）。
  - 窗口变窄时先保聊天 360，再压 sidebar 到 320，再收会话列表（Q7），最后才变浮层。
- Mac / iPad 共用一套代码。
- 代价：系统的滑入动画、读屏支持要自己补（分隔条加 `accessibilityAdjustableAction`，左右调宽度）。比继续用 inspector 大约多 1 天。

### 3.1 Mac

- **并排**：「图标栏 60 ｜ 会话列表 180–380 ｜ 聊天 ≥ 360 ｜ 分隔条 ｜ sidebar ≥ 320，不限宽」。
- **窗口窄了怎么办**（推荐，Q7）：按这个顺序让空间——**聊天 ≥ 360 > sidebar ≥ 320 > 会话列表**。
  1. 打开 sidebar 时并排放不下，**先把会话列表收起来**，变成单栏（标题左边出「‹」），这样腾出 180–380。
  2. 还放不下，sidebar **盖在聊天上面**，跟现在的浮层一样：淡入淡出、没有投影、Esc 回聊天。
  3. 关掉 sidebar，会话列表按原来的宽度回来。
  - 推算（全用代码里的常数）：并排要「聊天页宽 ≥ 360 + 320 = 680」（再加上分隔条，回差照现在 ±12）。保留默认 250 的列表，整窗大约要 60 + 250 + 692 ≈ **1000** 宽才能并排；收起列表后约 **750** 就够。
- **全屏**（已拍板，第一期就做）：点 `⤢` 或按 ⌘⌥M，sidebar 占满整个窗口，图标栏、会话列表、聊天全部隐藏。tab 栏左边留出红黄绿三个窗口按钮的位置（窗口的标题栏是藏起来的，按钮浮在内容上）。再点 `⤢`、按 ⌘⌥M 或 Esc 就恢复，回到原来的宽度。全屏时关掉最后一个 tab，也会退出全屏。全屏状态每个会话各记一份，切会话时跟着切。
  - 第二期在全屏底部加一个浮动的输入框胶囊（照 Antigravity：能看 bot 状态、直接发追问），第一期全屏时要说话得先退出全屏。
  - 窗口窄到要用浮层的时候，浮层的样子跟全屏一样，只是由宽度触发、不是用户点出来的。两者共用一套画法。

### 3.2 iPad

- iPad 在 regular 宽度时走的是跟 Mac 同一套 `macChatLayout`，所以**跟 Mac 用同一套规则**，不按横竖屏分，只看宽度（Apple HIG：「根据 size class 决定布局，不要根据设备类型或方向」，[Layout](https://developer.apple.com/design/human-interface-guidelines/layout)；`CCRootView` 里也是这么写的）。
  - **横屏全屏**：一般宽度够，三栏 ＋ sidebar 并排。
  - **竖屏全屏**：宽度通常放不下「列表 250 ＋ 聊天 360 ＋ sidebar 320」，按 §3.1 的顺序**先收会话列表**，变成「图标栏 ＋ 聊天 ＋ sidebar」。再窄就用浮层。具体到某个机型多宽，开工时用真机量 `macLayoutWidth`，这里不写死。
  - **分屏或台前调度窄到 compact**：外层已经换成手机布局，跟 iPhone 一样一次只显示一个页面（§3.3）。tab 状态保留在内存里，窗口拉宽回 regular 后还在。
- 全屏按钮和 Esc（外接键盘）跟 Mac 一样。
- 触屏细节：tab 的 × 一直显示，点按区域 44pt；分隔条的拖动热区放宽到 20pt（只画 1pt 的线）；拖动排序用长按拖。

### 3.3 iPhone：一次只显示一个页面（已拍板）

- **没有 tab、没有 tab 栏、没有启动页、没有 sidebar 开关。**
- 点**步骤图标 / 处理中卡片** ⇒ 推入步骤页（就是现在的 `CCStepsPhoneHost`，原样保留）。点**文件卡片** ⇒ 推入文件页（`CCFileViewer` 或 PDF 页，不再用 sheet）。点**链接** ⇒ 推入浏览器页（Q5）。边缘右滑或「‹」返回聊天。
- **同一时间只有一个页面**：在一个页面里再点开别的东西（比如步骤页里点了一个链接），**替换**当前页面，不往上叠，返回时直接回聊天。导航路径的长度永远是 0 或 1。
- 图片照旧 `fullScreenCover` 全屏，跟现在一样。
- 浏览器页顶部：导航栏左「‹」，中间网页标题，右边 ⋯（在 Safari 打开 / 拷贝链接 / 分享）。地址栏和前进后退放底部工具栏，单手够得着。
- 后台任务总览，可选：在聊天页右上角 ⋯ 菜单里加一项「后台任务」，推入一个单页。成本很低，Chris 不要就不做。
- 返回后页面就释放了，不记状态，下次点开重新加载。文件在缓存里，所以很快。

---

## 4. 状态

本节说的 tab 状态只在 Mac / iPad 上有。iPhone 一次一页，返回就释放，不记状态（§3.3）。

- **数据模型**（纯逻辑，放 `CCSidebarRules`，可以离线测）：

```
CCSidebarState（每个会话一份）
  open: Bool, fullScreen: Bool, width: Double?, selected: TabID?
  tabs: [Tab]           // 顺序就是显示顺序
  closed: [Tab]         // ⌘⇧T 用，最多 10 个
Tab { id, kind(.steps(log, sub) | .tasks | .file(attID, name, mime) | .web(url) | .launcher),
      title, lastActive: Date, view: ViewState }
ViewState               // 每种 tab 自己记，§4.1
```

- 规则（都要写测试）：去重键聚焦；没开过的新开在最后（⌥ 点原位换当前）；关当前 tab 时选中右边那个，没有右边就选左边；关掉最后一个 tab 就关 sidebar；数量超过上限时关掉最久没看的那个（当前 tab 不关），放进 closed。

### 4.1 每个 tab 自己记滚动位置

| tab | 记什么 | 怎么记 |
|---|---|---|
| 步骤 | 每个内层子助手 tab 的终端位置 ＋ 是否跟随到底部 | 现在已经按子助手分开记了（`CCStepsTabs`），搬过来时挂到 sidebar tab 的 ViewState 上，不放在 `@State` 里（切 tab 视图会被销毁） |
| 文件（网页渲染的） | 竖直滚动位置、是否看源文件、是否折行 | iOS：`webView.scrollView.contentOffset`。Mac 的 WKWebView 不公开 scrollView，要通过 `evaluateJavaScript` 读写 `window.scrollY`。但这个查看器禁了 JS：Apple 文档只说 `allowsContentJavaScript = false` 不执行「网页内容引用的」脚本（[Apple](https://developer.apple.com/documentation/webkit/wkwebpagepreferences/allowscontentjavascript)），没明说 App 自己调 `evaluateJavaScript` 行不行。**要实测（T2）**。不行的话 Mac 就退回只记「看到第几个标题」 |
| PDF | 当前页 ＋ 缩放 | `PDFView.currentPage` / `scaleFactor` |
| 浏览器 | 网址 ＋ 前进后退历史 ＋ 滚动位置 | `WKWebView.interactionState`（iOS 15 / macOS 12，「保存当前交互状态，之后恢复到另一个 web view」，[Apple](https://developer.apple.com/documentation/webkit/wkwebview/interactionstate)）。休眠或关掉再开都用它 |
| 后台任务 | 「已完成」展开了没有 | 一个布尔值 |

### 4.2 App 重启后恢复 tab（推荐恢复，第二期）

| tab | 恢复？ | 怎么恢复 |
|---|---|---|
| 文件 | ✅ | 按 att id。缓存里有就直接显示；没有就 `cc.file.get`；过期就显示「已过期」 |
| 浏览器 | ✅ | **只恢复网址**。`interactionState` 的类型是 `Any?`，文档没承诺能序列化到磁盘，所以前进后退历史重启后不保留，这一点要说清楚 |
| 步骤 | ✅ | 按日志 id。`cc.turn.steps {log}` 会先查服务端内存（最近 30 轮），没有再查 Firestore；回 `not_found` 就在 tab 里写「这一轮的步骤已经取不到了」 |
| 后台任务 / 启动页 | ✅ | 直接恢复 |
| sidebar 开关、宽度、选中的 tab | ✅ | 存本机 |

存在本机 Application Support 下的一个 JSON，每个会话一份，tab 变化后 1 秒落一次盘。**第一期只在内存里保留**（App 运行期间切会话、切 tab 都不丢），重启恢复放第二期。

### 4.3 tab 上限和内存（WKWebView 很占内存）

事实依据：WebKit 用**单独的进程**渲染和管理网页内容，这个进程可能因为任何原因被终止，终止时会回调 `webViewWebContentProcessDidTerminate`（[Apple](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate%28_:%29)）。也就是说，每个活着的网页视图都背着一个网页进程。具体每个占多少内存，这里不写数字，开工时用 Xcode Memory Gauge 实测，再调下面这几个上限。

策略（数字是初始值，实测后再调）：

1. **一个会话最多 20 个 tab**（`CCSidebarRules.maxTabs`），超了就自动关掉最久没看过的那个，当前 tab 不关（⌘⇧T 能找回；「最近关闭」最多记 10 个）。关掉的是浏览器 tab 时，它的网页视图照 ② 的逻辑先休眠，从「最近关闭」里也掉出去才彻底释放。
2. **活着的浏览器网页视图，全 App 最多 3 个**（所有会话合计）。超出的按最久没看的先**休眠**：存下网址和 `interactionState`，截一张图（`takeSnapshot`，[Apple](https://developer.apple.com/documentation/webkit/wkwebview/takesnapshot%28with:completionhandler:%29)）当占位，然后销毁 WKWebView。切回来时重建，恢复状态。
3. **文件查看器的网页视图只留当前显示的那一个**。它的 HTML 是本地拼的，重建很便宜。拼好的 HTML 字符串留在内存里，不重读文件、不重跑 marked。
4. **iOS 收到内存警告**，或者 App 进后台：除了当前显示的那个，所有网页视图都休眠。
5. **网页进程被杀**：tab 里写「页面被系统回收了」，切到这个 tab 时自动重新加载。
6. 并排 ↔ 浮层 ↔ 全屏切换时，**同一个 tab 只能有一个 WKWebView 实例**。现在的 `CCStepsInspectorHost` 是在 inspector 和浮层两个位置各画一份 `panel`（靠条件保证同一时刻只有一个）。换成自定义分栏后，三种状态要用**同一个视图节点**，只改它的 frame 和位置，不换父视图。浏览器 tab 要把 WKWebView 放进一个按 tab id 缓存的容器里，不能每次重建，否则一切换布局网页就重新加载（风险 R2）。

---

## 5. 迁移：哪些 sheet 改成 sidebar tab，哪些保留

| 现在 | 以后 | 说明 |
|---|---|---|
| 步骤详情页（Mac / iPad inspector） | **步骤 tab** | `CCStepsInspectorHost` 换成 `CCSidebarHost`（自定义分栏，§3.0），`.inspector` 不再使用。`ccOpenSteps` 环境值保留，内部改成「开 / 聚焦 tab」，入口代码不用动 |
| 步骤详情页（iPhone push） | **不变**，仍然推入单页 | `CCStepsPhoneHost` 扩成 `CCPhonePageHost`，同一个推入位置可以放步骤、文件、浏览器三种页，一次只放一个（§3.3） |
| 文件查看器 `CCFileViewer`（sheet） | Mac / iPad：**文件 tab**；iPhone：**推入单页** | 三端都不再用 sheet |
| Quick Look `.quickLookPreview`（PDF、Office、CSV） | Mac：`QLPreviewView` 放进 tab；PDF：PDFKit 放进 tab；iOS 的 Office / CSV：第一期仍然模态 Quick Look | 见 §2.3 |
| 看图（Mac sheet / iOS fullScreenCover） | Mac / iPad：图片 tab ＋「全屏」按钮；**iPhone 保留全屏** | 手机上看图，全屏、下滑关闭是标准做法；放进推入页反而多一层（Q6） |
| 聊天里的链接（系统浏览器） | **浏览器 tab**（Q5） | 在根视图挂一个 `.environment(\.openURL, OpenURLAction { … })` 拦下来。Apple 文档写明 `Text` 里的 markdown 链接也会走这个自定义 action（[Apple：OpenURLAction](https://developer.apple.com/documentation/swiftui/openurlaction)）。不是 http/https 的（`tel:`、`mailto:`、App 跳转）照旧交给系统 |
| **保留 sheet / 窗口的** | 设置、管理房间、改图标、常用短句、＋ 面板、拍照、导出 / 存储面板、诊断窗口 | 这些是「去做一件事然后回来」，不是「放在旁边看的内容」，不进 sidebar |

---

## 6. 安全

**两套网页视图的配置必须完全分开，代码里不共享任何 `WKWebViewConfiguration`。**

| | 文件查看器（现在的 `CCFileViewer`） | 浏览器 tab |
|---|---|---|
| JS | **禁**（`allowsContentJavaScript = false`，原样不动） | 开（正常上网需要） |
| 外连 | **禁**（CSP `default-src 'none'` 那一套，原样不动），点链接交给浏览器 tab 或系统 | 允许 |
| 数据存储 | `WKWebsiteDataStore.nonPersistent()`（只在内存，不落盘，[Apple](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent%28%29)） | 持久存储（登录状态能保住），**跟文件查看器隔开** |
| 能打开的协议 | 只有本地拼好的页 | 只有 `http` / `https` / `about:blank`；**`file:`、`data:`、`javascript:` 一律拦下** |
| 跟 App 的桥 | 没有 | **没有**：不加 `WKScriptMessageHandler`，不注入任何脚本，网页拿不到 App 的任何东西 |

- **html 附件永远走文件查看器**，不能「在浏览器 tab 里打开」，否则 bot 发来的 html 就能在 App 里执行脚本。真要跑交互网页，让 bot 发 CC Pages 链接，走浏览器 tab。
- **bot 发来的链接怎么提示风险**：
  1. 地址栏**永远显示真实的域名**（主域名加粗），非 https 前面显示「不安全」。
  2. 国际化域名用 punycode 显示（`xn--…`），防止形近字冒充。
  3. markdown 链接的**显示文字看起来像一个域名、实际却指向另一个域名**（比如 `[google.com](https://evil.example)`）⇒ 打开前弹一次确认，写明「实际要去：evil.example」。这个判断写成纯逻辑函数，测试覆盖。
  4. 钓鱼网站警告保持默认开启（`WKPreferences.isFraudulentWebsiteWarningEnabled`，默认 true，[Apple](https://developer.apple.com/documentation/webkit/wkpreferences/isfraudulentwebsitewarningenabled)）。
  5. 网页请求摄像头、麦克风、下载：第一期一律拒绝。
- 浏览器 tab 的 cookie 跟系统 Safari 不共享（WKWebView 本来就是这样），要用 Google 账号登录的网站，要在 tab 里重新登录一次。这是预期行为，不算 bug。

---

## 7. 分期

### 第一期（MVP）—— 约 7–9 个工作日（一个人，含测试）

| 项 | 内容 | 估 |
|---|---|---|
| 状态和规则 | `CCSidebarRules`（去重、新开 / 聚焦、关闭后选谁、上限、地址栏输入是网址还是搜索、链接文字和真实域名不一致的检测）＋ 单测 | 1 天 |
| 自定义分栏 ＋ 全屏 | `CCSidebarHost` 替换 `CCStepsInspectorHost`（不再用 `.inspector`）：分隔条拖动（不限宽、聊天最小 360、宽度存本机、读屏可调）；窄窗口先收会话列表（Q7）再变浮层；全屏 / 还原（⤢、⌘⌥M、Esc），并排、浮层、全屏三种状态共用同一个视图节点；`CCMacColumns` 的新规则 ＋ 单测 | 2 天 |
| tab 栏 ＋ 开关 | tab 栏（选中、关闭、＋、横向滚动）；聊天标题栏和 tab 栏上的开关；⌘⇧B / ⌘W / ⌃Tab / ⌘⌥T | 1 天 |
| 步骤 tab | `CCStepsPage` 搬进来，入口改成「开 / 聚焦」，滚动状态挂到 tab 上 | 0.5 天 |
| 文件 tab | `CCFileViewer` 去掉外壳搬进来；PDFKit；图片；Mac 的 `QLPreviewView`；iOS 退回模态 Quick Look；附件卡片改成开 tab | 1.5 天 |
| 浏览器 tab | WKWebView、地址栏、前进 / 后退 / 刷新 / 进度条、外部打开 / Chrome、新窗口开新 tab、协议白名单、活着的视图上限 ＋ 休眠、进程被杀后恢复 | 1.5 天 |
| 启动页 ＋ 后台任务 tab | 地址栏 ＋ 四个菜单项 ＋ 正在跑的列表；后台任务 tab 的分组列表，点一行跳到步骤 | 1 天 |
| iPhone 单页 | `CCStepsPhoneHost` 扩成 `CCPhonePageHost`：步骤 / 文件 / 浏览器三种页共用一个推入位置，一次一个、再开就替换；文件卡片从 sheet 改成推入；浏览器页的底部工具栏 | 0.5 天 |
| 链接拦截（如果 Q5 批了） | `OpenURLAction`、⌘ 点击走外部 | 0.25 天 |

**风险**

- R1 自定义分栏要自己补系统给的东西：滑入动画、读屏、iPad 上分隔条和滚动手势别打架、窗口缩放时宽度怎么跟着变。会话列表的拖把已经跑通过一遍，照抄，风险中等。
- R2 并排 ↔ 浮层 ↔ 全屏切换时 WKWebView 被重建、网页重载 → 三种状态用同一个视图节点，只改 frame（§4.3 第 6 条）。
- R3 Mac 上 ⌘W 被我们接管后，sidebar 关着时要保证还是系统的关窗口；菜单命令要按 sidebar 状态启用或禁用。
- R4 键盘焦点：浏览器地址栏、网页和聊天输入框之间，快捷键和全局热键（右 Option / 空格）会不会被网页吃掉 → 逐个过一遍。
- R5 另一个助手正在改输入框的粘贴和拖拽（`ChatInputView`、`CCAttachViews`、`CCRootView`），文件 tab 要改 `CCAttachViews` 的打开逻辑，开工前要先合并他的提交。

### 第二期 —— 约 5–6 个工作日

重启后恢复 tab（§4.2）；拖动排序；右键「关闭其他 / 关闭右侧」；⌘⇧T 和启动页的「最近关闭」；全屏时的浮动输入框胶囊；csv 表格（Mac / iPad 用 `Table`，iPhone 用自绘网格）；iOS 试嵌 `QLPreviewController`（xlsx / docx 在 tab 里显示）；启动页搜索（搜 tab、本会话文件和链接、子助手）；「本会话的链接」；PDF 页内搜索；浏览器页内查找；子助手「在新 tab 打开」。

风险：iOS 嵌 Quick Look 不在官方用法里（§2.3），可能不稳，要准备退路；拖动排序和横向滚动的手势在 iPad 上可能冲突。

### 第三期 —— 约 6–10 个工作日（**要动服务端**）

- **Side Question tab**：服务端新 RPC（基于 `--fork-session` 起一个只读 worker），App 给 tab 加独立输入框、步骤和回复。4–6 天。
- **后台任务停止按钮**：服务端新 RPC，停掉指定的子 agent 或后台命令。要先确认 Claude CLI 这一侧有没有可靠的停止手段（这一点**没查过，不确定**），1–2 天。
- 浏览器下载（`WKDownload`）和网页的权限请求，1 天。
- （可选）只读日志 tab，替代「终端」，1–2 天。
- 每加一个新接口，同步更新 `~/CloseCrab/docs/livekit-cross-end-contract.md`。

### 实测项（开工第一天做完再往下写）

- T1 自定义分隔条在 iPad 上：拖动热区 20pt 跟 tab 栏横滑、网页手势会不会冲突。
- T2 Mac 上禁了 JS 的 WKWebView 里，App 调 `evaluateJavaScript` 读写 `scrollY` 行不行。
- T3 SwiftUI `WebView` / `WebPage` 能不能覆盖 interactionState、进程被杀回调、截图；能的话浏览器 tab 改用它。
- T4 一个浏览器 tab 和一个文件 tab 各占多少内存（Memory Gauge），据此调 §4.3 的上限。

---

## 8. 待 Chris 拍板

| # | 问题 | 推荐 |
|---|---|---|
| Q1 | 右边叫 sidebar 之后，左边那个老的 `CCRoomSidebar` 要不要改名 | **改成 `CCRoomList`**。只改代码里的名字，界面上看不出变化 |
| Q2 | Mac 开关 sidebar 的快捷键 | **⌘⇧B**（跟 Antigravity 一样），再加 **⌘\\** 当别名。新建 tab 用 ⌘⌥T（⌘T 留给字幕）。全屏的 ⌘⌥M 已经按拍板定了 |
| Q3 | 点步骤图标：现在再点一次会收起，以后要不要改成只聚焦 | **改成只聚焦**。收起交给开关 / ⌘⇧B / Esc |
| Q4 | 子助手是 tab 里面一行内层 tab（现在的做法），还是每个子助手单独一个 sidebar tab（Antigravity 的做法） | **第一期保留内层 tab**，第二期加右键「在新 tab 打开」 |
| Q5 | 聊天里点链接，默认在 App 里打开吗（Mac / iPad 开 sidebar 浏览器 tab，iPhone 推入浏览器单页） | **是**。Mac 上 ⌘ 点击或右键可以走系统浏览器；非 http 链接照旧交给系统 |
| Q6 | Mac / iPad 上点图片：进 sidebar tab，还是像现在这样弹出来 | **进 sidebar tab，带一颗全屏按钮**（iPhone 已定：照旧全屏） |
| Q7 | 窗口窄、并排放不下时：sidebar 变浮层，还是先收起会话列表 | **先收会话列表，再不够才变浮层**。关掉 sidebar 后列表自动回来 |
| Q8 | （Mac / iPad）tab 是每个会话一份，还是全 App 共用一份 | **每个会话一份**（Antigravity 也是按对话分的），步骤和文件本来就属于某个 bot。浏览器 tab 也跟着会话走，简单、不会串 |
| Q9 | 后台任务停止按钮、Side Question 这两个要动服务端的，放第三期可以吗 | **可以**。第一期和第二期都不改协议 |
| Q10 | 「终端」要不要做 | **不做**。远程 shell 的安全面太大，以后最多做一个只读日志 tab |
| Q11 | 重启后恢复 tab 放第二期，第一期只在内存里保留，可以吗 | **可以**，第一期先把容器和三种内容做扎实 |
| Q12 | sidebar 全屏时，左边 60pt 的图标栏要不要也盖住 | **也盖住**，照拍板的「占满整个窗口」。代价是全屏时不能点图标栏切房间（⌘1–9 / ⌥↑↓ 照样能切，sidebar 换成那个会话的 tab）。如果想全屏时还能点着切房间，就留下图标栏 |

（已拍板、不在此表：iPhone 一次一页、sidebar 不限宽、sidebar 全屏。见文首「已拍板」。）

---

## 第一期实现备注（2026-12-14 晚）

代码：`CCSidebarRules.swift`（纯逻辑，离线测过）、`CCMacColumns.split`、`CCSidebarStore.swift`（状态 ＋ WKWebView 池）、
`CCSidebarHost.swift`（面板、tab 栏、分隔条、快捷键、启动页、后台任务）、`CCSidebarContent.swift`（文件 / 浏览器 tab、iPhone 单页）。
跟上文不一致、或者上文没写死、实现时定下来的：

| # | 上文 | 实现 | 为什么 |
|---|---|---|---|
| 1 | §2.3 iOS 的 Office / 表格：tab 里放卡片 ＋「预览」按钮 | 聊天里点 iOS 的 Office / 表格**直接弹模态 Quick Look**，不开 tab；卡片 ＋「预览」只在启动页「打开文件…」选到时出现 | 任务单原话「iOS 上的 Office 和表格文件照旧弹出来看」；少一步 |
| 2 | ~~§1 / §2.1 预览 tab「替换步骤预览 tab」~~ | 第一期做成「全会话只有一个预览位」，**12-14 22:55 已整个取消**，见下方「预览 tab 取消」 | — |
| 3 | ~~§1「在 tab 里滚动或操作过 ⇒ 固定」~~ | 同上，「固定」操作一并删了 | — |
| 4 | §1 快捷键表 Esc 只写了全屏 / 浮层 | 并排时 Esc 也收起 sidebar | 跟原来步骤页 ✕ / Esc 的行为一样（§2.1 也说「收起交给 … Esc」）；sidebar 关着时不挂 Esc，不吃掉别处的 Esc |
| 5 | §4.1 每个 tab 的滚动位置挂在 ViewState 上 | 步骤 / 后台任务 tab 切走只是藏起来（视图不销毁，终端位置都在）；文件 tab 切回来重新排版（滚动回顶）；浏览器 tab 靠网页视图池，位置都在 | 文件查看器记位置依赖 T2；PDF 页码第一期也没记 |
| 6 | §2.4 从聊天点链接 | 同一网址已开着就聚焦，否则新开 | 网页常要来回看（现在附件、步骤也都是这条规则了） |
| 7 | §1 ⌘W 仅 sidebar 开着时关 tab | Mac 用 `CommandGroup(replacing: .saveItem)` 接管「关闭」：主窗口在前台且 sidebar 开着 ⇒ 关 tab，否则 `performClose` 关窗口（设置 / 诊断窗口也是） | R3；`saveItem` 这组默认就是关闭 / 存储 / 另存 / 复原（Apple 文档） |
| 8 | — | ⌘\ 和 Esc 不进菜单，挂在窗口里的隐藏按钮上；iPad 没有我们的菜单，**全部快捷键**都挂在窗口里（外接键盘） | 一个菜单项只能挂一个键 |
| 9 | §6 ② 国际化域名显示 punycode | 地址栏显示的是 `URL.host`，没有自己再转 punycode | 没核实 Foundation 对非 ASCII 主机名怎么编码，留作风险 |
| 10 | §2.5 「打开文件 › 从本机选…」 | 选中的文件拷一份进临时目录再开（不长期持有安全作用域） | 简单；只看不发 |
| 11 | §3.3 iPhone ⋯ 菜单里「后台任务」 | 没做 | 文档写的是「可选，Chris 不要就不做」 |
| 12 | §4.3 ② 休眠截图当占位 | 做了：恢复期间垫着截图，加载完撤掉 | — |
| 13 | §3.1 全屏时 tab 栏左边给红黄绿让位 | 让 64pt（红黄绿挤紧后约 60pt，`CCMacWindowControls`）；iPad 不让 | iPad 红黄绿的位置没量过，留给真机验收 |
| 14 | T3：SwiftUI `WebView` / `WebPage` | 照推荐先用 WKWebView，T3 交给真机实测，结果回来再决定换不换 | — |

### 预览 tab 取消（2026-12-14 22:55 Chris 反馈）

Chris 原话：「你这个 tab 页面，点左边这些文件都是替换，没有新加 tab。那你做 tab 到底图啥？到底什么跟什么是可以往上叠加的？我理解每个文件点了以后，应该增加一个 tab 出来。」
当时 Mac 聊天里一条回复带 6 个文件卡片，挨个点下去 sidebar 始终只有一个斜体 tab，前一个被原位换掉 —— 预览 tab 的本意是「一路点下去不开出一长排」，
但在「对照着看几个文件」这个最常见的场景里，它让 tab 栏形同虚设。

改了什么（规则见 §1「打开规则」）：
- `CCSidebarRules.Tab` 去掉 `preview` 字段，`State.pin` 删掉，`open(…)` 去掉 `preview:` 参数、加 `replaceCurrent:`（⌥ 点）；
  没开过的一律 `append` 到最后，开过的按去重键聚焦（去重键没变：附件 att id、步骤 log id、浏览器网址）。
- tab 栏：标题不再斜体，删掉双击固定和右键「固定」，悬停提示去掉「（预览，双击固定）」；标题宽度加下限 36pt（原来只有上限 170pt）。
- 上限：`maxTabs = 20` 不变，淘汰规则从「最久没看的非固定 tab」改成「最久没看的那个，当前 tab 不关」；被淘汰的和被 ⌥ 换掉的都进「最近关闭」，⌘⇧T 找回。
  被关的浏览器 tab 照旧由 `CCSidebarStore.update` 比对前后状态：还在「最近关闭」里的休眠，掉出去的释放。
- Mac ⌥ 点附件 ＝ 原位换当前 tab：读 `NSEvent.modifierFlags`，成本很低就做了。
- 测试（`Tests/CCSidebarRulesTests.swift`）：预览替换的用例换成新规则；新增「连点 6 个不同文件 ＝ 6 个 tab」「重复点只聚焦」「超上限关最久没看的、当前不关」「⌘⇧T 找回」「⌥ 点原位换、被换的能找回」。

真机实测项 T1–T4 跟第一批安装一起派给 tommy，结果回报 jarvis。代码按推荐路线写，兜底：
- T1（iPad 分隔条 20pt 热区和横滑 / 网页手势冲突）：冲突的话把 `CCSidebarSplitHandle` 的热区改窄、或者只在 tab 栏那一段高度上响应；
- T2（禁 JS 的 WKWebView 里 `evaluateJavaScript` 读写 `scrollY`）：第一期文件 tab 没依赖它，切回来回顶部；行就加记位置，不行退回记「第几个标题」；
- T3：见上；
- T4（内存）：上限 `CCWebPoolRules.maxAlive = 3`、`CCSidebarRules.maxTabs = 20` 都是一处常数，按实测调。

## 来源

- Antigravity：[Side panel and Overview panel](https://antigravity.google/docs/side-panel)、[Commands and keyboard shortcuts cheat sheet](https://antigravity.google/docs/cheatsheet)、[Side question (/btw)](https://antigravity.google/docs/commands/btw)
- 关于换掉 `.inspector`：[HSplitView](https://developer.apple.com/documentation/swiftui/hsplitview)（只有 macOS）、[Nil Coalescing：Inspectors in SwiftUI](https://nilcoalescing.com/blog/InspectorInSwiftUI)、[Stack Overflow：Inspector Width Restoration](https://stackoverflow.com/questions/79685342/swiftui-inspector-width-restoration)、[Reddit r/SwiftUI 帖子](https://www.reddit.com/r/SwiftUI/comments/1r35cyy/i_think_apple_needs_to_fix_swiftui_inspector_api)（后两个是社区报告，未核实）
- SwiftUI：[inspector(isPresented:content:)](https://developer.apple.com/documentation/swiftui/view/inspector%28ispresented:content:%29)、[inspectorColumnWidth](https://developer.apple.com/documentation/swiftui/view/inspectorcolumnwidth%28min:ideal:max:%29)、[InspectorCommands](https://developer.apple.com/documentation/swiftui/inspectorcommands)、[Table](https://developer.apple.com/documentation/swiftui/table)、[OpenURLAction](https://developer.apple.com/documentation/swiftui/openurlaction)
- WebKit：[WebView（SwiftUI）](https://developer.apple.com/documentation/webkit/webview-swift.struct)、[WebPage](https://developer.apple.com/documentation/webkit/webpage)、[WKWebView.interactionState](https://developer.apple.com/documentation/webkit/wkwebview/interactionstate)、[webViewWebContentProcessDidTerminate](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate%28_:%29)、[takeSnapshot](https://developer.apple.com/documentation/webkit/wkwebview/takesnapshot%28with:completionhandler:%29)、[allowsContentJavaScript](https://developer.apple.com/documentation/webkit/wkwebpagepreferences/allowscontentjavascript)、[nonPersistent()](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent%28%29)、[isFraudulentWebsiteWarningEnabled](https://developer.apple.com/documentation/webkit/wkpreferences/isfraudulentwebsitewarningenabled)
- Quick Look / PDF：[QLPreviewController](https://developer.apple.com/documentation/quicklook/qlpreviewcontroller)、[QLPreviewView](https://developer.apple.com/documentation/quicklookui/qlpreviewview)、[PDFView](https://developer.apple.com/documentation/pdfkit/pdfview)
- 其他：[SFSafariViewController](https://developer.apple.com/documentation/safariservices/sfsafariviewcontroller)（文档明确「不要当子视图控制器嵌入」，所以浏览器 tab 不能用它）、[NSWorkspace.open(_:withApplicationAt:…)](https://developer.apple.com/documentation/appkit/nsworkspace/open%28_:withapplicationat:configuration:completionhandler:%29)、[App Review Guidelines 2.5.6](https://developer.apple.com/app-store/review/guidelines/)、[BrowserEngineKit](https://developer.apple.com/documentation/browserenginekit)、[HIG Layout](https://developer.apple.com/design/human-interface-guidelines/layout)
- 本仓库：`Modules/CrabChatUI/Views/CCStepsView.swift`、`Modules/CrabAppShell/Rules/CCMacColumns.swift`、`Modules/CrabAppShell/Views/CCRootView.swift`、`Modules/CrabFiles/Views/CCAttachViews.swift`、`Modules/CrabFiles/`（`CCFileViewer*.swift`）、`Modules/CrabRooms/Live/CCBotStatus.swift`、`Modules/CrabAppShell/Views/CCMacCommands.swift`；服务端 `~/CloseCrab/docs/livekit-cross-end-contract.md`、`bot-state-protocol.md`
