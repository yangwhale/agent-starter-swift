# 聊天页消息流整体设计（待拍板）

2026-12-16 晚。起因是 Chris 当天 18:29 – 18:42 连着报的三个现象：

- 18:29：切出去再回来，聊天区整块黑，半天出不来（11c3f8d 已修量字那一半，见 §2.6）；
- 18:38：「消息上屏以后先往下蹲一下、自己消失了，之后再跟着你的回复一块冒出来」；
- 18:41：iPhone 上发完一条，键盘自己收回去了。

18:42 Chris 定了方向：「不应该一点一点地 debug 和修，应该从头就把它设计好，完整地写正确。」
所以这份稿子把「聊天页消息流」当成一个模块重新设计：消息从哪来、身份是什么、怎么排、列表怎么滚、输入框怎么管焦点。
后两个现象的补丁**没有提交**（写了又撤了），统一收进下面的重写。11c3f8d 保留，在 R9 里收编。

推荐清单在 §5（R1–R14），要拍板的在 §9。

---

## 1. 一句话

**每房间一个消息仓库（`CCChatStore`），所有入口——本机发送、服务端实时推送、断线补拉、旁路数据包——都写进它，界面只读它。
每条消息从生到死只有一个 id：本机发的由本机起，服务端原样用；列表按这个 id 原地更新，从不先删再插。**

列表和输入框在这个前提下各自收紧成一套明确的规则（§4.3、§4.5），配一套能反复跑的界面回归（§7）。

---

## 2. 现状

### 2.1 一条消息现在要经过哪些地方

```
             本机                                              服务端（CloseCrab channels/livekit.py）
 ┌───────────────────────────────┐
 │ 打字（不带引用/附件）          │── lk.chat 字节流 ────────────▶ seg = cca-<流 id>（:791） → 影子 app_chat
 │   Session.send → SDK 起 UUID   │      （没有回包）                → 发给「除发送方外」的设备（:351-372）
 │   写完后本地回环一条（UUID）   │
 ├───────────────────────────────┤
 │ 打字带引用 / 带附件            │── cc.post RPC（cid）─────────▶ seg = cca-<cid>（:1117），回包 {ok,id}
 │   CCAttachSender 先记一行      │
 │   cca-<cid>（:329-333）        │
 ├───────────────────────────────┤
 │ 按住说话                       │── cc.voice 字节流（clip id）──▶ seg = ccv-<clip id>，转写回 cc.voice.transcript
 │   CCVoiceClips 本机一条 c-<id> │
 └───────────────────────────────┘
                                   ◀── lk.transcription ─────── bot 回复 ccr-<fid>（流式）、提示 ccn-、
                                                                 飞书同步 ccu-、别的设备 cca-/ccv-、文件 ccf-
                                   ◀── cc.line.atts / cc.line.quote / cc.line.react / cc.reply.meta（旁路数据包，按段 id 挂）
                                   ◀── cc.history RPC（按 seq 补拉影子行）
```

本机这边，这些东西落在**七个**地方：

| 存放处 | 装什么 | 可观察 | 文件 |
|---|---|---|---|
| `Session.messages`（LiveKit SDK） | 本次连接收到的 `lk.transcription` ＋ 本机打字的回环 | 是（ObservableObject） | SDK `Agent/Session.swift:98-99` |
| `CCChatHistory` | 本地 JSON，每房间留 200 条 | **否** | `CCChatHistory.swift:163, 198-235` |
| `CCChatSync` | 补拉（`cc.history`），并进 `CCChatHistory`，靠 `revision` 计数通知 | 计数 | `CCChatSync.swift` |
| `CCAttachSender` | 带附件 / 带引用的发件箱和发送状态 | 计数 | `CCAttachSender.swift:312-337` |
| `CCVoiceClips` | 本机录的语音 | 是 | `CCVoiceClips.swift` |
| `CCFileStore.lineAtts` / `CCQuoteBook` / `CCBotReactionBook` | 三张旁表：附件元数据、引用、bot 回点的表情 | 各自 | `CCFileStore.swift:34-59`、`CCQuoteBook.swift:24`、`CCBotReactionBook.swift:29` |
| `CCBotStatus` | 「处理中」卡片、每轮的步骤引用 | 是 | `CCBotStatus.swift` |

界面在 `ChatView.body` 里**每次重算都现拼一遍**（`ChatView.swift:47-98`）：
`Session.messages` 转成行 → 盖到 `CCChatHistory` 上 → 补上三张旁表的字段 → 滤掉本机已有语音的转写 → 跟本机语音混在一起 → 按 `date` 排序。
同时 `onChange(of: recordKey)` 又把实时行写回 `CCChatHistory`（`ChatView.swift:223`）。

### 2.2 问题一：本机打的字有两个 id

打字不带引用时走 `Session.send(text:)`。SDK 给它起一个 UUID（SDK `Session.swift:336`），本地回环那条用这个 UUID（SDK `TextMessageSender.swift:43-51`）。
服务端收到的是字节流，拿**流 id** 起段 id `cca-<流 id>`（`channels/livekit.py:791`），记进影子。两边对不上。

现在靠两处「猜」把它们对上：

- 补拉时：影子里 `source == app` 的一行，只要本地 600 秒内有一句**文字相同**的「我」说的话，就当成同一条跳过（`CCChatSyncRules.swift:24, 148-152`）；
- bot 回点表情（`<react/>`）挂在 `cca-<流 id>` 上，本机按正文前 40 个字去找自己那行（`CCBotReactionBook.swift:8`、`CCChatSync.swift` 里 `botReactionsOnMine`）。

