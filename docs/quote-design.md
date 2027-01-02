# CloseCrab App · 引用设计（照微信）

> 设计稿，只写文档、没改代码 · 2026-12-15 · 给 Chris 审，审完才动手
> HTML 版（带线框图）：https://cc.higcp.com/pages/app-quote-design-20261215-231031.html
> 任务原话（Chris 12-15 23:06 HKT，附微信截图）：「你看一下这个引用功能怎么做，这个非常好用。比如你发的某一句话，或者某一个文件，我就引用它，然后说『这个很好，再把这个怎么怎么样一下』。这就是引用该有的作用。」

## 一句话

**第一期**：四端（iPhone / iPad / Mac / 另一台设备补拉）都能长按或右键一条消息点「引用」。能引一整条，也能先选一段字再引。引用的对象可以是 bot 回复、自己说的话（打字和语音转写）、文件、图片。输入框旁边出现一条灰色引用条，可以 × 掉。发出去后，气泡下面挂一块灰色引用，点了跳回原消息。bot 收到的格式跟飞书引用回复一样：`[引用消息 …]` 加 `> ` 引用块，后面才是正文。引用文件或图片时，服务端把那个文件的绝对路径一起交给 bot，bot 能直接 Read。

协议上**没有新 RPC**，只在三处加东西：

- 现有的 `cc.post` 多一个可缺字段 `quote`
- 影子行多一个可缺字段 `quote`
- 新增一个数据包 `cc.line.quote`，加一个参与者属性 `cc.caps`，老服务端靠它降级

---

## 0. 现状调研（读代码得来的，App 7806e00 / CloseCrab a4a8e06）

### 0.1 飞书 channel 怎么处理引用回复（`closecrab/channels/feishu.py`）

| 环节 | 现在怎么做 | 代码 |
|---|---|---|
| 认出是引用 | 飞书消息事件带 `parent_id`，指向被引用的那条 | 3965–3979 |
| 拿原文 | `_fetch_quoted_message_text(parent_id)` 调 `GetMessage`：`text` 取原文；`post` 把每段文字拍平；bot 卡片（`interactive`）取标题加前 3 段，**截 500 字**；`image` / `file` / `audio` / `media` 只给一句「[引用了一个 image 消息]」。失败返回空串，退回只发正文 | 1270–1353 |
| 拼给 bot | `[引用消息]\n> 第一行\n> 第二行\n\n正文`。**文字和富文本不截断**，**不写是谁说的** | 3972–3974 |
| 同步到 App | `raw_content` 是**拼完引用块之后**的 `content`（3991 行），所以飞书里的引用回复在 App 上是一个绿气泡，里面原样露着 `[引用消息]` 和一串 `> ` | 3991, 4253 |

两个顺手发现（都不在本设计里改，列出来供参考）：

1. **飞书里引用 + 急停词或命令不生效**。急停词判断用 `_extract_stop_and_rest(raw_content)`，要求整段以停车词开头；命令判断取 `raw_content` 的第一个词（4011、4038 行）。引用的时候 `raw_content` 以 `[引用消息]` 开头，所以引用一条消息再打「停」或 `/restart`，都不会被认出来。App 这边要避开同一个坑（§3.2 末尾）。
2. **飞书引用图片或文件时，bot 拿不到文件本身**，只有一句「[引用了一个 file 消息]」。App 这边要做到能拿到（§3.3）。

### 0.2 App 发消息的三条路

| 路 | 用在哪 | 有没有回执 | 段 id |
|---|---|---|---|
| `lk.chat` 文本流（`session.send(text:)`） | 聊天框只有字、没附件时；锁屏快捷回复；手表 | **没有** | App 本地是 SDK 起的 UUID，服务端影子记 `cca-<字节流 id>`。**两边对不上**，补拉时按「source=app ＋ 同文字」去重（`CCChatSyncRules`，`livekit.py:584-587` 注释） |
| `cc.post` RPC | 托盘里有附件时（`CCAttachSender`） | 有（`{ok, id:"cca-<cid>"}`） | `cca-<cid>`，**四端一致** |
| `cc.voice` 字节流 | 按住说话 | 转写回执 `cc.voice.transcript` | `ccv-<clip id>`，四端一致 |

**`cc.post` 本来就接受只有字、没有附件**：`parse_post` 只在 text 和 atts 都空时拒（`livekit.py:830`）。所以带引用的消息走 `cc.post` 不用新开 RPC。字典里多出来的键，老服务端直接忽略，不报错。这一点决定了 §6 的降级办法。

### 0.3 App 的气泡和菜单

- 文字气泡（bot 回复、自己的话、提示行）都是 SwiftUI `Text` ＋ `.textSelection(.enabled)`（`ChatView.swift` 379 / 403 / 436 / 442 / 499 行）。**没有自定义长按菜单**，长按出来的是系统的「拷贝 / 共享」。
- **iOS 上 SwiftUI `Text` 选不了局部**：长按只能拷整段，拖不出选区（`ChatView.swift:650` 注释，12-14 实测）。**Mac 能拖选局部**，但 SwiftUI 不把选区告诉 App。
  ⇒「选中一段再引用」在 iOS 上**必须换系统文本控件**：`UITextView`，用 iOS 16 起的 `textView(_:editMenuForTextIn:suggestedActions:)` 往编辑菜单里加一项「引用」。Mac 上是 `NSTextView`，用 `textView(_:menu:for:at:)` 加菜单项。
- 语音气泡：iOS 整个气泡是按钮，长按出「拷贝」（拷转写）；Mac 播放那一行右键「拷贝」，转写可以拖选（`CCVoiceBubbleBody`，`ChatView.swift:644-700`）。
- 图片和文件气泡已经有右键或长按菜单 `CCAttachMenu`：分享、存储为、拷贝图片、在 Finder 中显示等（`CCAttachViews.swift:266 / 380`）。
- 本地聊天记录**每个房间只留最近 200 行**（`CCChatHistory.keep = 200`）。服务端影子留 30 天、最多 2000 行（`app_chat_shadow.KEEP_DAYS / KEEP_MAX`）。⇒「原消息不在本地」会经常发生，要好好处理（§4.3）。
- 聊天列表已经是 `ScrollViewReader`，`proxy.scrollTo(id)` 可以直接拿来跳回原消息（`ChatView.swift:123`）。

### 0.4 每种消息有没有稳定的 id

| 消息 | 段 id | 四端是否一致 | 能引用的内容 |
|---|---|---|---|
| bot 回复 | `ccr-<fid>` | ✅ | 正文（markdown 原文） |
| 别的通道那轮没念的回复 | `ccm-…` | ✅ | 正文 |
| 自己在飞书说的 | `ccu-…` | ✅ | 正文 |
| 自己打的字（`lk.chat`） | 本机 UUID ↔ 别的设备 `cca-<字节流 id>` | ❌ | 正文 |
| 自己发的带附件 / 带引用的消息（`cc.post`） | `cca-<cid>` | ✅ | 说明文字、每个附件 |
| 自己的语音 | `ccv-<clip id>` | ✅ | 转写 |
| bot 发的文件 / 图片 | `ccf-…` ＋ 每个附件一个 att id | ✅ | 每个附件 |
| 提示行（inbox 等） | `ccn-…` | ✅ | 正文 |
| 「用时 · 步数」 | `cct-…`（本机生成） | — | **不能引用** |

---

## 1. 入口

### 1.1 各端怎么点出「引用」

| 端 | 整条引用 | 选一段再引用 |
|---|---|---|
| iPhone / iPad（手指） | 长按气泡 → 菜单：**拷贝 · 引用 · 选择文字**（文件和图片是 **引用** ＋ 原来那几项） | 长按菜单点「选择文字」→ 弹出一页，整条消息放在 `UITextView` 里，默认全选、拖两端调范围 → 选区上方的系统编辑菜单里点 **引用**（也有拷贝） |
| iPad（触控板 / 鼠标） | 右键（双指点）＝ 同一个菜单（SwiftUI `.contextMenu` 本来就接副键点击） | 同上 |
| Mac | 右键 → 菜单：**拷贝 · 引用**（文件和图片同 iOS） | ① 推荐：先在气泡里拖选，右键菜单多出一项 **引用选中的文字**（做法要实测，见 T1 / T2）；② 兜底：右键「选择文字…」弹一个 `NSTextView` 小窗，跟 iOS 一样选完点「引用」 |

**为什么 iOS 第一期不在气泡里直接选**（微信是长按以后在气泡里出现选区和两个拖柄）：要做到这样，**所有文字气泡**都得从 SwiftUI `Text` 换成 `UITextView`。牵扯的东西很多：markdown 渲染要改成 `NSAttributedString`，`LazyVStack` 里要自己算高度，滚动性能、深色模式和字号都要重测。「选择文字」页只是一个独立的新页，不碰现有气泡，一天能做完，而且能做到同样的事。气泡里直接选放第二期，Chris 想要就做（拍板第 3 条）。

### 1.2 什么能引用、引用时显示什么

| 被引用的 | 能引吗 | 引用条和气泡上显示 | 交给服务端的 |
|---|---|---|---|
| bot 回复（整条） | ✅ | `Jarvis：` ＋ 正文去掉 markdown 符号，两行截断 | id、`kind:text`、文本（App 截 1500 字，服务端按 id 用影子里的全文） |
| bot 回复（选中的一段） | ✅ | `Jarvis：` ＋ 选中的那段 | id、`kind:text`、`part:true`、选中的文本 |
| 自己的文字 | ✅ | `我：` ＋ 正文 | 同上 |
| 自己的语音 | ✅（引转写） | `我：[语音] ` ＋ 转写 | `kind:voice`、转写；转写失败或者是「没听到声音」这种占位的，**菜单里不出「引用」** |
| 文件（bot 发的 / 自己发的） | ✅ | `Jarvis：📄 report.md`（右边附文件大小） | `kind:file`、att id、文件名 |
| 图片 | ✅ | `我：[图片]` ＋ 右边 32pt 小缩略图（本地有缓存才画） | `kind:image`、att id |
| 一条消息里有 3 张图 | 引**单张**（每张本来就是一个气泡） | 同上 | 那一张的 att id |
| 附件消息的说明文字 | ✅ | 跟文字一样 | 那行的 id ＋ 说明文字 |
| 提示行（inbox 发来的指令等） | ✅ | `提示：` ＋ 正文 | `kind:text` |
| 带引用的消息 | ✅，**只引它的正文，不套娃** | 同文字 | 同文字 |
| 「用时 · 步数」、处理中卡片、失败没发出去的 | ❌ | — | — |

**发送者名字**：bot 一侧用会话标题上显示的 bot 名，「我」一侧固定写「我」（跟微信里看自己的消息一样），提示行写「提示」。

---

## 2. 输入框上的引用条

```
iPhone（照微信：条在输入框下面）                Mac（条在输入框里、文字区上方）
┌───────────────────────────────────┐        ┌──────────────────────────────────────────┐
│ [🎤] [ 这个很好，再把表格加一列…  ] [＋]│        │ ┃ Jarvis：方案 B 的显存估算是 92 GB，… ✕ │ ← 灰底、左边一条竖线
│ ┌───────────────────────────────┐ │        │                                          │
│ │ Jarvis：方案 B 的显存估算是… ✕ │ │        │ 这个很好，再把表格加一列…                  │
│ └───────────────────────────────┘ │        │ 😊 📎 🖼  🎤                       [发送] │
└───────────────────────────────────┘        └──────────────────────────────────────────┘
```

- **样式**：灰底圆角（跟附件托盘同一个底色），一行字 `发送者：内容`，超出一行就截断加「…」。文件显示图标加文件名，图片右边带小缩略图。右边一个 ✕。
- **位置**：iPhone 和 iPad 竖屏照微信放在**输入框下面**（Chris 原话）。Mac 和 iPad 宽屏的输入框是一个大框（`CCMacChatLayout` 的 composer），条放在**框里、文字区上面**。理由：Mac 输入框底下一排是工具按钮，条放在下面会跟按钮挤在一起（拍板第 4 条）。
- **点引用条本身**：跳到原消息（跟点气泡下的引用一样）。
- **取消**：点 ✕，或者 Mac 上输入框是空的时候按 Esc。
- **一次几条**：**一条**。再点别的「引用」，就**替换**掉现在这条（微信也是这样）。
- **切会话**：引用条**跟着会话走**（存在 `CCRoomSlot` 上，跟草稿字同一个位置）。切出去再切回来，引用条还在。不会带到别的会话里去。App 重启后不保留（第一期只放在内存里）。
- **跟附件同时用**：可以。托盘里的附件、输入的字、引用条，三样作为**一条**消息发出去（走 `cc.post`）。
- **跟按住说话同时用**：引用条挂着的时候按住说话，这段语音就**带着这条引用**发出去（§3.4）。Chris 说「这个很好，再把这个怎么样一下」，多半是用嘴说的，所以放进第一期（拍板第 5 条）。
- **发送成功**后引用条消失；**发送失败**就保留，重发时照样带着。

---

## 3. 发出去的格式

### 3.1 App → 服务端：`cc.post` 加可缺字段 `quote`

```json
{
  "cid": "5f0c…",
  "text": "这个很好，再把表格加一列显存",
  "atts": [],
  "quote": {
    "v": 1,
    "id": "ccr-1a27375d56c",
    "from": "bot",
    "name": "Jarvis",
    "kind": "text",
    "part": false,
    "text": "方案 B 的显存估算是 92 GB，……"
  }
}
```

| 键 | 必填 | 说明 |
|---|---|---|
| `v` | ✅ | 恒为 1 |
| `id` | ✅ | 被引用那行的段 id（`ccr-` / `cca-` / `ccv-` / `ccu-` / `ccm-` / `ccf-` / `ccn-`）。自己打的 `lk.chat` 那种，本机只有 UUID，就照填，服务端在影子里查不到，退回用 `text` |
| `from` | ✅ | `bot` / `me` / `notice` |
| `name` | ✅ | 显示名（≤ 40 字），只用于显示，服务端不信任它 |
| `kind` | ✅ | `text` / `voice` / `image` / `file` |
| `part` | — | `true` ＝ 选中的一段。缺了当 `false` |
| `text` | `text` / `voice` 必填 | 选中的一段或整条原文，**App 端截到 1500 字**（超出取前 1100 加 `…` 加后 400） |
| `att` | `image` / `file` 必填 | `{"id","kind","name"}`，id 满足 `REF_RE` |

**为什么用新字段，不把引用包进正文**：

1. 服务端要能按 id 找到全文和文件路径，正文里的字是拆不准的。
2. 影子和别的设备要画成一块结构化的引用，而不是一串 `> `。
3. 正文的 2000 字上限只算用户自己的话，不让引用把它挤掉。

**RPC 大小**：请求 ≤ 15 KiB。最坏情况：正文 2000 字 ＋ 引用 1500 字，按全中文每字 3 字节算，约 10.5 KB，加上 JSON 外壳也放得下。这就是 App 端截 1500 字的原因。整条引用时，交给 bot 的全文由服务端从影子里取（影子每行最多 10K 字），不受这个限制。

**带引用的纯文字消息也走 `cc.post`**（不走 `lk.chat`）：有回执，id 四端一致（`cca-<cid>`），失败了能显示红色感叹号重发。

### 3.2 服务端 → bot（worker）：跟飞书同一个前缀格式

```
[channel: text]
[当前时间: 2026-12-15 23:20 HKT]
[from: CloseCrab App]
[引用消息 · 你的回复]
> 方案 B 的显存估算是 92 GB，
> 其中 KV cache 占 31 GB ……

这个很好，再把表格加一列显存
```

- **头三行不变**（`_chat_content` / `_post_content`）。引用块紧接在 `[from: …]` 后面、正文前面。顺序跟飞书一样：来源头、`[引用消息]`、`> ` 块、空一行、正文。附件行（`[Attached …]`）照旧跟在正文后面。
- **标题行**在飞书的 `[引用消息]` 后面加 ` · 谁的什么`，告诉 bot 引的是谁说的。飞书现在不写这一项，所以 bot 有时分不清引的是它自己的话还是主人的话：

  | 被引用的 | 标题行 |
  |---|---|
  | bot 回复，整条 / 一段 | `[引用消息 · 你的回复]` / `[引用消息 · 你的回复中的一段]` |
  | 自己的文字 / 语音 | `[引用消息 · 我说的]` / `[引用消息 · 我说的（语音转写）]` |
  | 提示行 | `[引用消息 · 提示]` |
  | bot 发的文件 / 图片 | `[引用消息 · 你发的文件]` / `[引用消息 · 你发的图片]` |
  | 自己发的文件 / 图片 | `[引用消息 · 我发的文件]` / `[引用消息 · 我发的图片]` |

  这里的「你」「我」站在主人的角度，跟 bot 平时读到的用户消息口吻一致。**飞书要不要也补上这一段**，见拍板第 7 条（改动很小：`GetMessage` 返回的消息里有发送者类型，要实测确认）。
- **引用文字从哪来**：
  1. `part=false`，并且影子里能按 `id` 找到这一行：用**影子里的原文**（服务端为准，不怕 App 截过）。
  2. 其他情况：用 App 给的 `text`。
  3. 被引用的是 bot 回复：去掉情感标签（同 `lk.transcription` 的处理），markdown 原样保留。
- **截断规则**（交给 bot 之前）：
  - ≤ 2000 字：原样。
  - \> 2000 字：保留**前 1500 字**和**后 400 字**，中间换成一行 `> ……（中间省略 N 字）……`。
  - 每行前面加 `> `。空行也加（写成 `>`），保证整块不断。
  - 理由：2000 跟用户正文上限一样。bot 回复的结论常写在最后，所以尾巴要留。整条 bot 回复多半还在 bot 自己的上下文里，截掉中间风险很小。飞书现在对文字不截断，对卡片截 500 字，两边都偏极端。
- **急停词和命令**：服务端判断急停词和命令时**只看用户自己的正文**，不看引用块。不要把飞书那个坑（§0.1 发现 1）带过来。实现上，引用块在 `_post_content` 里拼，急停判断在拼之前做。

### 3.3 引用文件或图片：bot 要拿到文件本身

```
[from: CloseCrab App]
[引用消息 · 你发的文件]
[Attached file: report.md (saved at /…/app-files/<房间>/<att id>/report.md)]

第三节再展开一下，加个对比表
```

- 服务端用 `app_files.find_meta(att.id)` 找到元数据，再用 `attached_line(meta)` 生成 `[Attached image|file: 名 (saved at 绝对路径)]`。**跟附件上行逐字一样**，所有 worker 现在就认识这种写法，bot 用 Read 打开就行。音视频文件、并且后端不吃原生音视频时，`[NOTE …]` 也照加。
- 这一行**不加 `> `**，保持跟普通附件行完全一样，免得 worker 的习惯被打乱。
- **文件已经被清理**（附件仓库 30 天且 ≤ 5 GiB）：写成 `[引用消息 · 你发的文件 report.md（服务端已清理，内容拿不到了）]`。正文照发。App 那边气泡照常显示，点开文件会提示「已过期」（`cc.file.get` 现在就会回 `expired`）。
- 路径**只进交给 bot 的那份内容**。影子、`lk.transcription`、飞书回显里都只有文件名（附件那套 `scrub_markers` 兜底照样生效）。

### 3.4 按住说话带引用

- `cc.voice` 字节流的 attributes 里加一个键 `cc.quote`，值是 §3.1 那个 `quote` 对象的 JSON 字符串（同样截 1500 字）。字节流头跟着数据包走，按 15 KiB 算，1500 字大约 4.5 KB，放得下，**要实测**（T4）。
- 服务端转写成功后，跟 §3.2 一样拼进去：`[from: CloseCrab App · 按住说话]` 后面接引用块，再接转写。转写失败或者没人声，就跟现在一样不交给 bot，引用也一起作废。App 那边引用条保留，方便重说一遍。

### 3.5 服务端合成这一条以后还做什么

| 去哪 | 内容 |
|---|---|
| BotCore（`submit_from_channel`） | §3.2 的 content；`metadata["quote"]` 放结构化的引用（以后别的通道要用） |
| 影子 | 这一行 `cca-<cid>`（或 `ccv-<clip>`）加字段 `quote`（§4.4） |
| 别的 App 设备 | 先发数据包 `cc.line.quote {id, quote}`，再发 `lk.transcription`（只有正文）。跟 `cc.line.atts`、`cc.reply.meta` 同一个套路：App 的 SDK 读不到 `lk.transcription` 的 attributes，只能另发一包 |
| 飞书私聊回显 | `📱 CloseCrab：这个很好，再把表格加一列显存`，下一行写 `「引用 Jarvis：方案 B 的显存估算是 92 GB，…」`（引用截 60 字）。飞书没法给一条不是从飞书发出的消息挂原生的引用，只能用文字 |

---

## 4. 显示

### 4.1 气泡下面挂引用（照微信）

```
                       ┌──────────────────────────┐
                       │ 这个很好，再把表格加一列显存 │ ← 绿气泡（正文）
                       └──────────────────────────┘
                  ┌───────────────────────────────┐
                  │ Jarvis：方案 B 的显存估算是 92… │ ← 灰底小块，跟气泡同侧对齐，两行截断，字号小 2 号
                  └───────────────────────────────┘
```

- 引用块是**单独一块**，放在气泡**下面**，跟气泡右对齐（我发的）或左对齐（bot 一侧暂时不会出现引用）。宽度不超过气泡的上限（`bubbleLimit`）。
- 文件：`📄 report.md · 120 KB`。图片：`[图片]` 加 32pt 缩略图。语音：`[语音] 转写前两行`。
- 引用块**不能选中文字**，只能点。长按引用块和长按气泡出同一个菜单。
- 发送中、发送失败：引用块跟着气泡一起显示，失败的红色感叹号照旧挂在气泡左边。

### 4.2 点引用跳回原消息

1. 先在当前列表里按 `id` 找；找到了就 `scrollTo(id, anchor: .center)`，原气泡**闪一下底色**（1.2 秒淡出）。
2. 按 id 找不到，并且 `from=me, kind=text`（自己打的 `lk.chat` 那种，id 对不上）：在本地同一侧的行里找**正文包含引用文字前 40 字**的那一行，找到了照样跳过去。
3. 都找不到：见 4.3。
- 引的是文件或图片：点引用块**直接打开那个文件或图片**（走现有的 `CCFileViewer` / `CCAttachViewer`，Mac 和 iPad 打开在 sidebar tab 里），不用先跳回去。长按引用块有「定位到原消息」。这样更顺手，因为引用文件本来就是想再看一眼那个文件（拍板第 8 条）。

### 4.3 原消息不在本地

本地每个房间只留 200 行，所以这种情况常见。

- **第一期**：弹一个小页，标题写「原消息 · Jarvis · 12-15 22:41」，下面放引用里带着的文字（整条引用时是截过的那份），注明「原消息不在本机记录里」。文件和图片照常能打开（按 att id 去服务端取，30 天内都在）。
- **第二期**：小页里加一个「从服务端加载完整原文」，用新 RPC `cc.line.get {id}`，从影子取那一行（影子在内存里留 2000 行、30 天）。再往后才考虑「加载更早的聊天记录并跳过去」，这要动本地 200 行上限和列表分页，单独排期。

### 4.4 补拉历史（`cc.history`）时引用要能恢复：影子加字段

影子行加可缺字段 `quote`：

```json
"quote": {"id":"ccr-1a27375d56c","from":"bot","name":"Jarvis","kind":"text","part":false,
          "text":"方案 B 的显存估算是 92 GB，…（≤ 200 字）","att":{"id":"…","kind":"file","name":"report.md"}}
```

- **只存预览**：`text` 截 200 字。显示只要两行，跳回原文靠 id。`cc.history` 回包有 15 KiB 预算，单行越小，一次能补拉的行越多。
- 白名单跟 `atts` 一样（`_clean_quote`）：只留 `id / from / name / kind / part / text / att{id,kind,name}`。**服务器路径一律不进**。
- `CCChatHistory.Line` 加 `var quote: CCQuoteRef? = nil`。老数据没有这个键，照样能读（跟 `atts` 一样）。
- 本机发出的那条 `cca-<cid>` 发送时就带着 `quote` 记进本地。补拉回来是同一个 id，按现有规则合并，不会重复画。