Chris 18:38 正在连发「hi」测试——十分钟内几条同样的「hi」，按文字根本分不清谁是谁。另一台设备同时段发的同一句会被当成本机的吞掉。

带引用 / 带附件 / 按住说话三条路已经是本机起 id、服务端原样用（`cca-<cid>`、`ccv-<clip id>`），只有最常用的这条不是。

### 2.3 问题二：本机打字没有回执，也没有发送状态

`lk.chat` 是单向字节流，服务端不回包。气泡要等 `sendText` 把字写完才出现（SDK `TextMessageSender.swift:41-51`）——不是按下就出现。
写失败只设 `session.error`，气泡上看不出来；带附件那条路有「发送中转圈 / 红色感叹号重发」，打字没有。

### 2.4 问题三：三种时钟混着排

排序键是 `date`（`ChatView.swift:97`、`CCChatHistory.swift:229`）：

- 本机发的：设备时钟（SDK `Session.swift:336`、`CCAttachSender.swift:324`）；
- 实时推来的：服务端写进流头的时间戳（SDK `TranscriptionStreamReceiver.swift:157`）；
- 补拉来的：影子的 `ts`。

设备时钟跟服务端差几秒，本机一条和 bot 的回复就可能换位置；补拉进来的同一条（另一个 id）又按另一个时间插。影子本身有一个单调的 `seq`（`app_chat_shadow.py:39-40`），实时那条路拿不到。

### 2.5 问题四：列表的位置有三方在抢

`ChatView.swift:129-220`：

1. `.defaultScrollAnchor(.bottom)`——内容变高时保持离底距离；
2. `onChange(of: rows.last?.id)` 里**当场** `scrollTo(最后一行)`——那一刻新行还没被 `LazyVStack` 建出来，位置和高度是估的；
3. 整个聊天区挂着 `.ccAnimation(.default, value: rows.count)`——行数一变，上面两件事连同 LazyVStack 按估计挪内容，全都包进同一段默认动画。

再叠上发送时收键盘（§2.7）：聊天区底边跟着键盘一起往下走。18:38 的「先蹲一下、消失、跟回复一起冒出来」最可能就是这几样叠在一起：
新气泡被滚到视口外面（输入栏后面），直到下一次 `rows.last` 变——bot 回复到了——才重新滚回来。
这一点在 Linux 上验证不了，**只是根据代码推的**；§7 的回归脚本第一条就是录它。

### 2.6 问题五：行高在布局里同步量

气泡正文是 `UITextView` / `NSTextView`（`CCBubbleText.swift`），尺寸在 SwiftUI 布局时同步排版量出来。
11c3f8d 之前每个气泡自己一份缓存，探最窄还真按 1pt 排（每个字一行）：jarvis 最近 200 条全建一遍要排约 7.2 万个行片段（`Tests/CCTextMeasureBench.swift`），这是 18:29 黑屏的主要嫌疑。
11c3f8d 改成全 app 一个量字器、按「原文 ＋ 样式 ＋ 提议宽」缓存，第二次进来不再排版。
剩下的问题：列表到底建多少行、每行估多高，仍然交给 LazyVStack 自己估，我们控制不了。

### 2.7 问题六：发送时主动收键盘

iPhone / iPad 的四条发送路径最后都调 `setTyping(false)`（`ChatInputView.swift:286, 298, 309, 315`），把输入框的焦点和 UIKit 第一响应者一起撤掉。
这一行是 LiveKit 模板代码里带来的（9cf6dd1 时就有 `keyboardFocus = false`），后来加附件、加引用时照抄了。
聊天列表上也没有「往下拖收键盘」（没有 `.scrollDismissesKeyboard`）；收键盘只剩「点聊天区空白」一处（`AppView.swift:128-131`）。
Mac 的输入框（`CCMacChatLayout.swift:658-673`）发送时不撤焦点，没有这个问题。

### 2.8 问题七：没有界面级回归

工程里没有 UI 测试 target（`project.pbxproj` 里没有 XCTest）。42 个离线测试文件全是纯逻辑。
列表滚动、键盘、气泡出现消失这类问题，每次只能靠 Chris 用手机碰出来。

---

## 3. 成熟实现怎么做

四家都读了源码（版本见 §10）。结论按三个问题排，每条后面的方括号是出处。

### 3.1 本机发的消息：id 谁起、确认后怎么办

| | id 谁起 | 确认后 | 状态 | 排序 |
|---|---|---|---|---|
| Stream | **客户端**（小写 UUID）[c1] | 服务端回来的同 id 覆盖同一行，清掉本地状态 [c2] | `pendingSend / sending / sendingFailed …` 八种 [c3] | 本地先用 `max(上一条 + 0.1 s, 现在)`，确认后换服务端时间 [c4] |
| Signal | **客户端**（顺序 UUID）[c5] | 原地改收件状态 [c6] | 每个收件人一个状态，带优先级、**只进不退** [c7] | 按 SQLite 行号（插入先后），**不按时间戳** [c8] |
| Telegram | **客户端**（随机 64 位 `randomId`）[c9] | 服务端回 `randomId` 对上本地那条，**原地**把 Local id 换成 Cloud id，界面用的 `stableId` 不变 [c10] | `Unsent / Failed / Sending` 标志位 [c11] | 时间戳，本地取 `max(全局时间, 最新一条云端时间)`，确认后后面排队的整体平移 [c12] |
| exyte | 库不管，交给宿主；列表按 id 做差分：id 不变就是原地改，id 变了就是删一条插一条 [c13] | — | `sending / sent / delivered / read / error` [c14] | 宿主数组顺序 |