---

## 5. 跨端

| 场景 | 结果 |
|---|---|
| Mac 发了一条带引用的 | 手机在线时：收到 `cc.line.quote`，再收到 `lk.transcription`，画成带引用的气泡。不在线：回来用 `cc.history` 补，行上带着 `quote` |
| 两包先后乱了 | `lk.transcription` 先到，就先画没有引用的气泡；`cc.line.quote` 到了再补上（同 `cc.line.atts` 的合并规则）|
| 手机上点那条引用跳回 | `ccr-` / `ccv-` / `cca-<cid>` / `ccf-` 四端一致，按 id 直接跳；引的是 Mac 上用 `lk.chat` 打的字，就走 4.2 第 2 步的文字匹配 |
| 飞书那边 | 一行回显：`📱 CloseCrab：正文`，下一行 `「引用 Jarvis：…」`（§3.5）|
| 飞书里引用回复，同步到 App | **第一期不变**（绿气泡里露着 `[引用消息]` 和 `> `）。但 App 加一个纯函数：认出正文开头的 `[引用消息…]\n> …\n\n`，拆成引用块加正文来画。老数据和 §6 的降级消息也一起受益。**第二期**服务端在镜像时直接带上结构化的 `quote`（`id` 为空，点了只弹 4.3 的小页）|

---

## 6. 兼容和降级

| 组合 | 会怎样 | 正文丢不丢 |
|---|---|---|
| 新 App ＋ **老服务端** | 老服务端的 `cc.post` 会**悄悄忽略** `quote`，bot 看不到引用，就会答非所问。所以新 App **发之前先看 bot 参与者属性 `cc.caps`** 里有没有 `quote`。没有的话，App 自己把引用**折进正文**，用飞书的格式：`[引用消息 · 你的回复]\n> …\n\n正文`，正文和引用加起来还得 ≤ 2000 字，引用先截。然后照旧走 `lk.chat`（没附件）或 `cc.post`（有附件）。bot 照样看得到引用，别的设备用 §5 那个纯函数画成引用块 | 不丢 |
| 新 App，`cc.post` 报 1400（方法没注册，很老的服务端） | 同上，折进正文走 `lk.chat` | 不丢 |
| **老 App** ＋ 新服务端（收） | 老 App 不认 `cc.line.quote`（没有这个 topic 的处理器，直接丢），也不读影子的 `quote`，只画正文 | 不丢（只是看不到引用块）|
| 老 App 发 | 老 App 没有引用功能 | — |
| 老 App 看飞书引用 | 跟今天一样 | — |

- `cc.caps`：bot 的 `<房间>-speaker` 写的参与者属性，值是 JSON 数组，例如 `["quote"]`。LiveKit 通道挂上时写一次（跟 `cc.status` 同一个时机）。以后再加能力也往这里放，App 就不用靠「试一下看报不报错」来猜服务端支持什么。
- 影子行的 `text` 只放**正文**，不把引用拼进去。正文永远完整；引用丢了只是少一块显示，不会让正文里混进 `>`。

---

## 7. 工作量和分期

### 第一期（MVP）—— App 约 6–7 个工作日 ＋ 服务端约 2–2.5 个工作日（一个人，含测试）

| 块 | 端 | 天 |
|---|---|---|
| `CCQuoteRules` 纯逻辑：从行、附件、选区生成引用；截断；显示用的预览；解析 `[引用消息…]` 前缀；跳回时怎么找原消息。附离线测试 | App | 1 |
| 各种气泡加长按 / 右键菜单（文字、语音、图片、文件、提示行），替掉系统那份「拷贝」，拷贝的内容照 `CCCopyRules` | App | 0.5–1 |
| 「选择文字」页：iOS 用 `UITextView`，Mac 用 `NSTextView`，加「引用」菜单项 | App | 1 |
| 引用条：iPhone 和 Mac 两种放法，跟着会话走，✕ 和 Esc | App | 0.5 |
| 发送：纯文字带引用改走 `cc.post`、跟托盘合并、`cc.voice` attributes、读 `cc.caps` 和降级 | App | 1 |
| 气泡下挂引用、跳回加闪烁、原消息不在时的小页、点文件直接打开 | App | 1 |
| 同步：`cc.line.quote`、影子 `quote`、`Line.quote` | App | 0.5 |
| 真机实测 T1–T4、回归 | App | 0.5–1 |
| `parse_post` 和 `cc.voice` 收 `quote`；按 id 查影子取全文、查附件仓库取路径；拼 §3.2 的格式和截断；急停判断只看正文 | 服务端 | 1 |
| 影子 `quote` 字段（白名单、Firestore、`since`）；`cc.line.quote` 数据包；飞书回显那一行；`cc.caps`；单测；登记到跨端契约表（`cc.post` 一行、§2 属性表、§3 数据包表、§5 影子字段） | 服务端 | 1–1.5 |

### 第二期 —— 约 5–7 个工作日

- 微信那样**在气泡里直接选一段**：iOS 文字气泡换成 `UITextView`，Mac 换成 `NSTextView`（3–4 天，要回归气泡渲染和滚动性能）。
- `cc.line.get {id}`：原消息不在本地时从服务端加载完整原文（1 天）。
- 飞书引用回复同步到 App 时带上结构化的 `quote`；飞书引用的标题行补上「谁的」，跟 App 一致（0.5–1 天，服务端）。
- 纯文字消息（不带引用的）也全部改走 `cc.post`，`lk.chat` 只留给锁屏快捷回复和手表。这样自己打的字 id 也四端一致，4.2 第 2 步的文字匹配就用不上了（1 天）。
- 引用条在 App 重启后恢复（0.5 天）。

### 第三期（看需要）

- 一次引用多条（微信不支持，暂时不做）。
- bot 回复时反过来引用主人的某句话（要新标签，例如 `<quote ref=…>`，还要改 prompt）。
- 飞书原生引用：App 发的消息在飞书里挂成真正的引用回复。要服务端记 `ccr-<fid>` 和飞书卡片 message_id 的对照表。

### 实测项（开工第一天做完再往下写）

| # | 测什么 | 不行的话 |
|---|---|---|
| T1 | Mac 上同一个 `Text` 同时挂 `.textSelection(.enabled)` 和 `.contextMenu`：拖选还能不能用，右键出的是谁的菜单 | 右键菜单只出我们的，拖选保留；⌘C 照样走系统的 |
| T2 | Mac 上拖选以后，「引用选中的文字」能不能拿到选区：发 `copy:` 给第一响应者，读剪贴板，再把剪贴板原样恢复 | Mac 也只用「选择文字…」小窗 |
| T3 | iOS 气泡加 `.contextMenu` 以后，长按的预览和动画在长回复上是否正常（预览可能被裁） | 用 `.contextMenu(menuItems:preview:)` 给一个截短的预览 |
| T4 | `cc.voice` 字节流 attributes 带 4.5 KB 的 JSON，Python 端能不能完整收到 | 语音带引用时 App 只送 id ＋ 200 字，服务端按 id 去影子取全文 |

---

## 8. 推荐（逐条拍板）

| # | 推荐 | 理由 |
|---|---|---|
| R1 | **长按（iOS）和右键（Mac）菜单加「引用」**，跟「拷贝」并列；iOS 另加「选择文字」 | 照微信；现在文字气泡没有自己的菜单，借这次一起补上 |
| R2 | **能引用 bot 回复、自己的文字和语音、文件、图片、提示行**；「用时 · 步数」和没发出去的不能引 | 覆盖 Chris 说的「某一句话或某一个文件」；不能引的那几样没有可引的内容 |
| R3 | **第一期选一段靠「选择文字」页；在气泡里直接选放第二期** | SwiftUI `Text` 在 iOS 上选不了局部；把所有气泡换成 `UITextView` 要 3–4 天，还要回归渲染和滚动；独立一页一天就能做完，功能一样 |
| R4 | **引用条：iPhone 放输入框下面（照微信），Mac 放输入框里、文字上方** | Chris 原话是「输入框下面」；Mac 输入框底下一排是工具按钮，放下面会挤 |
| R5 | **一次只引一条，再点就替换；条跟着会话走，切回来还在；重启不保留** | 微信也只能一条；跟草稿字的行为一致 |
| R6 | **按住说话也能带引用**（第一期） | 「这个很好，再改一下」多半是用嘴说的；服务端只多读一个 attribute |
| R7 | **引用走 `cc.post` 的新字段 `quote`，不包进正文**；带引用的纯文字也走 `cc.post` | 服务端能按 id 取全文和文件路径；id 四端一致；有回执能重发；不用新 RPC |
| R8 | **交给 bot 用飞书的 `[引用消息]` ＋ `> ` 格式，标题行加「 · 你的回复 / 我说的 / 你发的文件」** | 所有 worker 已经认识飞书这套；加上「谁说的」，bot 就分得清引的是谁的话 |
| R9 | **截断：≤ 2000 字原样；超了保留前 1500 字和后 400 字，中间写省略了多少字**；整条引用以影子里的原文为准 | 跟正文上限一致；结论常在末尾；不受 App 端截断和 RPC 大小的影响 |
| R10 | **引用文件或图片时，把 `[Attached …(saved at 绝对路径)]` 一起交给 bot**，过期了明说 | bot 能直接 Read，这正是飞书现在做不到的那一半 |
| R11 | **急停词和命令只看用户自己的正文** | 不把飞书「引用后急停失效」的坑带过来 |
| R12 | **气泡下面挂一块灰色引用；点了跳回原消息并闪一下；引的是文件或图片就直接打开** | 照微信；引用文件多半就是想再看一眼那个文件 |
| R13 | **原消息不在本地：第一期弹小页显示带过来的文字，第二期加 `cc.line.get`** | 本地只留 200 行，这种情况常见；第一期先保证「点了有反应」 |
| R14 | **影子行加 `quote`（只存 200 字预览、不存路径），实时用数据包 `cc.line.quote`** | 补拉能恢复；跟 `atts` 的做法一样；不挤 `cc.history` 的 15 KiB 预算 |
| R15 | **服务端写属性 `cc.caps`，新 App 据此决定是否把引用折进正文** | 老服务端会悄悄丢掉不认识的字段，不探测的话 bot 就会答非所问；折进正文以后正文和引用都不丢 |
| R16 | **飞书那边显示一行文字「「引用 Jarvis：…」」**，原生引用放第三期 | App 的消息不是飞书消息，挂不了原生引用 |

## 9. 需要 Chris 拍板的分歧点

1. **R3**：第一期就要在气泡里直接选（跟微信一模一样，多 3–4 天），还是先用「选择文字」页？**推荐先用「选择文字」页。**
2. **R4**：Mac 上引用条放输入框里面的上方，还是也放在下面？**推荐放上方。**
3. **R6**：按住说话带引用进不进第一期（约多 0.5 天）？**推荐进。**
4. **R8**：标题行加「 · 你的回复」这一段，是 App 先加、飞书第二期跟上，还是两边第一期就一起改？**推荐 App 先加，飞书第二期。** 飞书那边要先实测 `GetMessage` 能不能拿到发送者类型。
5. **R9**：截断阈值 2000 字（前 1500 ＋ 后 400）合不合适？飞书现在文字是不截断的。
6. **R12**：点「引用了一个文件」的引用块，是直接打开文件，还是跟文字一样先跳回原消息？**推荐直接打开**，长按菜单里有「定位到原消息」。

## 10. 12-16 返工：对照标准做法

95ba2eb 装到 Mac 和 iPad 上以后，Chris 12-16 10:53 反馈了三个问题：
- Mac 右键弹不出「引用」；
- iPad 长按时字上下颠倒，预览被压成细长一条；
- 引用条太长太占地方，格式也不对。

这次先查了各家 IM 怎么做，再照着返工。服务端协议没动。

### 10.1 各家怎么做（公开资料，2026-12-16 查）