四家一致：**id 由客户端起、确认后原地更新，从不靠文字去猜。** exyte 那条正好说明了我们的毛病——id 一变，列表就是「删一条再插一条」。

### 3.2 列表

| | 组件 | 方向 | 新消息 | 顶上补历史 | 行高 |
|---|---|---|---|---|---|
| Stream（SwiftUI） | `ScrollView ＋ LazyVStack`，**少于 20 条换成 VStack** 防跳 [c15] | 倒置 [c16] | 没往上翻、或者是自己发的才滚到底，滚到一个零高的底部锚点 [c17]；否则出「↓ 新消息」按钮 [c18] | 倒置后老消息加在末尾，天然不跳 [c19] | 不缓存 |
| exyte（SwiftUI 包 UIKit） | `UIViewRepresentable` 包 `UITableView`，格子用 `UIHostingConfiguration` [c20] | 倒置 [c21] | 自己发完延迟 0.3 s 滚到最新 [c22] | 显式保位：记住第一条可见行的位置，重载后按差值改 `contentOffset` [c23] | 不缓存，靠自适应 |
| Signal（UIKit） | `UICollectionView` ＋ 自定义布局 [c24] | **正向** | 自己发的一律滚到底；别人的只在贴底且没在拖时滚 [c25]；否则出按钮 [c26] | 显式保位：记下可见行，更新前后同一行的 y 差经 `contentOffsetAdjustment` 补回 [c27] | **后台线程预先量、按消息 id 缓存** [c28] |
| Telegram（自研 ListView） | ASDisplayNode | 倒置 [c29] | 相邻行可见才往下推，否则可见行不动 [c30] | 「钉住一行」：记一行的 minY，其余按它的位移整体挪回 [c31] | 不缓存，在节点上 |

三家倒置，一家正向。正向的 Signal 靠的是 UIKit 的显式偏移补偿；倒置的三家靠「新的在 0 点」天然稳定。
SwiftUI 里唯一把锚定做稳的是 exyte——它干脆包了 `UITableView`。Stream 的 SwiftUI 版靠倒置，没有保位代码。

我们 12-16 从倒置换成正向，是因为倒置让长按预览、浮层坐标跟着颠倒（`docs/quote-design.md` §11）。这条理由仍然成立，所以下面不回倒置。

### 3.3 输入框

| | 发送后焦点 | 往下拖收键盘 | 输入栏 | 引用条 / 附件条出现时 |
|---|---|---|---|---|
| Stream | 保持，延迟 0.1 s 清字（不跟自动更正打架）[c32] | 列表偏移变化超过 20pt 就收 [c33] | 普通视图，高度当列表底部内边距 [c34] | 同级条件视图，文本框不重建 [c35] |
| exyte | 保持，`reset()` 只清字和附件 [c36] | 默认不收，可配置 [c37] | 普通 `VStack { 列表; 输入栏 }` [c38] | 同上 [c39] |
| Signal | 保持 [c40] | `keyboardDismissMode = .interactive` [c41] | 钉在 `keyboardLayoutGuide` 上 [c42] | 文本框固定，引用条只是隐藏 / 收起 [c43] |
| Telegram | 保持（只有「agent 对话」会收）[c44] | 没找到系统键盘的交互收起代码 | 普通节点 [c45] | 输入面板建一次复用 [c46] |

四家**发送后都不收键盘**，都不用 `inputAccessoryView`，引用条都在文本框外面另排。

一个例外值得记一笔：Telegram 跟 AI agent 的对话里，发完会收键盘，源码注释写的理由是「agent 回答很长，把屏幕让给回答」[c44]。
我们也是跟 bot 对话，但 Chris 18:41 明确要发完保持键盘（「它没有保持住」），所以按普通聊天的规矩来。

---

## 4. 新设计

### 4.1 消息模型

```swift
struct CCChatItem: Identifiable, Equatable {
    let id: String              // 唯一身份，见 4.2；一旦定下永不改
    var kind: Kind              // text / voice / attachments / notice / reply
    var side: Side              // mine / bot / system
    var text: String            // 流式回复会变长；原地改
    var atts: [CCAttachMeta]?   // 原来在 CCFileStore.lineAtts
    var quote: CCQuoteRef?      // 原来在 CCQuoteBook
    var reactions: [String]?    // 我点的；bot 回点的另一个字段
    var botReactions: [String]? // 原来在 CCBotReactionBook（按 hint 猜），现在按 id
    var voiceRef: String?
    var state: SendState        // 只对本机发的有意义，见 4.4
    var serverSeq: Int?         // 服务端影子的 seq；没确认前为 nil
    var localOrder: Int         // 本机进仓库的先后（单调），排序兜底
    var ts: Date                // 只用来显示时间，不参与排序（见 4.6）
}
```

旁表（附件、引用、表情）全部并成字段：旁路数据包到了就按 id 改这一条，不再在 `body` 里现拼。

### 4.2 身份规则（单一 id）

| 来源 | id | 谁起 | 变化 |
|---|---|---|---|
| 本机打字（含带引用、带附件） | `cca-<cid>` | **本机**，按下发送的那一刻 | 无——服务端原样用这个 id 记影子、发给别的设备、挂表情 |
| 本机按住说话 | `ccv-<clip id>` | 本机（现在就是） | 无 |
| bot 回复 | `ccr-<fid>` | 服务端 | 流式期间只改 `text` |
| 提示 / 飞书同步 / 别的设备 / 文件 | `ccn-` / `ccu-` / `cca-` / `ccv-` / `ccf-` | 服务端 | 无 |

**关键改动只有一处：本机打字不再走 `Session.send(text:)`。** 两个做法，推荐第一个：

- **R2a（推荐）：全部打字走 `cc.post`**。带引用 / 带附件已经在走，不带的也走：本机先起 cid、先上屏一条 `cca-<cid>`，再调 RPC。
  服务端 `parse_post` 本来就接受「只有字没有附件」（`channels/livekit.py:1047-1051`），同一个 cid 重发是幂等的（`_rpc_post` 文档串）。
  得到的好处：**有回包 ＝ 有回执**，打字也有「发送中 / 失败重发」。
- R2b（兜底，老服务端没有 `cc.post` 时）：仍走 `lk.chat`，但不经过 `Session.send`，直接 `sendText(text, options: StreamTextOptions(topic: "lk.chat", id: cid))`——
  SDK 2.17 的 `StreamTextOptions` 允许指定流 id（SDK `DataStream/StreamOptions.swift:36-65`），服务端拿流 id 起段 id，自然就是 `cca-<cid>`。服务端不用改。

两种做法都**不再依赖 SDK 的本地回环**：本机那条由我们自己在按下发送时写进仓库，`Session.messages` 里的回环（UUID）直接忽略。

有了单一 id，`appEchoWindow` 那套「同文 600 秒」去重和表情的 hint 匹配都可以删掉（R3）。

### 4.3 列表

两条路，推荐先走 A、用 §7 的回归把关，不过再换 B。

**A（推荐先做）：留在 SwiftUI，正向 `ScrollView ＋ LazyVStack`，位置只交给一个东西管。**

- 用 iOS 18 / macOS 15 起的 `ScrollPosition` 绑定（`.scrollPosition($pos)`）代替 `ScrollViewReader` 当场 `scrollTo`；
  `.defaultScrollAnchor(.bottom)` 的三个角色继续用——其中 `sizeChanges` 在**内容或容器**大小变化时保持离底距离 [a1]，
  这一条同时覆盖「贴底时新消息进来」「流式回复变长」「键盘弹收」「顶上补历史不跳」；
- 「贴着底」用 `onScrollGeometryChange` 算（离底 ≤ 40pt），`ScrollPosition.isPositionedByUser` 区分是不是人在翻 [a2]；
- 只有两种情况主动滚：自己发了一条而人正往上翻着（滚到底，三家都这样 [c17][c22][c25]）、跳回原消息（滚到中间，同 Stream 默认 [c47]）。
  主动滚都放在新行建好以后（下一帧），用 `scrollTo(edge: .bottom)` / `scrollTo(id:anchor:)`；
- 别人发的、人在上面翻着：不动，底部出「↓ N 条新消息」（同 Signal / Stream）；
- 撤掉整区隐式动画（R8）；新行直接出现；
- `ForEach` 的 id 就是 `CCChatItem.id`，本机发的那条从 sending 到 confirmed 一直是同一个视图。

| 事件 | 贴着底 | 往上翻着 |
|---|---|---|
| 别人的新消息 | 留在底部（锚点） | 不动，出「↓ N 条」 |
| 自己发的 | 留在底部（锚点） | 下一帧滚到底 |
| 流式回复变长 | 留在底部（锚点） | 不动 |
| 发送状态变化 / 回执到达 | 不动（行高不变，§4.4） | 不动 |
| 顶上补进历史 | — | 看到的那行不动（锚点保离底距离） |
| 键盘弹出 / 收起 | 留在底部 | 不动 |
| 跳回原消息 | 滚到中间、闪一下 | 同左 |
| 进房间 | 初始在底部（`initialOffset`） | — |

A 的弱点：没建出来的行高度由 LazyVStack 自己估，我们喂不进去；200 条里长回复多，估错时底部位置可能偏。
Stream 的做法是少于 20 条换成普通 VStack [c15]，可以照搬；我们本地最多 200 条，必要时可以全部用 VStack（11c3f8d 之后量字有缓存，200 条第一次约 400 次排版，之后为 0），换来位置完全确定——这一点要在真机上量内存和首屏时间再定。

**B（A 过不了回归时换）：包 UIKit 集合视图，照 Signal 正向 ＋ 显式保位。**

- iOS / iPadOS：`UICollectionView`，格子 `UIHostingConfiguration` 装现有 SwiftUI 气泡（exyte 的结构 [c20]，但不倒置）；
- 行高按 `CCChatItem.id ＋ 宽度` 预先量好缓存（Signal [c28]），直接回给布局，不估；
- 顶上补历史：照 Signal 的 continuity token，更新前后同一行的 y 差补进 `contentOffsetAdjustment` [c27]；
- Mac 要另写一份 `NSCollectionView` / `NSTableView`，工作量约翻倍；长按全选、表情浮条、引用跳转的坐标换算要跟着搬。

### 行高（接 11c3f8d）

- 量字器和 `CCTextFitRules` 原样保留；缓存键从「原文 ＋ 样式」扩成「`CCChatItem.id` ＋ 原文版本 ＋ 宽度」，流式回复只让最后一条失效；
- 进房间时可以在后台预量可见的最后一屏（Signal 在后台线程量 [c28]；TextKit 1 的 `NSLayoutManager` 不能跨线程共用，要每个线程一套）；
- 不论 A / B，列表定位都不触发全量测量。