| | 入口 | 输入框的引用条 | 发出后的引用块 | 点引用 |
|---|---|---|---|---|
| 微信 iOS | 长按 → 「引用」，和「复制」同在一个菜单[1]；2025-08 起可以先选一段再引用[2] | **在输入框下面**[1]，「谁：内容」一行，× 在右边（这条只有低可信度出处[3]，以 Chris 给的截图为准） | **气泡下面的灰色小块**[1] | 点了定位到原文[2] |
| 微信 Mac | 右键 →「引用」[4]；4.1.0 起可以引用一部分文字[5] | 未找到出处 | 4.1.8 改过样式，报道没写细节[6] | 未找到出处 |
| iMessage | 长按 → Reply，或者右滑气泡[7]；Mac 上 Control-点按 → Reply[8] | 未找到出处 | 进入 inline reply 线程视图[7] | — |
| Telegram iOS | 长按 / 选一段 → Reply / Quote[9] | 在输入框**上面**：标题 1 行 + 正文 1 行 + 关闭键[10] | 在气泡**里面**的顶部：左边一根竖线，名字 1 行 + 正文 1 行；正文字号是 14/17，比气泡正文小一档[11] | 跳到原消息，带动画[9] |
| Signal iOS | 长按 → Reply | 在输入框上面；× 是 24pt 的胶囊按钮[12][13] | 左边 4pt 竖线；作者 1 行，正文 **2 行**（有缩略图时只 1 行）[14] | — |
| WhatsApp | 右滑，或者长按 → Reply[15] | 未找到出处 | 在回复的上面[16] | — |
| 飞书 | 鼠标悬停 → 「回复」；选中一段文字后右键 →「回复」[17] | 退出回复的按钮在输入框左上角[17] | 局部回复时，所选文字显示在回复内容的顶部[17] | 打开右侧的详情页[17] |
| Slack | 悬停 → Reply in thread。这是线程回复，Slack **没有引用功能**[18][19] | — | — | — |
| Discord | 悬停 / 右键 / 长按 → Reply[20] | 有一个「是否 @ 对方」的开关[20] | 未找到出处 | — |

各家的颜色值、微信菜单里「引用」排第几，**都没找到公开出处**。

**长按预览为什么倒、怎么修**：
- 聊天列表是倒置的：`ChatView` 里的 `upsideDown()` 先转 180°，再左右镜像。系统默认的 context menu 预览就从这层变换里截图，所以截出来的字是倒的，尺寸也不对。网上有人报过同样的问题[21][22][23]。
- 修法有两种：
  - 不倒置列表，改用 `defaultScrollAnchor(.bottom)`[24][25]。Apple 工程师在 Ask Apple 里明确说过不推荐旋转 scroll view，在 macOS 上翻转还会让 CPU 占满[26]。
  - 用 `.contextMenu(menuItems:preview:)` 给一个自定义预览[27]。

**Mac 右键为什么被抢**：加了 `.textSelection(.enabled)` 以后，右键事件被底层的文字视图吃掉，SwiftUI 的 `.contextMenu` 收不到[28]（这个 SO 答案未被采纳，所以要实测）。另外 HIG 也说，同一个元素不要既给 context menu 又给 edit menu[29]。

### 10.2 这次的决定

| 问题 | 根因（读代码确认） | 修法 |
|---|---|---|
| ① Mac 右键没有「引用」 | 气泡里的 `Text` 同时挂了 `.textSelection(.enabled)` 和 `.contextMenu`，右键被系统的文字菜单拿走了（T1 实锤） | 整个气泡上盖一层**只接右键**的 AppKit 视图（`CCRightClickMenu`）：<br>• `hitTest` 只在右键 / Control-点按时认领，左键、拖选、悬停都穿透给下面的文字，所以拖选和 ⌘C 照旧能用；<br>• 右键弹我们自己的 `NSMenu`：拷贝 · 引用 · 选择文字…<br>这一层盖在整个气泡上（不只是正文），所以右键点在气泡里任何地方都一样。 |
| ② iPad 长按时字颠倒、预览变形 | 列表是倒置的，系统预览从倒置层里截图。Chris 的实拍里只有正文倒了、播放键那行没倒，因为菜单只挂在正文 `Text` 上；正文的尺寸提议在预览容器里不一样，所以被挤成细长一条 | 所有气泡（文字、提示行、附件说明、语音、引用块、图片、文件）都改用 `.contextMenu(menuItems:preview:)`，预览**另画一份正向的**（`CCMessagePreview` / `CCAttachMenuPreview`）：<br>• 宽度上限取气泡上限和 360pt 里小的那个；<br>• 长回复截到 300 字、最多 12 行，末尾加「…」（`CCQuoteRules.menuPreview`，截在 `**` 中间时把落单的记号去掉）；<br>• 菜单改挂整个气泡，照微信和 iMessage 的做法：长按整条消息。 |
| ③ 引用条是一个巨大的灰块 | `CCQuoteBar` 左边那根竖线是 `RoundedRectangle`，只设了宽度。Shape 在高度上是提议多少就占多少，iPad 横屏时输入栏被提议了很高的高度，竖线就把整条撑到屏幕的三分之一，字被居中挂在中间 | 照微信重画：<br>• 去掉竖线（微信的引用条本来也没有）；<br>• 整条加 `fixedSize(vertical)`，高度只由那一行字决定（约 28pt）；<br>• 「谁：内容」单行，末尾省略号；<br>• × 在右边，点击区 24pt；图片带 20pt 缩略图；<br>• 宽度可以横跨整个聊天区（Chris 说宽度这样可以）。 |
| ④ 引用块太长 | 原来是两行，字号小 2 号，宽度跟着气泡上限走，宽屏上很宽 | 仍是气泡下面的灰色小块（照微信）。最多 2 行加省略号（取 Signal 的 2 行；Telegram 是 1 行），字号小 3 号（Telegram 的比例是 14/17），最宽 320pt。显示文字先截到 120 字再交给排版（`CCQuoteRules.preview`），不再把几千字的回复整段交给 `Text` |

**没改的**：
- 菜单顺序仍是「拷贝 · 引用 · 选择文字」，照微信「复制」在先。「引用」该放第几项，没找到出处。
- Mac 的引用条仍放在输入框里、文字上方（原来的拍板第 2 条）。
- 文件引用的点击行为不变：直接打开文件，长按可以「定位到原消息」。
- 服务端和协议一行没动。

**为什么没有这次就把列表倒置改掉**：列表倒置是上游模板（Redesign #20）留下来的。改成 `defaultScrollAnchor(.bottom)` 会动到所有滚动行为，包括新消息贴底、流式变长、跳回原消息、「处理中」卡片的位置。这些在 Linux 上编不了、测不了。这次先用自定义预览把能看到的问题修掉，**根治留作下一步**，等真机上把滚动行为逐项验过再换。

**留着的风险**：
- `CCRightClickMenu` 靠 `NSApp.currentEvent` 的类型来决定认不认领事件，这个做法要在真机上验：右键能不能弹出菜单；拖选、悬停、播放键会不会被它挡住。
- 如果不行，退路是 Slack / 飞书那种「鼠标悬停时出一个小按钮条，里面放引用」。

### 10.3 表情回应（第一期设想，只出设计，不写代码）

Chris 12-16 10:55 顺带问的。

**各家怎么做**：

| | 入口 | 显示在哪 | 聚合 | 撤回 | 一人几个 |
|---|---|---|---|---|---|
| 飞书 | 鼠标悬停出点赞按钮，停一下展开 14 个常用表情[30] | 消息下方[30] | 表情后面列名字，人多时写「+N 人」[30] | 再点一下自己那个表情；撤回不通知别人[30] | 未找到出处 |
| Slack | 悬停点 Add reaction；手机长按，菜单**顶上一排常用表情**[31] | 未找到出处 | 悬停或长按能看到谁加的[31] | 自己加的高亮成蓝色，再点一下去掉[31] | 未找到出处 |
| Google Chat | 手机上双击发 👍，长按出最近用过的表情[32][33] | 未找到出处 | API 按表情计数（`emojiReactionSummaries`）[34] | 社区回答说点一下就撤回（非官方）[35] | — |
| iMessage Tapback | 双击或长按气泡；iOS 18 起可以用任意 emoji[36][37] | 多个叠成一摞[36] | 点那一摞看谁回了什么[36] | 再点一下同一个[36] | **1 个**[36] |
| Telegram | 双击发快捷反应，长按出更多[38] | 消息下方[39] | 每种表情一个计数[39] | 未找到出处 | Premium 用户最多 3 个[39][40] |
| WhatsApp | 长按 / 悬停[41] | 消息下方[41] | 点开看全部[41] | 点自己那个撤回[41] | **1 个**[41] |

**App 第一期怎么做（建议）**：
- **入口**：
  - iOS 长按菜单的顶上加一排 6 个常用表情（👍 ❤️ 😂 👌 ❓ 🤔），照 Slack 手机版 / iMessage。SwiftUI 的 `.contextMenu` 没有放表情排的位置，所以这一排要自己画在预览的上方（放在 `preview` 里），或者改用 UIKit 的 `UIContextMenuInteraction`。
  - Mac 鼠标悬停时出一个小按钮，照飞书 / Slack；右键菜单里也加一项「回应…」。
- **显示**：照飞书，在气泡下方放小胶囊「👍 1」。只有自己一个人在用，所以不列名字，只显示表情。规则照飞书：一人可以给多个不同表情，再点一下撤回。
- **只给 bot 回复用**：跟飞书 bot 的安全边界一致——飞书那边只响应用户给 bot 消息加的表情（`feishu.py` `_handle_reaction_async`）。

**服务端要加什么**（这次**不改**，只列出来）：
1. 新 RPC `cc.react`，请求体 `{id: 段 id, emoji, on: true/false}`；
2. 新数据包 `cc.line.react`，转发给同一房间的其他设备；
3. 影子行加一个可缺字段 `reactions: {emoji: ts}`，`cc.history` 补拉时带上，让新设备也能看到。旧的 App 不认这个字段，会直接忽略。
4. `cc.caps` 加 `react`，App 据此决定显不显示入口。

**bot 要不要知道**：飞书那边已经有一套现成的语义，`_REACTION_TO_TEXT` 把 👍 / 👌 / ❌ / ❓ / 🤔 翻译成「[系统通知] 用户给你上一条回复加了 … 反应」，作为一次输入交给 bot。但这样每点一个表情都会**开一轮 bot**。建议：
- 默认只记录、只同步，**不触发 bot**；
- ❌ / ❓ / 🤔 这种明确表达意图的表情可以复用飞书那段文字去触发 bot。这一条要 Chris 拍板。

**工作量估计**（一个人，含测试）：
- App 约 3–4 个工作日：表情排、胶囊、同步、补拉；
- 服务端约 1–1.5 个工作日：RPC、数据包、影子字段、caps，复用飞书的文字映射；
- 如果长按表情排要改走 UIKit 的 `UIContextMenuInteraction`，另加 1–2 天。

### 10.4 出处（§10）