### 4.4 本机消息的生命周期

```
按下发送 ──▶ sending ──cc.post 回 ok──▶ sent ──影子 seq 到了（补拉 / 回包带 seq）──▶ confirmed
              │   ▲
              │   └── 重发（同一个 cid，幂等）
              └──超时 / 回 error──▶ failed（红色感叹号，点了重发）
```

- `sending` 时气泡就在底部、正常大小；状态只体现在气泡左边的小转圈，**不影响行高**（转圈占位固定宽、跟头像同高），所以状态切换不会挪动任何东西；
- 杀进程 / 断线：发件箱落盘（`CCAttachSender` 现在就有 `saveOutbox`），重启后 `sending` 的一律转 `failed` 让人点重发，不自动重发（避免 bot 收两遍——虽然服务端按 cid 去重，跨重启的去重表不保证还在，`_CHAT_DEDUP_TTL`）；
- 按住说话同一套状态，只是「发送」是 `cc.voice` 字节流、「回执」是 `cc.voice.transcript`。

### 4.5 输入区：焦点和键盘

一个小状态机，三端共用规则，各端只是实现不同：

| 事件 | 键盘 / 焦点 |
|---|---|
| 点输入框 | 弹出 |
| **发送（回车 / 发送键）** | **保持**——清空文字，焦点不动 |
| 引用条出现 / 消失、附件托盘出现 / 消失、发送失败提示 | 保持——这些都在输入框**外面**另排，不碰输入框本身 |
| 用户往下拖聊天列表 | 跟手收起（iOS `.scrollDismissesKeyboard(.interactively)`） |
| 点聊天区空白 | 收起（现在就有，`AppView.swift:128-131`） |
| 程序里滚动（新消息贴底、跳回原消息） | 不收 |
| 点「＋」面板、点「在跑的任务」 | 收起（要弹 sheet，跟现在一样） |
| 切到语音模式 | 收起（现在就是） |

实现上：删掉发送路径上的四处 `setTyping(false)`；输入框 `CCPhoneTextView` 的视图身份保持不变（它现在只在「语音 / 打字」切换的 `if` 里，引用条、托盘都在它外面，已经满足）。
iPad 外接键盘和 Mac：发送后输入框仍是第一响应者，回车可以接着打。Mac 现状已经是这样，保持。

### 4.6 排序

一个字段一个用途：

- **顺序**：服务端确认过的按 `serverSeq`；还没确认的（本机刚发的、实时推来但还没补拉到 seq 的）排在所有已确认的之后，彼此按 `localOrder`（进仓库的先后）。
  实时推来的服务端行先按到达先后追加在末尾——这就是对方发消息的真实先后；补拉拿到 seq 以后它们的相对位置不会变（同一个服务端按同一个顺序写的影子）。
- **时间行**（「晚上 7:20」）：用 `ts` 显示，不参与排序。

这样设备时钟偏多少都不会让行换位置。极少数情况下（还没确认的几条拿到 seq 后先后跟到达顺序不一致）会有一条挪位，那也是同一个视图按 id 挪动，不是删了再插。代价：要让 `cc.post` 回包带上影子 `seq`（服务端加两个字段，可选，见 §9）；不带的话等下一次补拉拿到。

### 4.7 补拉、重连、多设备

- 补拉回来的每一行按 id **upsert**：本机已有同 id 的只补字段（`serverSeq`、截短标记、表情），没有的插到按 seq 的位置；
- 因为 id 唯一，本机发的那条补拉回来就是「同 id 补 seq」，不会再出两条，也不需要「同文 600 秒」；
- 多设备：另一台设备发的 `cca-<cid>` 通过 `lk.transcription` 到这台，id 跟它在影子里的一样，补拉时自然合并；
- 重连：`Session.messages` 不再是数据源，只是入口之一；SDK 断线重连清不清它都不影响仓库。

### 4.8 性能目标

数字要在真机上量，下面是目标不是现状：

| 场景（jarvis 最近 200 条，iPhone） | 目标 |
|---|---|
| 进房间，首屏气泡画出来 | ≤ 150 ms（第一次）/ ≤ 80 ms（量字缓存热） |
| 发送到气泡出现在底部 | 同一帧（≤ 16 ms），不等网络 |
| 新消息插入、流式回复变长 | 不掉帧（主线程单次布局 ≤ 8 ms） |
| 往上翻到顶、补拉插进 50 条 | 看到的那行纹丝不动 |

量法：§7.3 的 signpost。

---

## 5. 推荐清单