1. https://jingyan.baidu.com/article/a3aad71abf06ddf0fb0096b5.html
2. https://it.ithome.com/archiver/876/091.htm
3. https://kuku.baidu.com/landing/tscp_doc/03139adba7d9736554da5bd6d88fb6d7 （内容农场，低可信度）
4. https://cloud.tencent.com/developer/news/470129
5. https://weixin.qq.com/updates/mac/410
6. https://news.qq.com/rain/a/20260306A08EC800
7. https://support.apple.com/guide/iphone/send-and-reply-to-messages-iph82fb73ba3/ios
8. https://support.apple.com/guide/messages/send-messages-icht35827/mac
9. https://telegram.org/blog/reply-revolution
10. https://github.com/TelegramMessenger/Telegram-iOS/blob/master/submodules/TelegramUI/Components/Chat/ReplyAccessoryPanelNode/Sources/ReplyAccessoryPanelNode.swift
11. https://github.com/TelegramMessenger/Telegram-iOS/blob/master/submodules/TelegramUI/Components/Chat/ChatMessageReplyInfoNode/Sources/ChatMessageReplyInfoNode.swift
12. https://github.com/signalapp/Signal-iOS/blob/main/Signal/ConversationView/ConversationInputToolbar.swift
13. https://github.com/signalapp/Signal-iOS/blob/main/Signal/ConversationView/ConversationInputToolbar+QuotedReplyPreview.swift
14. https://github.com/signalapp/Signal-iOS/blob/main/Signal/ConversationView/CellViews/CVQuotedMessageView.swift
15. https://faq.whatsapp.com/3240283752856917
16. https://www.wired.com/story/whats-app-best-feature-quote-reply-obsessions
17. https://www.feishu.cn/hc/zh-CN/articles/360024608614
18. https://slack.com/help/articles/115000769927-Use-threads-to-organize-discussions
19. https://zapier.com/blog/slack-quote-message-in-reply
20. https://support.discord.com/hc/en-us/articles/360057382374-Replies-FAQ
21. https://stackoverflow.com/questions/75213143/reverse-scrollview-bug-in-ios-15-contextmenu
22. https://stackoverflow.com/questions/61726424/swiftui-chat-app-the-woes-of-reversed-list-and-context-menu
23. https://stackoverflow.com/questions/65118408/swiftui-contextmenu-flipping-bug
24. https://developer.apple.com/documentation/swiftui/view/defaultscrollanchor(_:)
25. https://nilcoalescing.com/blog/ModernSwiftUIAPIsForProgrammaticScrolling
26. https://fatbobman.com/en/posts/swiftui-of-ask-apple-2022-2
27. https://developer.apple.com/documentation/swiftui/view/contextmenu(menuitems:preview:)
28. https://stackoverflow.com/questions/74649146/custom-edit-menu-for-selectable-text-in-macos-swiftui
29. https://developer.apple.com/design/human-interface-guidelines/context-menus
30. https://www.feishu.cn/hc/zh-CN/articles/360024757093
31. https://slack.com/help/articles/202931348-Use-emoji-and-reactions
32. https://support.google.com/chat/answer/7654374?hl=en&co=GENIE.Platform%3DiOS
33. https://workspaceupdates.googleblog.com/2023/05/quick-reactions-google-chat.html
34. https://developers.google.com/workspace/chat/create-reactions
35. https://support.google.com/chat/thread/264739274
36. https://support.apple.com/guide/iphone/react-with-tapbacks-iph018d3c336/ios
37. https://www.macrumors.com/2024/06/17/everything-new-in-ios-18-messages-app
38. https://telegram.org/blog/reactions-spoilers-translations
39. https://telegram.org/faq
40. https://telegram.org/blog/infinite-reactions-statuses
41. https://faq.whatsapp.com/424198503229937
42. 飞书开放平台「消息被 reaction」事件：https://open.feishu.cn/document/server-docs/im-v1/message-reaction/event/created?lang=zh-CN

## 11. 12-16 二次返工：长按菜单

87651ca 装上 iPad 以后，Chris 12-16 11:32 拍了三张照片对比：
- 飞书：长按后气泡原地不动，背景不模糊、不缩放，旁边弹出一张贴着这条消息的卡片。卡片从上到下是一排表情、一行 4 个大方块按钮（回复 · 转发 · 创建话题 · 复制）、几行列表项（多选 · 标记 · Pin …）。被按的那条文字会高亮。
- 我们（87651ca）：长按时系统把气泡放大，起飞那一帧文字仍然倒着；松手后是系统的「预览卡片 ＋ 模糊背景 ＋ 远处一列菜单」，菜单飘在左上角。

原话：「还是好好去研究一下别人现有的代码吧。」

结论先说：**系统 `.contextMenu` 的样子是固定的，做不出贴着消息弹出的卡片。** 所以这次不在它上面修补，改成自己画浮层，同时把列表从倒置改回正向。

### 11.1 别人怎么做（2026-12-16 读源码）

源码是 clone 下来读的，下面的文件名和函数名都核对过。

| | 怎么触发 | 气泡怎么处理 | 卡片怎么摆 | 列表方向 |
|---|---|---|---|---|
| **GetStream stream-chat-swiftui**[s1]（SwiftUI，只支持 iOS） | `MessageItemView.swift` 里的 `MessageActionsGestureModifier`：`LongPressGesture(minimumDuration: 0.3)`。iOS 17 上用 `highPriorityGesture` 会抢走父 ScrollView 的滑动，所以 iOS 18 起才用它 | **背景截图**：`SnapshotCreator`（`drawHierarchy`）截整屏，`ReactionsOverlayView` 给截图加模糊和半透明遮罩。作者在 `ChatChannelHelpers.swift` 留了 TODO，说截图「too error-prone」。**气泡重画**一份（`makeMessageItemView(… shownAsPreview: true)`），坐标只在长按那一刻读一次（`MessageDisplayInfo.frame`） | 固定的竖排：表情条 / 消息 / `MessageActionsView`。整块放不下就整体往上推（`contentOffsetY`），横向夹进屏幕（`contentOffsetX`），转屏直接关（`updateSnapshotLayout`）。**不翻转** | 倒置（`FlippedUpsideDown` ＝ 转 180° ＋ 镜像，跟我们原来一样） |
| **exyte/Chat**[s2]（SwiftUI） | cell 上的 `onLongPressGesture`，前面先挂一个空的 `simultaneousGesture(TapGesture())`，绕开 iOS 17 cell 拖不动的 bug | **不截图**。每个 cell 用 `MessageMenuPreferenceKey` 一直上报 `[id: frame(in: .global)]`。菜单用 `transparentNonAnimatingFullScreenCover` 弹出，在原位置重画一份 `ChatMessageView`。背景是 `.ultraThinMaterial` | `MessageMenu.swift`：`calcVertOffset` 计算上下避让，上面放不下表情条就整体下移，下面放不下菜单就整体上移。状态机 `prepare → original → ready → keyboard → dismiss`，先透明渲染一遍量尺寸。菜单太长时超过 `maxMenuHeight` 的部分可以滚动。**不翻转** | 倒置（`UIList.swift`：`UITableView` 转 π，cell 再转回来） |
| **Telegram-iOS**[s3] | 自己的 `ContextController`（`submodules/ContextUI/`） | `ContextExtractedContentSource.takeView()` 把**真的气泡节点**从列表里取出来，放到菜单层，关的时候 `putBack()` 放回去。不截图，也不重画 | `ContextControllerExtractedPresentationNode.swift`：表情在上、菜单在下，整体夹进安全区。开了 `keepInPlace` 时把菜单放到上方，另外处理键盘遮挡 | 倒置（`ChatHistoryListNode`：`CATransform3DMakeRotation(.pi …)`） |
| **Signal-iOS**[s4] | `ContextMenuInteraction.swift`，文件头写的是「UIContextMenuInteraction analog」：照系统 API 的形状自己实现了一套 | 预览截图（`ContextMenuTargetedPreview` 调 `snapshotView`） | `ContextMenuController.swift`：每个附件用 `AccessoryAlignment` 描述贴在预览的哪条边、贴内侧还是外侧。表情条是 `(.top, .exterior)`，菜单是 `(.bottom, .exterior)`，间距 12。合成一个外框后整体平移进可用区域，还放不下就缩小预览。转屏留着 TODO 没做 | 正向（`ConversationCollectionView` / `ConversationViewLayout` 里没有翻转。没读完整个 CVC，算部分核实） |

**为什么这四家都不用系统菜单**：源码里没人写理由，下面是推断。系统 `UIContextMenuInteraction` / SwiftUI `.contextMenu` 有四件事做不到：
- 在预览上方挂一排能点的表情；
- 自己决定菜单的位置；
- 让背景不模糊；
- 处理键盘。

另外列表一倒置，系统预览就跟着倒（StackOverflow 上有人报过[s5]，我们 87651ca 的照片①也是这样）。

**列表方向**：Stream、exyte、Telegram 都是倒置，Signal 是正向。Apple 不推荐倒置。Ask Apple 2022 里有人问：倒置的 ScrollView 在 macOS 上会把 CPU 吃满，怎么办？Apple 工程师答：「I do not recommend trying to rotate the scroll view」，建议改用 `ScrollView` ＋ `ScrollViewReader`，在新内容进来时滚到底[26]。iOS 18 / macOS 15 起有了更直接的工具：`defaultScrollAnchor(_:for:)`。它分三个 role：`initialOffset`、`sizeChanges`、`alignment`，文档示例就是一个聊天列表[s6]。

**四家共同的做法**都是「不翻转，只整体平移」。飞书那种「下面放不下就翻到上面」没有一家这样做，是我们自己加的。

### 11.2 我们照谁做、为什么

**结构照 exyte/Chat，摆放思路照 Signal，翻转照飞书，列表改成正向。**

- **照 exyte**：它是 SwiftUI，不截图，在浮层里按原位置摆菜单。我们比它再省一步：**气泡不搬、不重画**，只在原位置盖一层淡蓝高亮，跟飞书一样。这样文字绝不会倒，也不会「飞」，因为根本没有截图，也没有起飞动画。
- **照 Signal**：把卡片当成「锚在气泡某条边外侧的附件」。我们的写法是：
  - 竖直方向先放气泡下面，放不下翻到上面，两边都放不下就压在气泡上、夹进可见区；
  - 横向贴气泡的前沿（左边气泡）或后沿（右边气泡）对齐。
- **不照 Stream**：它截整屏当背景，作者自己都标了要改；而且它只支持 iOS，我们要一套代码同时跑在 iPad 和 Mac 上。
- **不照 Telegram**：把真节点搬进菜单层，靠的是它自己的 AsyncDisplayKit 节点树，SwiftUI 里没有对应的东西。
- **开源许可**：只读结构，没有拷代码。Stream 是自有的 Source Code License Agreement，exyte 是 MIT，Signal 是 AGPL；Telegram 仓库根目录没找到许可证文件，README 要求衍生作品公开源码。

### 11.3 这次改了什么

| | 做法 |
|---|---|
| 触发 | iOS / iPadOS：整个气泡长按 **0.35 s**（手指挪动超过 10pt 算滚动），轻震一下（`CCHaptics.messageMenu`）。手势挂成 `highPriorityGesture`（照 Stream，iOS 18 起才这样挂），手指按在语音气泡、播放键这类按钮上也能长按出浮层，短按照旧交给按钮。Mac：沿用上一轮那层只接右键的 AppKit 视图（`CCRightClickMenu`），右键或 Control-点按时把鼠标位置交给浮层，不再弹 `NSMenu`。左键、拖选、⌘C 照旧 |
| 气泡 | 原地不动，盖一层淡蓝圆角高亮。背景不模糊、不缩放 |
| 卡片 | 画在聊天区的 `.overlay` 里（`CCMessageMenuOverlay`），从上到下三层：<br>① 一排表情（👍 ❤️ 😂 👌 ❓ 🤔 ＋「…」）。**只有服务端 `cc.caps` 带 `react` 才画**（`CCMessageMenuRules.supportsReact`）。服务端还没做表情回应，所以现在不显示，代码里位置已经留好；<br>② 一行大方块按钮：**引用 · 拷贝 · 选择文字**。顺序照飞书，「回复」打头、「复制」在后；<br>③ 列表项：目前只有引用块上的「定位到原消息」 |
| 位置 | 卡片锚在气泡上，Mac 上锚在鼠标点上。规则在 `CCMessageMenuRules.place`，离线测过：<br>• 先放下面，放不下翻上面，两边都放不下就压在气泡上居中；<br>• 长回复只看可见的那一截；<br>• 横向按气泡在左半边还是右半边，贴前沿或后沿；出界就换另一条边，还出界就夹进 8pt 边距；<br>• 鼠标点从点往右下展开，放不下往左或往上；<br>• 卡片宽度 `min(300, 聊天区 − 16)`，最窄 220 |
| 跟着走 | 气泡位置用 `onGeometryChange` 写进一个盒子（`CCMenuAnchorBox`），只有浮层读它。所以键盘弹起、流式回复变长时，高亮和卡片会跟着挪，气泡自己也不会因为滚动重画 |
| 关闭 | 点卡片外面、在外面拖动、列表滚动（`onScrollPhaseChange`）、聊天区宽度变了（转屏、拖窗口，做法同 Stream）、换房间、按 Esc（Mac 或 iPad 外接键盘）、点了任意一项 |
| 读屏 | 不需要长按：动作直接挂成 VoiceOver 的「操作」（`accessibilityActions`）。卡片标为 modal，支持 escape 手势 |
| 引用块 | 气泡下的引用块也改用同一张卡片：文字有「拷贝」大按钮，「定位到原消息」放在列表项 |
| 没改的 | 附件（图片、文件）的长按仍用系统菜单。菜单里有分享、存到相册这类系统动作，下一期再并进来。列表改成正向以后，系统预览不会再颠倒。引用条、引用块的紧凑样式（§10.2 ③④）没动 |

删掉的：`CCMessagePreview`（自定义预览，只为绕开倒置）、`ccMessageMenu(_:preview:)` 的 `preview` 参数、`CCQuoteMenuItems`、`ChatView` 的 `upsideDown()`。

### 11.4 列表方向：改了

部署目标是 iOS 26 / macOS 26，`defaultScrollAnchor(_:for:)` 直接能用。改法：
- `ForEach` 按时间正序排，「处理中」卡片挪到最后；
- 去掉内外两层 `upsideDown()`；
- 加一行 `.defaultScrollAnchor(.bottom)`，三个 role 一起设成 bottom。

原来倒置列表天然有三条行为，换过来以后逐条对得上：

| 行为 | 原来（倒置） | 现在（正向 ＋ bottom 锚点） |
|---|---|---|
| 一打开在最底下 | offset 0 就是视觉上的底部 | `initialOffset` |
| 消息不满一屏时贴底排 | 内容从倒置后的「顶」排起，显示出来就是底 | `alignment` |
| 内容变高时保持离底部的距离 | 天然如此 | `sizeChanges` |
| 新消息贴底 | `onChange(rows.count)` → `scrollTo(last)` | `onChange(rows.last?.id)` → `scrollTo(last, anchor: .bottom)` |
| 顶上补进历史不跳 | 历史加在倒置内容的末尾，不影响位置 | `sizeChanges` 保持离底部的距离不变。**另外修了一处**：原来看 `rows.count`，补拉历史也会把人拽到底；现在只有最后一条换了才贴底 |
| 跳回原消息 | `scrollTo(id, anchor: .center)` | 不变 |

还有一种情况：正在往上翻历史时，底下的回复变长了。两种列表一样，看到的内容都会跟着上移，所以不算退化。

**风险**：Linux 上编不了 SwiftUI，这些滚动行为只能在真机上验。验收点写在给 tommy 的单子里。万一真机上 `LazyVStack` ＋ 底部锚点往上翻时抖动，可以单独回退列表方向这一处，**浮层不受影响**：浮层是自己画的、不截图，列表倒不倒置都不会颠倒。不过倒置时气泡坐标要经过翻转换算，那时得再核一遍。

### 11.5 出处（§11）

- [s1] https://github.com/GetStream/stream-chat-swiftui （读的是 2026-12-15 的 53b48de）：`Sources/StreamChatSwiftUI/ChatMessageList/MessageItemView.swift`、`ChatMessageList/Reactions/ReactionsOverlayView.swift`、`ChatMessageList/Reactions/MessageActions/MessageActionsView.swift`、`ChatChannel/ChatChannelViewModel.swift`、`ChatChannel/Utils/ChatChannelHelpers.swift`
- [s2] https://github.com/exyte/Chat （a1191692）：`Sources/ExyteChat/Views/MessageView/MessageMenu/MessageMenu.swift`、`Sources/ExyteChat/Views/UIList.swift`、`Sources/ExyteChat/Views/ChatView.swift`
- [s3] https://github.com/TelegramMessenger/Telegram-iOS ：`submodules/ContextUI/Sources/ContextController.swift`、`submodules/TelegramUI/Components/ContextControllerImpl/Sources/ContextControllerExtractedPresentationNode.swift`、`submodules/TelegramUI/Sources/ChatHistoryListNode.swift`
- [s4] https://github.com/signalapp/Signal-iOS （6303e7f）：`Signal/src/ViewControllers/ContextMenus/CustomContextMenus/ContextMenuInteraction.swift`、`ContextMenuController.swift`、`ContextMenuConfiguration.swift`
- [s5] https://stackoverflow.com/questions/61726424/swiftui-chat-app-the-woes-of-reversed-list-and-context-menu
- [s6] https://developer.apple.com/documentation/swiftui/view/defaultscrollanchor(_:for:) 、https://developer.apple.com/documentation/swiftui/scrollanchorrole
- [26] Ask Apple 2022 问答整理（同 §10.4 第 26 条）：https://fatbobman.com/en/posts/swiftui-of-ask-apple-2022-2

---

## 12. 12-16 三次返工：长按 = 全选 + 系统选择菜单

Chris 12-16 12:37（语音转写）：「它现在长按的话，弹出的那个覆盖范围也不对。所以你这个长按就做成跟飞书一模一样的：Select all，就是把那条消息的所有内容都选中，然后弹出一个选择的框框，做成那样就行。然后你拖拽那个选择范围的时候，弹出的按钮里引用就消失了，变成复制，就行了。」

结论：**文字气泡不再用 §11 的自绘浮层。** 长按（iOS / iPadOS）或右键（Mac）就是系统原生的文字选择：整条全选、出两个蓝色手柄、选区上方弹系统编辑菜单。整条选中时菜单是「引用 · 拷贝」，后面跟系统自带的查询、翻译、共享。拖手柄改成一段以后，「引用」消失，只剩拷贝。引用只针对整条消息。

### 12.1 别人怎么做（2026-12-16 查）

| | 长按以后 | 选一段以后 | 出处 |
|---|---|---|---|
| **飞书** | Chris 的描述：整条全选 ＋ 选择框 | 只剩复制 | 帮助中心没找到这一条的官方说明（搜过「长按 选中文字」「划词 复制」），**以 Chris 的实机描述为准，未查到文档** |
| **Telegram-iOS** | 气泡里长按选**一个词**；从消息菜单进「选择」才全选 | 部分选中**仍有 Quote**（可以引一段），选区不是全文时多一项 Select All | `submodules/TextSelectionNode/Sources/TextSelectionNode.swift`（4334a025）：手势 0.3 s，`beginSelection` 按分词选，菜单是自家 `ContextMenuController`，`enableQuote` 打开就显示 Quote；`ChatMessageTextBubbleContentNode.swift` 的 `beginTextSelection(range: nil)` ＝ 全选。用户侧说明：telegram.org/blog/reply-revolution（2023-10，引用部分消息） |
| **Signal-iOS** | 气泡里**没有**文字选择，只有整条拷贝 | — | `SignalUI/ConversationView/CVTextLabel.swift` 只处理链接、@；拷贝走 `Signal/ConversationView/MessageActions.swift`（6303e7f） |
| **Mattermost** | 长按弹底部 post_options，里面有「复制文字」；正文只有表格单元格能选 | — | `app/screens/post_options/post_options.tsx`、`app/components/markdown/markdown.tsx`（efb21cf3） |
| **iMessage（iOS 26）** | 长按菜单里多了「选择」，拖手柄选一段再拷贝 | — | 第三方科技站文章，未在 Apple 文档里核到 |
| **微信** | 只找到「长按后拖动光标选一部分再复制」的弱来源 | — | **未核实** |

跟 Telegram 不同的地方：Telegram 选一段也能引用，我们照 Chris 的要求**一段只能拷贝**。

**Apple API（文档核过）**：

- `UITextViewDelegate.textView(_:editMenuForTextIn:suggestedActions:)`（iOS 16+）：`UITextView` 要弹选区菜单时按选区 range 问代理要菜单，返回 nil 用系统默认。拖完手柄松手时就是它，我们在里面按「是不是整条」决定加不加「引用」。iOS 26 新增了多段版 `editMenuForTextInRanges:`，旧方法文档标了 iOS 27 废弃；只实现旧方法时系统传多段的并集，部署目标 26 用旧方法没问题。
- **没有公开 API** 能在代码里设好 `selectedRange` 以后让 `UITextView` 弹它自己的选区菜单。`UIMenuController`（含 `showMenu(from:rect:)`）iOS 16 起整体废弃，Apple 给的替代是 `UIEditMenuInteraction`。所以长按后的第一个菜单是我们自己挂在文本控件上的 `UIEditMenuInteraction` 用 `presentEditMenu(with:)` 弹的，位置由代理 `editMenuInteraction(_:targetRectFor:)` 给选区外框，菜单由 `editMenuInteraction(_:menuFor:suggestedActions:)` 给，跟系统那份同一套项。
- macOS：`NSTextView.menu(for:)` / `NSTextViewDelegate.textView(_:menu:for:at:)` 在右键菜单弹出前给机会改菜单；**右键本身不会自动全选**，所以全选由我们在 `menu(for:)` 里做。

### 12.2 这次改了什么

| | 做法 |
|---|---|
| 正文控件 | 新 `CCBubbleText`（`VoiceAgent/Modules/CrabChatUI/Views/CCBubbleText.swift`）：iOS 只读 `UITextView`，Mac 只读 `NSTextView`，都用 TextKit 1、无内边距。尺寸自己量（`CCTextMeasurer`，离屏同一套排版）：宽度取最宽那一行，短消息气泡照样收窄；高度到最后一行字的底，不算末行下面那截行距（跟 SwiftUI `lineSpacing` 一样） |
| 用在哪 | bot 回复、自己的文字、inbox 提示行、附件消息的配字。四处原来都是 SwiftUI `Text` |
| iOS 长按 | 整个气泡（正文、边距、播放键那一排）0.35 s，轻震。平时 `isSelectable = false`，不跟列表滚动、播放键抢手势；长按时才打开选择 → 成为第一响应者 → 整条选中 → 下一帧在选区上方弹菜单。已经选着再长按不动它（让系统手势接着调） |
| 菜单 | 规则在 `CCSelectMenuRules`（纯逻辑，34 条测试）：整条（首尾空白不算）⇒「引用 · 拷贝」；一段 ⇒「拷贝」；不能引的（没发出去）整条也只有拷贝。系统建议项里去掉它自己的「拷贝」（我们那项替它：整条拷原文，跟以前一样带 markdown 原文；一段拷你看见的那段），查询 / 翻译 / 共享 / 全选照留 |
| 取消选择 | 点别处（选中期间在窗口上挂一个不拦事件的点按，晚 0.25 s 再清，保证点菜单项时选区还在）、点选区里面（系统收成光标）、滚动列表、换房间、长按另一条 |
| 链接 | 平时由我们自己的点按认（只在点中链接时才接，别处不拦）；选中时走 `UITextViewDelegate` 的 `primaryActionFor`。都交给环境里的 `openURL`，所以 ccwarn 确认、sidebar 打开照旧 |
| Mac | 拖选照旧（文本控件本来就能选）。右键规则 `CCSelectMenuRules.rightClick`：点在已有选区里 ⇒ 保持那段、菜单只有拷贝；没选或点在选区外 ⇒ 整条全选、菜单有引用。菜单是「引用 · 拷贝 ＋ 系统那组查询 / 翻译」。气泡边距上的右键由 `CCRightClickMenu` 原样转给文本控件。点同窗口里正文以外的地方取消选择 |
| 读屏 | 引用、拷贝照样挂在 VoiceOver「操作」里，不用长按 |
| 删掉的 | 「选择文字」页（`CCQuoteSelectSheet` / `CCSelectableText` / `CCQuoteSelectItem`）、菜单里的「选择文字」项、`ccMacTextSelection` |

### 12.3 markdown 怎么保住

气泡里的 markdown 本来就**只解析行内语法**（粗体、斜体、行内代码、删除线、链接，换行原样保留，行首「- 」换圆点，附件标记换占位），**没有块级代码块、标题、表格**这些。所以把解析拆成两步：

1. `CCChatType.markdownParsed`：只解析，出 `AttributedString`（`inlinePresentationIntent` ＋ `link`），假链接换 ccwarn 也在这一步；
2. SwiftUI 那条路（`CCChatType.markdown`，visionOS 和别处还在用）在它上面套 SwiftUI 字体；新控件这条路（`CCBubbleRichText`）在**同一份结果**上换成平台字体：粗体 Medium（同 `boldWeight`）、行内代码等宽、斜体、删除线、链接强调色无下划线。