| 编号 | 内容 | 改哪 |
|---|---|---|
| R1 | 新建 `CCChatStore`（每房间一个，`@Observable`），`CCChatItem` 模型（§4.1）；`ChatView` 只读 `store.items`，不再在 `body` 里拼 | 新文件 ＋ `ChatView` |
| R2 | 本机打字一律本机起 cid、先上屏：R2a 走 `cc.post`（推荐），R2b 老服务端走 `lk.chat` 指定流 id（§4.2） | `ChatInputView`、`CCMacChatLayout`、`CCAttachSender` |
| R3 | 删「同文 600 秒」去重和表情 hint 匹配，改按 id | `CCChatSyncRules`、`CCBotReactionBook`、`CCReactionRules` |
| R4 | 三张旁表并进 `CCChatItem` 字段，旁路数据包按 id 改 | `CCFileStore`、`CCQuoteBook`、`CCBotReactionBook` |
| R5 | 发送状态机（§4.4）覆盖打字、引用、附件、语音四条路；状态变化不改行高 | `CCAttachSender` 收编进 store |
| R6 | 排序改成 `serverSeq` ＋ `localOrder`，`ts` 只显示（§4.6） | store |
| R7 | 列表（§4.3） | `ChatView` |
| R8 | 撤掉整区 `rows.count` 隐式动画；新行出现不做位移动画 | `ChatView` |
| R9 | 行高：11c3f8d 的全局量字缓存收编进 store（按 id ＋ 宽度存结果），列表定位不触发全量测量 | `CCBubbleText`、store |
| R10 | 输入区状态机（§4.5）：发送不收键盘、拖列表收、点空白收 | `ChatInputView`、`ChatView` |
| R11 | 本地存储迁移：老 JSON 读进 store；老记录里的 UUID 打字行保留原 id 不动（它们已经确认过，只是没 seq） | `CCChatHistory` → store 持久化 |
| R12 | 界面回归：加 UI 测试 target ＋ 假服务端（§7） | 新 target |
| R13 | 性能埋点：进房间首屏、发送到上屏、单次布局（signpost） | store、`ChatView` |
| R14 | 服务端小改（可选）：`cc.post` 回包带 `seq` / `ts` | CloseCrab `channels/livekit.py`（由 jarvis 改） |

---

## 6. 迁移计划

每一步单独可交付、单独可回退，每一步都过一遍 §7 的回归。

| 步 | 做什么 | 怎么验 | 回退 |
|---|---|---|---|
| 1 | R12 先行：UI 测试 target ＋ 假服务端 ＋ 现状录屏。**先把 18:38 / 18:41 两个现象在测试里稳定复现出来** | 回归里「连发三条」「发送后键盘」两条在旧代码上失败 | 不涉及产品代码 |
| 2 | R1 ＋ R4 ＋ R11：store 建起来，所有入口写进去，`ChatView` 改读 store；行为不变（排序、列表先照旧） | 离线测试：入口归并、upsert、旁表并字段、老 JSON 迁移；回归全过 | 一个开关切回老 `rows` |
| 3 | R2 ＋ R3 ＋ R5：打字本机起 cid、走 `cc.post`；删猜测去重；发送状态机 | 离线：同文连发不合并、补拉同 id 不重复、失败重发幂等；回归「连发三条 hi」 | 老服务端自动走 R2b |
| 4 | R6 ＋ R7 ＋ R8 ＋ R9：排序和列表 | 回归：贴底、补拉保持位置、跳回原消息、流式变长、200 条进房间时间 | 列表实现独立，可单独回退 |
| 5 | R10：输入区 | 回归：连发三条键盘全程不收、拖列表收、点空白收；iPad 外接键盘、Mac | 小改，直接回退 |
| 6 | R13 ＋ R14 | 埋点数字对表 §4.8 | — |

工作量估计（含离线测试和设计稿里的回归脚本，不含 tommy 真机时间）：

| 步 | 估计 |
|---|---|
| 1 | 1 天（target、假服务端、6–8 条脚本） |
| 2 | 1.5 天 |
| 3 | 1 天 |
| 4 | 1 天（A）；换 B 则 3–4 天 |
| 5 | 0.5 天 |
| 6 | 0.5 天 |
| 合计 | **约 5.5 天（A）/ 8–9 天（B）**，每步一个提交、一轮 tommy 回归 |

### 风险

- **R2a 改变了最常用那条路的服务端入口**（`lk.chat` → `cc.post`）。服务端两条路最后都交给 BotCore，但影子、表情挂载、`_publish_to_other_devices` 是两份代码；要在服务端测试里确认两条路的副作用一致；
- **老记录**：迁移前存下的本机打字行是 UUID id，补拉回来的同一条是 `cca-<流 id>`。迁移时保留一次性的「同文 600 秒」规则只处理迁移前的老行，迁移后新发的不再用；
- 列表方案如果选了换 UIKit 集合视图（§4.3 的 B），长按全选、表情浮条、引用跳转这些 12-15 / 12-16 刚做的交互要跟着搬；
- 真机才能验的东西多：每一步都要 tommy 一轮。

---

## 7. 测试策略

### 7.1 纯逻辑（docker，`swift:6.2-noble`）

store 写成「事件进、状态出」的纯逻辑（不依赖 SwiftUI / LiveKit），放 `VoiceAgent/CloseCrab/`，跟现有 42 个离线测试同一套跑法：

- 入口归并：同一个 id 从实时、补拉、旁路三个方向以任意顺序到达，结果相同（交换律测试，枚举全排列）；
- 本机发送：连发 N 条同样的字，得到 N 条、顺序不变；回执乱序到达不改顺序；失败重发同 cid；
- 排序：设备时钟偏 ±1 小时，顺序不变；
- 迁移：老 JSON（含 UUID 行）读进来不丢、不重；
- 量字缓存：沿用 `CCTextFitRulesTests` ＋ `CCTextMeasureBench`。

### 7.2 界面回归（Mac 上 XCUITest，tommy 跑）

加 `VoiceAgentUITests` target，App 带启动参数 `-ccUITestFixture <脚本名>` 时不连 LiveKit，store 由一个**假服务端**按脚本喂事件（回执延迟、流式回复、补拉、旁路包都可配）。这样回归不依赖网络和 bot，可以反复跑。