所以字、断行位置、粗体 / 代码 / 链接的范围两边一字不差。行距用 `NSParagraphStyle.lineSpacing`，跟 SwiftUI `.lineSpacing` 是同一个意思（加在行与行之间）。**要真机比对的**：字形和行高跟原来 SwiftUI `Text` 是否看不出差别（尤其 Mac 14pt / 行高 22、iPhone 16 / 24）。

### 12.4 非文字消息怎么办

| | 长按 / 右键 | 理由 |
|---|---|---|
| 语音气泡（本机、另一台设备） | 仍是 §11 的锚定浮层：引用 · 拷贝（拷转写） | 整个气泡是回放按钮，没有可以全选的「正文」；飞书语音消息长按也是弹菜单卡片 |
| 图片、文件 | 不变，系统菜单 `CCAttachMenu`（引用、分享、存储为、拷贝图片…） | 飞书图片 / 文件长按也是菜单不是选字；系统菜单里有存相册、分享这些系统动作 |
| 气泡下的引用块 | 仍是浮层：拷贝 ＋ 定位到原消息 | 引用块是提示不是正文，不做选字 |

浮层里表情那一排的位置照样留着，等服务端 `cc.caps` 有 `react` 才画。

### 12.5 风险和要真机确认的

- 长按后第一个菜单是我们挂的 `UIEditMenuInteraction` 弹的，拖手柄后是 `UITextView` 自己的。两者项目一致，但**要确认不会同时冒出两个菜单**，以及菜单贴在选区上方。
- 长按时如果键盘开着，文本控件成为第一响应者会把键盘收起，聊天区跟着挪；菜单在下一帧才弹，应该能落到新位置，要实测。
- 列表里每条文字气泡现在是一个 UIKit / AppKit 文本控件，长列表滚动的流畅度要看一眼。
- Linux 编不了 UIKit / AppKit，类型错只能交给 tommy 编。

### 12.6 出处（§12）

- Apple：[`textView(_:editMenuForTextIn:suggestedActions:)`](https://developer.apple.com/documentation/uikit/uitextviewdelegate/textview(_:editmenufortextin:suggestedactions:))、[`textView(_:editMenuForTextInRanges:suggestedActions:)`](https://developer.apple.com/documentation/uikit/uitextviewdelegate/textview(_:editmenufortextinranges:suggestedactions:))、[`UIMenuController`](https://developer.apple.com/documentation/uikit/uimenucontroller)（废弃说明）、[`UIEditMenuInteraction.presentEditMenu(with:)`](https://developer.apple.com/documentation/uikit/uieditmenuinteraction/presenteditmenu(with:))、[`editMenuInteraction(_:targetRectFor:)`](https://developer.apple.com/documentation/uikit/uieditmenuinteractiondelegate/editmenuinteraction(_:targetrectfor:))、[`NSTextViewDelegate.textView(_:menu:for:at:)`](https://developer.apple.com/documentation/appkit/nstextviewdelegate/textview(_:menu:for:at:))；StackOverflow 73712955（iOS 16 后代码里弹编辑菜单的做法）
- Telegram-iOS（4334a025）：`submodules/TextSelectionNode/Sources/TextSelectionNode.swift`、`ChatMessageTextBubbleContentNode.swift`；https://telegram.org/blog/reply-revolution
- Signal-iOS（6303e7f）：`SignalUI/ConversationView/CVTextLabel.swift`、`Signal/ConversationView/MessageActions.swift`
- mattermost-mobile（efb21cf3）：`app/screens/post_options/post_options.tsx`、`app/components/markdown/markdown.tsx`
- 只读结构，没有拷代码，没引第三方库。

---

## 13. 12-16 表情回应第一期（最小可用）

Chris 12-16 14:42：「长按弹出来可以点引用的那个菜单……再加一个按钮，就跟飞书里一样，可以加一个 emoji 回复的按钮。」
14:46 补充：「如果能做好就做，不要因为这个功能去硬写一大堆代码。」所以这一期只做最小可用的那一套。

### 13.1 入口：编辑菜单里加一项「表情回应 ›」（方案一）

| | 长按时表情放哪 | 跟文字选择的关系 | 出处 |
|---|---|---|---|
| 飞书 iPad | 自绘卡片最上面一排（§11 照片） | 卡片不是系统选择菜单 | Chris 实拍 |
| iMessage Tapback | 长按气泡，表情条浮在气泡上方 | 是系统 context menu，不是文字选区菜单 | [36] |
| Telegram | 消息菜单顶上一排；**文字选区菜单里没有表情** | 选区菜单只有 Copy / Quote / Look Up / Translate / Share / Select All | `submodules/TextSelectionNode/Sources/TextSelectionNode.swift`（master，2026-12-16 读，`actions.append` 那一段） |
| Slack 手机 | 长按出底部面板，顶上一排常用表情 | 不是文字选区菜单 | [31] |

结论：**没有一家在系统文字选区菜单旁边再浮一排表情。** 表情条都长在各自的自绘菜单里；Telegram 进了文字选择以后干脆不给表情。

两个方案的取舍：

- **方案二（选区旁边另浮一排）不做**：系统编辑菜单放在选区上面还是下面由系统定，会翻转，没有 API 能查到它最后放在哪，浮起来的那一排没法保证不压住它；拖手柄、滚动、点别处时，还要自己维护一套跟系统菜单同步的显隐状态。这就是「为了这个功能硬写一大堆代码」。
- **方案一（采用）**：在编辑菜单里加一个子菜单「表情回应 ›」（`UIMenu`，带 `face.smiling` 图标）。点它，系统在同一条菜单里翻到下一页，显示 `👍 ❤️ 😂 🎉 ❓ ❌` 和「更多 ›」，「更多」里再放 12 个。**全是系统菜单**：位置、翻页、关闭都交给系统，跟「引用 · 拷贝 · 查询」不会打架。代价是比飞书多点一下。iOS 16 起编辑菜单支持子菜单（WWDC22 10071「Adopt desktop-class editing interactions」：edit menu 建在 UIMenuElement 上，"including support for submenus and images"）。子菜单在横排编辑菜单里具体长什么样（翻页还是展开），**要真机确认**。
- 规则不变：只有**整条选中**、而且是 **bot 回复**、服务端 `cc.caps` 有 `react` 才出这一项；拖成一段仍然只剩拷贝。
- Mac：右键菜单加子菜单「表情回应 ▸」，内容同上。
- 语音 / 引用块的贴边卡片：表情排本来就留了位置，换成同一组 6 个，服务端支持后自动出现。卡片只挂在 bot 那一侧时才给表情（本机语音、引用块不给）。
- 点一个已经点过的表情 ＝ 撤回（跟点胶囊一样）。

### 13.2 显示和同步

- 气泡下面一排小胶囊「👍」，自己一个人用，不写人数。点一下撤回。只给 bot 回复。
- 协议（服务端 `voice/app_react.py`）：
  - RPC `cc.react` `{v:1, id, emoji, on}` → `{ok:true, id, reactions:{emoji: ts}}`；错误 `bad_request` / `not_found`（影子里没有这行）/ `not_bot`（不是 bot 回复）/ `not_ready`。
  - 数据包 `cc.line.react` `{v:1, id, reactions}`：**整份状态**，发给房间里所有 App（包括点的那台），收两遍无妨。
  - 影子行加可缺字段 `reactions: {emoji: ts}`。改表情时这行拿一个新 seq（ts 不变，位置不动），所以别的设备下次 `cc.history` 增量补拉就能拿到；行上没有这个键 ＝ 没有表情。
  - `cc.caps` 变成 `["quote","react"]`。
  - 表情白名单：常用 6 个 ＋ 更多 12 个，两端同一张表；`❤️` 这类带 `U+FE0F` 的服务端去掉变体符再比。
- App 端：表情记在本地聊天记录的那一行上（`CCChatHistory.Line.reactions`，已经落盘，不另开一本账）。点了先本地改、再发 RPC，回包为准；失败退回原样并提示。

### 13.3 不做的（这一期）

- **同步到飞书原消息：不做。** 飞书 API 能给消息加表情（`im.v1.message_reaction.create`，bot 在群里就行，`feishu.py` 的 `_add_reaction` 已经在用），但：① 用 bot 的身份加，飞书上显示的是 **bot 给自己的消息点了 👍**，意思反了；以 Chris 身份加要用户 token，那条通道（`feishu-user-msg`）12-07 起 token 过期已断；② App 的一条回复（`ccr-<fid>`，按念的段切）跟飞书那边的消息（按文字块 / 卡片切）**没有一一对应**，服务端也没记这张对照表，要补得改飞书发消息的好几条路径。
- **bot 触发（❓ / ❌ / 🤔 开一轮）：这一期不做。** 服务端已经是 200 行上下，触发要再加约 40 行（合成消息、防抖、带上被点的那条）。以后要做，直接复用 `feishu.py` 的 `_REACTION_TO_TEXT`。顺带发现：那张表里的 `X`、`QUESTION` **不在飞书官方表情列表里**（官方的叉是 `CrossMark`，没有问号；列表见开放平台「表情文案说明」），飞书上点 ❌ 大概率走的是通用模板，没走那两句专门的话。
- 看谁点的、人数、任意表情面板：只有一个人用，不需要。

### 13.4 改动量评估（开写前估的）

| 仓库 | 文件 | 估计行数（不含测试） |
|---|---|---|
| CloseCrab | 新 `voice/app_react.py`（白名单、解析、数据包）≈ 80；`app_chat_shadow.py`（改表情、读回、重记时保留）≈ 45；`channels/livekit.py`（注册 RPC、处理、广播）≈ 55；`app_quote.py` caps ≈ 2 | **≈ 180**，另测试 ≈ 150、契约表 ≈ 20 |
| App | 新 `CCReactionRules.swift`（纯逻辑）≈ 80；`CCReactionSender`（RPC、本地先改、失败退回）≈ 60；`CCBubbleText.swift`（iOS 子菜单 ＋ Mac 子菜单 ＋ 参数）≈ 50；`ChatView.swift`（胶囊、接线）≈ 50；`CCChatHistory` / `CCChatSyncRules` / `CCChatSync` / `CCAttachSender`（字段、补拉、数据包）≈ 30；`CCMessageMenu*` ≈ 10 | **≈ 280**，另测试 ≈ 120 |

都在「一个中等改动」以内（App < 300、服务端 < 200），所以照这个范围写。写的过程中要是超出明显，就停下回报。

**实际**（写完数的，`git diff --numstat` 新增行，不含测试）：App 244 行（`CCBubbleText` 55、`ChatView` 31、`CCReactionRules` 73、`CCReactionSender` 44、其余 41）；服务端 179 行（`app_react.py` 92、`app_chat_shadow.py` 45、`livekit.py` 41、caps 1）。

### 13.5 测试和真机检查点

- 服务端 `test_app_react.py` 12 条；全量 `test_*.py` 跟改之前逐文件对比，没有新增失败（原有失败的 6 个文件不变）。
- App `Tests/CCReactionRulesTests.swift` 47 条（白名单逐字对齐服务端、谁能点、点 / 撤回、入参 / 回包 / 数据包、菜单项、补拉、聊天记录合并、存盘往返、nonisolated）；8 条变异 8 杀。依赖 `CCChatSyncRules` 的 6 个老测试加编 `CCReactionRules.swift` 后照样全绿。
- 真机要看的：① iPhone / iPad 长按 bot 回复，菜单里有「表情回应」，点进去是 6 个表情 ＋「更多」，子菜单长什么样；② 点了气泡底部出胶囊，四台设备同步；③ 再点胶囊或菜单里打勾那个撤回；④ 杀掉 App 重开、另一台没在线的设备重连后补拉，表情都在；⑤ 拖成一段时菜单里没有表情回应；⑥ Mac 右键子菜单；⑦ 自己的消息、提示行没有这一项。

### 13.6 12-16 第二期：iPhone / iPad 闪退的根因，改成横排表情浮条

Chris 12-16 15:47：「MacBook 的 App OK。iPhone 的 App 上，我点表情回应的时候，它闪一下就没了，不让我点。点后面那个展开更多的箭头也是闪一下就不见……表情竖着排成一列太零散了，别人都是横着排的。」同时 Mac 截图：「是不是有点太宽了？」

**根因（读 e304cfc 的代码定的，不是真机抓的）**：`VoiceAgent/Modules/CrabChatUI/Views/CCBubbleText.swift`

- 长按全选后，`installOutsideTap()`（444–453 行）在**整个窗口**上挂一个不拦事件的点按，用来实现「点别处取消选择」。
- `gestureRecognizer(_:shouldReceive:)`（499–504 行）只排除了「点在正文控件里 / 正文框外 24pt 以内」，**没有排除编辑菜单本身**。编辑菜单画在同一个窗口里，点它的子菜单「表情回应 ›」或右端的翻页箭头 ›，这个点按照样识别。
- `outsideTapped`（460–463 行）延迟 0.25 s 无条件 `clearSelection()`（333–343 行），里面 `menu?.dismissMenu()` ＋ 放弃第一响应者 ＋ 清选区，于是菜单「闪一下就没」。
- 点「引用」「拷贝」这种末端项不出事：动作当场执行，0.25 s 的延迟本来就是为它们留的。只有「点了菜单不关、还要接着点」的两种情况会被误关 —— 子菜单和翻页箭头，正好是 Chris 说的两处。
- Mac 不受影响：右键菜单是 `NSMenu` 自己的事件循环，点菜单项不经过窗口的 `leftMouseDown` 本地监视器（694–706 行）。
- 推断的部分：「编辑菜单画在同一个窗口里」是从症状反推的（若在别的窗口，这个点按收不到，就不会误关）；没有在真机上打印视图层级确认。修法不依赖这一点。

**修法**：

1. 记住编辑菜单开没开：我们自己的 `UIEditMenuInteraction`（`willPresentMenuFor` / `willDismissMenuFor`）和拖手柄后 `UITextView` 自己弹的那个（`textView(_:willPresentEditMenuWith:)` / `willDismissEditMenuWith`，iOS 16+）都记。0.25 s 后菜单还开着 ⇒ 点的是菜单本身，不取消；真点在外面时系统已经把菜单收了 ⇒ 照旧取消。判断抽成 `CCSelectMenuRules.clearsOnOutsideTap(menuShown:)`。这一条也修好了「查询 / 翻译 / 共享」在翻页箭头后面点不到的问题。
2. 「表情回应」不再是子菜单，改成**普通动作**：点了系统菜单收起、取消选择，在气泡**上方**弹一条横排浮条（`CCReactionBar`，在 `CCMessageMenu.swift`）：6 个常用表情一排 ＋ 最右「+」，点「+」在下面展开 6 列 × 2 行的网格（另外 12 个），再点 ⌃ 收起。点过的表情底下垫一个强调色的圆，再点一下 ＝ 撤回。点表情就回应并关；点外面、滚动、转屏、换房间、Esc 都关。
3. Mac 右键菜单同样改成普通动作，点了弹同一条浮条，三端一致，替掉竖排子菜单。

**取舍**：

- **浮条自己画、复用 §11 的浮层**：不新起一套浮层，挂在聊天区已有的 `CCMessageMenuHost` / `CCMessageMenuOverlay` 上（`Request` 加 `bar` / `reacted` 两个字段），透明底点外面关、气泡淡蓝高亮、Esc 关都是现成的。摆放复用 `CCMessageMenuRules.place`，只加一个参数 `preferAbove`：先放气泡上面（照 iMessage Tapback），放不下翻到下面，都放不下压在气泡上；横向贴边换侧的规则不变。气泡位置由 `ccSelectableBubble` 用 `onGeometryChange` 写进 `CCBubbleSelectBox.anchor`。
- **为什么不在选区旁边、系统菜单还开着时浮**：§13.1 方案二的顾虑仍在（系统菜单位置查不到、会压住）。这次是**点了「表情回应」才弹、系统菜单先收**，两层从不同时出现，所以没有那个问题。代价比第一期还是多点一下（长按 → 表情回应 → 表情），跟第一期一样；飞书是长按直接出表情排，但我们长按已经定成「整条全选 ＋ 系统选择菜单」（§12），不再改。
- **浮条宽**：一排 7 格 × 40pt ＋ 间距 ＋ 内边距 ＝ 304pt；容器更窄就收到容器减两边 8pt，格子跟着挤（`CCReactionRules.barWidth`）。
- **Mac 右键菜单只留「引用 · 表情回应 · 拷贝」**：原来接在后面的系统项「查询 "…"」「翻译 "…"」把选中的字塞进标题，长回复整条全选时菜单宽到半个屏幕；「服务 ›」是 AppKit 弹右键菜单时自动补的。现在不再拷系统那组，`CCBubbleNSTextView` 重写 `validRequestor(forSendType:returnType:)` 返回 nil，让 AppKit 不补「服务」（只读正文用不到服务）。丢掉的是 Mac 上的「查询 / 翻译」，照飞书只留三项。
- **iOS 编辑菜单的「查询 / 翻译 / 共享」保留**：iOS 横排编辑菜单里这几项标题是固定的短词，不带选中的字，没有过宽的问题；它们本来就排在我们三项后面、翻页箭头之后，修好闪退以后翻页能用了。§12 定的就是「引用 · 拷贝 ＋ 系统的查询 / 翻译 / 共享」，不动。
- 语音 / 引用块的贴边卡片里那排表情（§11 的 `reactionRow`）这次不动：那几种卡片目前不传 `react`，不显示。

**改动量**：App 不含测试新增 221 行（`git diff --numstat`：`CCMessageMenu` 105 含浮条、`CCBubbleText` 73、三个规则文件 43），删 63 行（两个子菜单、Mac 拷系统项那段）。没动服务端。

**测试**：`CCReactionRulesTests` 加 13 条（60 条全绿，新加的 4 条变异 4 杀），`CCMessageMenuRulesTests` 加 6 条 `preferAbove`（43 条全绿，2 条变异 2 杀），`CCSelectMenuRulesTests` 34 条照旧全绿；`CCBubbleText.swift` / `CCMessageMenu.swift` 只过了 `swiftc -parse`，类型检查和界面交给 tommy 真机编。

### 13.7 12-16 第三轮：胶囊样式、加 ✅、bot 会响应、bot 也会回点

Chris 12-16 16:02：「表情外面套的那个小蓝背景不好看，而且偏了，不居中……点了也就白点嘛，你不得给个响应啊？……如果你对我的话有什么看法，也可以适时给我的话加一个表情。」

**胶囊**（`ChatView.swift` 的 `CCReactionPills`）：照飞书 / 微信改成浅灰底圆角胶囊（`Color.primary` 6–8%），高 24pt，有人数时右边写数字（`CCReactionRules.pillCount`：只有一个人点不写）。自己点的加一圈淡强调色 1pt 描边，不再是实心蓝底；bot 点的不描边、不能点。浮条上「已点」的圈同一个风格（浅灰底 ＋ 淡强调色描边，直径 = 格子 − 6pt）。

**居中**：第一期是 `Text(e).padding(...)`，emoji 字形坐在基线上、行框下面留着下行部的空、左右留白也不对称，所以偏。现在统一用 `CCEmojiGlyph`：`fixedSize` 后放进见方框（胶囊 18pt、浮条 34pt）居中；浮条的圈和表情叠在同一个 `ZStack` 里，中心重合。剩下的竖直偏差留了 `CCReactionRules.emojiNudgeRatio`（先取 0），等真机截图量出来再填 —— **这一条没有真机验证**。

**加 ✅**：常用排扩到 7 个 `👍 ✅ ❤️ 😂 🎉 ❓ ❌`，✅ 排在 👍 后面（同是「认可」）。没替换掉谁：Chris 给的语义表里正好这 7 个会让 bot 开一轮，常用排 ＝ 会响应的那排，网格 ＝ 只记录，规则一眼看得出来。飞书默认常用表情的顺序我没查到官方说明，没照搬。✅ 从网格挪走后网格补 💪（飞书官方表情里有 MUSCLE），保持 6 × 2。浮条宽 8 格 ＝ 346pt，iPhone 窄屏照旧收窄。服务端白名单同步改（CloseCrab `app_react.COMMON / MORE`）。

**bot 响应**（服务端，CloseCrab `core/reactions.py` ＋ `channels/livekit.py`）：👍 ✅ 认可照办、❌ 否决、❓ 要解释、❤️ 😂 🎉 情绪简短回应；网格里的只记录；撤回不触发；同一条回复 2 秒内连点合并成一条系统通知。格式跟飞书 reaction 那条共用一张语义表。App 这边什么都不用改，回包照旧。

**bot 回点**：bot 回复里写 `<react emoji="❤️"/>`，服务端剥掉后挂到触发这一轮的用户消息上，App 收 `cc.line.react`，多两个键 `by:"bot"`、`hint`（那行正文前 40 字）。App：

- 记进 `CCBotReactionBook`（按房间、按本机那行的 id，存盘）。不记在 `CCChatHistory.Line.reactions` 上 —— 本机语音气泡是 `CCVoiceClips` 画的，不是聊天记录里的一行。
- id 对法 `CCReactionRules.resolveMine`：本机有同 id 的就是它；`cca-` 对不上（本机打的字是 SDK 的 UUID）就按 hint 找「我」这一侧最新一条正文以它开头的；都找不到用原 id（补拉回来那行就叫这个）。
- 补拉：影子 user 行带 `reactions` 的另记一份（`CCChatSyncRules.botReactionsOnMine`），因为这些行常被「本机已有」去重跳过。
- 画在「我」的气泡下面、靠右：打字、语音（`ccv-<clip id>`）、带附件的、另一台设备的语音都挂。

**测试**：`CCReactionRulesTests` 改白名单和浮条宽、加 `parseLine` 的 `by/hint`、`resolveMine`、`botReactionsOnMine`、胶囊数字 / 宽度；界面文件只过 `swiftc -parse`，真机交给 tommy（检查点：胶囊和浮条选中圈是否居中、三台设备截图）。

## 来源

- 本仓库：`VoiceAgent/Modules/CrabChatUI/Views/ChatView.swift`（气泡、`.textSelection`、`ScrollViewReader`）、`CCChatHistory.swift`（`keep = 200`、`Line`）、`CCAttachSender.swift` / `CCAttachRules.swift`（`cc.post`）、`CCVoiceNote.swift`（`cc.voice`）、`CCAttachViews.swift`（`CCAttachMenu`）、`CCReplyMeta.swift`、`CCCopyRules.swift`；提交 d2a13d3（自己的消息能选中拷贝）
- CloseCrab：`closecrab/channels/feishu.py`（`_fetch_quoted_message_text` 1270–1353、引用拼接 3965–3979、`raw_content` 3991、急停 4011、命令 4038、`show_user_message` 1864）、`closecrab/channels/livekit.py`（`_deliver_chat` 549–590、`parse_post` / `_rpc_post` / `_do_post` 809–925、`_post_content` 944）、`closecrab/voice/app_chat_shadow.py`（字段、`KEEP_MAX` / `KEEP_DAYS`、`since` 的 15 KiB 预算、`_clean_atts`）、`closecrab/voice/app_files.py`（`find_meta`、`attached_line`、30 天 / 5 GiB）、`docs/livekit-cross-end-contract.md`
- LiveKit 数据包和 RPC 都是 15 KiB 上限：<https://docs.livekit.io/transport/data/packets/>、<https://docs.livekit.io/transport/data/rpc/>
- Apple：[`UITextViewDelegate.textView(_:editMenuForTextIn:suggestedActions:)`](https://developer.apple.com/documentation/uikit/uitextviewdelegate/textview%28_:editmenufortextin:suggestedactions:%29)（iOS 16+）、[`NSTextViewDelegate.textView(_:menu:for:at:)`](https://developer.apple.com/documentation/appkit/nstextviewdelegate/textview%28_:menu:for:at:%29)
- 行号按 2026-12-15 23:10 HKT 的 HEAD（App 7806e00 / CloseCrab a4a8e06）

**没查到 / 没验证的**：

- 飞书 `GetMessage` 返回里发送者类型的具体字段名（拍板第 4 条要用）
- T1–T4 四个实测项
- 微信「引用」在 Mac 版上的引用条位置（没找到官方说明，R4 的 Mac 方案是按我们自己的输入框布局定的）