固定脚本（每条都录屏 ＋ 断言）：

1. **连发三条「hi」**：每条按下后同一帧出现在底部；之后只会被新消息往上推，任何时刻都不离开视口（断言：最后一条的 frame 一直在可见区）；回执晚 2 秒到，位置不动；
2. **发送后键盘**：iPhone 连发三条，键盘全程不收（断言：输入框一直 `hasKeyboardFocus`）；往下拖列表收起；点空白收起；
3. **带引用发送**、**带附件发送**、**按住说话**：同 1；
4. **流式回复**：贴底时跟着长；往上翻了以后不把人拽下去；
5. **补拉插到顶部**：翻到顶触发补拉 50 条，当前看到的那条位置不变（断言 frame 差 ≤ 1pt）；
6. **跳回原消息**：点引用块，原消息滚到视口中间并闪一下；
7. **进出房间 / 切设置 / 退后台**：回来时在底部、首屏有气泡（18:29 那个）；
8. **重启 App**：sending 的变 failed，点重发成功。

XCUITest 在 iPhone 模拟器上跑 1–7，Mac 上跑 1、3–8；iPad 模拟器跑 2（外接键盘用 `XCUIElement.typeText` 模拟回车）。
模拟器跑不了的（公司受管控的 Mac 上模拟器可能被拦）退回**固定手动脚本 ＋ 录屏**，步骤跟上面一一对应。

### 7.3 性能

store 和 `ChatView` 打 `os_signpost`：进房间到首屏、发送到上屏、每次量字。XCUITest 里用 `XCTOSSignpostMetric` 断言 §4.8 的目标（首次跑先记基线）。

---

## 8. 保留什么、重写什么

| 保留 | 重写 / 删除 |
|---|---|
| 气泡视图（`CCBubbleText`、长按全选、表情浮条、引用块） | `ChatView.rows` 的现拼逻辑 |
| 11c3f8d 的量字器与 `CCTextFitRules` | `CCChatSyncRules.appEchoWindow` 去重（只留给迁移前老行） |
| `CCChatSyncRules` 的 RPC 入参 / 回包解析 / seq 推进 | `CCChatSyncRules.lines(from:)` 的跳过规则（改按 id upsert） |
| `CCAttachSender` 的上传、补传、发件箱落盘 | `CCAttachSender` 自己记聊天行（改写进 store） |
| `CCVoiceClips` 录音与播放 | 三张旁表单独存（并进 item 字段） |
| 输入框 `CCPhoneTextView`、Mac `CCMacComposer` | 发送路径上的 `setTyping(false)` |
| | `Session.send(text:)` 和 SDK 回环在聊天里的用途 |

---

## 9. 要 Chris 拍板

1. **打字改走 `cc.post`（R2a）还是继续 `lk.chat` 但指定流 id（R2b）。** 推荐 R2a：多一个回执、打字也有发送中 / 失败重发，跟附件、引用同一条路。
2. **列表实现**（§4.3）：推荐先做 A（留在 SwiftUI、正向、`ScrollPosition` ＋ 底部锚点，§4.3），用回归脚本 1 / 5 / 7 把关；过不了再换 B（包 UIKit 集合视图，照 Signal），B 的 Mac 端要另写一份，第 4 步工作量从 1 天变成 3–4 天。
3. **服务端小改 R14**（`cc.post` 回包带 `seq` / `ts`）：不做也能用，只是本机发的那条要等下一次补拉才拿到 seq。推荐做，服务端两行。
4. **新消息出现要不要动画**：推荐不要（R8，跟微信 / iMessage 一样直接出现）。
5. **UI 测试 target**（R12）：要加一个新 target 和测试专用的启动参数。推荐加。
6. **重启后没发出去的消息**：推荐转「失败、点了重发」，不自动重发。

---

## 10. 出处

读的版本：exyte/Chat `a1191692`，GetStream/stream-chat-swiftui `0ee4ebfd`，GetStream/stream-chat-swift `5693c103`，signalapp/Signal-iOS `6303e7f2`，TelegramMessenger/Telegram-iOS `4334a025`。路径从各仓库根算起。

- [a1] Apple `ScrollAnchorRole`：`sizeChanges`「how a scroll view should adjust its content offset when the scroll view's content or container size changes」，iOS 18 / macOS 15 起。https://developer.apple.com/documentation/swiftui/scrollanchorrole
- [a2] Apple `ScrollPosition`：`scrollTo(edge:)`、`scrollTo(id:anchor:)`、`isPositionedByUser`。https://developer.apple.com/documentation/swiftui/scrollposition
- [c1] stream-chat-swift `Sources/StreamChat/Database/DTOs/MessageDTO.swift:785-786`；`Utils/UniqueId.swift:9`
- [c2] stream-chat-swift `Repositories/MessageRepository.swift:149-165`；`MessageDTO.swift:1019, 1837-1840`
- [c3] stream-chat-swift `Models/ChatMessage.swift:787-811`（`LocalMessageState`）
- [c4] stream-chat-swift `MessageDTO.swift:173-182, 788-797`（`defaultSortingKey = locallyCreatedAt ?? createdAt`）
- [c5] Signal-iOS `SignalServiceKit/Messages/Interactions/TSInteraction.m:84`
- [c6] Signal-iOS `TSOutgoingMessage.swift:118-135`
- [c7] Signal-iOS `TSOutgoingMessageRecipientState.swift:193-256`
- [c8] Signal-iOS `TSInteraction.swift:33-54`；`InteractionFinder.swift:316, 431, 497`
- [c9] Telegram-iOS `submodules/TelegramCore/Sources/SyncCore/SyncCore_Namespaces.swift:6-7`；`PendingMessages/EnqueueMessage.swift:1044-1056`
- [c10] Telegram-iOS `TelegramCore/Sources/State/ApplyUpdateMessage.swift:176-185, 435-450`；`Postbox/Sources/MessageHistoryTable.swift:2106-2110`
- [c11] Telegram-iOS `Postbox/Sources/Message.swift:487-491`
- [c12] Telegram-iOS `Message.swift:151-157`；`EnqueueMessage.swift:1011-1016`；`ApplyUpdateMessage.swift:239`
- [c13] exyte `Sources/ExyteChat/Views/UIList+OperationsSplit.swift:57-90`；`Views/UIList.swift:433`
- [c14] exyte `Sources/ExyteChat/Model/Message.swift:12-17`
- [c15] stream-chat-swiftui `Sources/StreamChatSwiftUI/ChatMessageList/MessageListView.swift:199-235, 621-639`
- [c16] stream-chat-swiftui `ChatChannel/Utils/ChatChannelHelpers.swift:7-19`（`FlippedUpsideDown`）
- [c17] stream-chat-swiftui `ChatChannel/ChatChannelViewModel.swift:341-343, 549-555`；`MessageListView.swift:402-418, 615-619`
- [c18] stream-chat-swiftui `MessageListView.swift:441-453, 801-827`
- [c19] stream-chat-swiftui `ChatChannelViewModel.swift:647-663`
- [c20] exyte `Views/UIList.swift:11, 49-51, 659, 669`
- [c21] exyte `Views/UIList.swift:57, 661`
- [c22] exyte `Views/ChatView.swift:408-419`
- [c23] exyte `Views/UIList.swift:235-260`；`Views/UIList+Queue.swift:144-146`
- [c24] Signal-iOS `Signal/ConversationView/ConversationViewLayout.swift:79`
- [c25] Signal-iOS `ConversationViewController+CVC.swift:480-531`
- [c26] Signal-iOS `ConversationViewController+UIScrollView.swift:44-85`
- [c27] Signal-iOS `ConversationViewLayout.swift:805-958, 992-1018`；`ConversationViewController+CVC.swift:546-548, 584-588`
- [c28] Signal-iOS `Signal/ConversationView/Loading/CVLoader.swift:55, 274-290, 572-599`
- [c29] Telegram-iOS `submodules/TelegramUI/Sources/ChatHistoryListNode.swift:1240-1242`
- [c30] Telegram-iOS `submodules/Display/Source/ListViewIntermediateState.swift:595-618`
- [c31] Telegram-iOS `PreparedChatHistoryViewTransition.swift:152-156`；`ListViewIntermediateState.swift:454-474`；`Display/Source/ListView.swift:3312-3330`
- [c32] stream-chat-swiftui `ChatComposer/MessageComposerViewModel.swift:521-575, 1236-1255`
- [c33] stream-chat-swiftui `MessageListView.swift:387-390`；`MessageListConfig.swift:22`（`resignsFirstResponderOnScrollDown`）
- [c34] stream-chat-swiftui `ChatChannel/ChatChannelView.swift:146-148, 196-215`
- [c35] stream-chat-swiftui `ChatComposer/MessageComposerView.swift:650-661, 681-688`
- [c36] exyte `Views/InputView/InputViewModel.swift:51-69`
- [c37] exyte `Views/ChatCustomizationParameters.swift:21`；`Views/UIList.swift:65`
- [c38] exyte `Views/ChatView.swift:133-146`
- [c39] exyte `Views/InputView/InputView.swift:51-56, 100-120`；`InputView+AttachmentPreviews.swift:12-25`
- [c40] Signal-iOS `ConversationViewController+ConversationInputToolbarDelegate.swift:31-56, 86-197`；`ConversationInputToolbar.swift:1707-1726`
- [c41] Signal-iOS `Signal/ConversationView/ConversationViewController.swift:263`
- [c42] Signal-iOS `ConversationViewController+BottomBar.swift:250-261`
- [c43] Signal-iOS `ConversationInputToolbar.swift:393, 762-768, 1981-2026`
- [c44] Telegram-iOS `submodules/TelegramUI/Sources/ChatControllerNode.swift:5546, 5954-5983`
- [c45] Telegram-iOS `ChatControllerNode.swift:2199-2201, 2742`
- [c46] Telegram-iOS `ChatControllerNode.swift:1211, 2297-2311`；`ChatInterfaceStateInputPanels.swift:480-483`
- [c47] stream-chat-swiftui `MessageListView.swift:415-434`；`MessageListConfig.swift:27`

本仓库与服务端：

- LiveKit Swift SDK 2.17.0（`client-sdk-swift` `f07831a`）：`Sources/LiveKit/Agent/Session.swift:98-99, 335-346`；`Agent/Chat/Send/TextMessageSender.swift:41-51`；`Agent/Chat/Receive/TranscriptionStreamReceiver.swift:152-157`；`DataStream/StreamOptions.swift:36-65`
- CloseCrab `closecrab/channels/livekit.py`：`:351-372`（`_publish_to_other_devices` 不回给发送方）、`:755-797`（`lk.chat` → `cca-<流 id>`）、`:1030-1075`（`cc.post` 解析与幂等）；`closecrab/voice/app_chat_shadow.py:39-40`（seq 单调）
