# 微信式聊天改版 ＋ 回复音频本地回放 ＋ 直播时移（2026-12-07 ～ 12-09）

> 搜这些词应该能找到这里：微信样式 / 会话列表 / 聊天气泡 / 底部标签栏 / 挂断 / 常用短句 /
> 气泡播放控制 / 重播 / ±10 秒 / 切到本地 / `ccr-<fid>` / `cc.reply-audio` / ALAC /
> `CCReplyAudioStore` / `CCLocalReplyPlayer` / 直播时移 / 积压 / `CCLiveTimeshift` /
> 绿框 / 金属柱子 / `CCVoiceBars` / `speakingShown` / 处理中卡片 / 用时 · 步数 /
> 按住说话 / `cc.voice` / 独占音频 / 共享模式 / `CCBackgroundMic` / 提示音 / Tink /
> 手表快通道 / transferFile / 竖条选项 / 静音判定 / `VOICE_MIN_DYNAMIC_DB`。

三天、约 80 个 App 提交 ＋ 15 个 CloseCrab 提交。时间一律 HKT（提交说明里写的 Chris 时间也是 HKT）。
**结论先行：**

| 块 | 现在的样子（12-09 10:33 为准） |
|---|---|
| 手机界面 | 照微信做成两级：首页会话列表 → 点进全屏聊天；底部自绘四格标签「聊天 / 房间 / 设置 / 挂断（断开后变「连接」）」 |
| 气泡播放 | **每条**回复气泡都有「后退 10 s / 暂停·播放 / 重播 / 前进 10 s」，按 `ccr-<fid>` 认段；直播段收到完整文件后多一颗「切到本地」 |
| 本地回放 | 服务端每段回复整段生成完推一份**无损 ALAC** 给 App，App 每房间存最近 20 段。**本地有文件 → 本地放；没有 → 照旧 RPC 遥控服务端** |
| 直播时移 | 本地在出声时，bot 新说的话**不打断本地**，进一个不分消息的公共 FIFO；本地停了先放积压，追上了再回直播 |
| 说话动效 | 绿框 ＋ 头像位置的金属柱子找回来了；保持 1 秒不闪；本地回放、时移在放也亮 |
| 处理中 | bot 一忙，聊天底部弹「处理中 · N 秒」卡片滚步骤；忙完留一行「用时 X 秒 · N 步」 |
| 按住说话 | 不再开麦给 Gemini Live，**录一段 m4a 发给 bot**（`cc.voice`），走飞书语音同一条 STT |
| 音频会话 | 「独占 / 共享」两种模式**都常驻可录会话**，按下只剩 `record()`；后台靠一直挂着的麦（`CCBackgroundMic`） |
| 手表 | 自己录、经手机转发；实时消息快通道 ＋ 短重试，最后才退 `transferFile`；四角播放遥控、波形计时、竖条选项 |
| 服务端 | 静音判定起伏门槛 8 → 4 dB；回复文字回显进 App 聊天框；`cc.reply-audio` 推完整音频 |

⚠️ 12-09 的几个 App 提交说明里写着「本机 Linux 编译不了，未经 Xcode 编译验证」——
都是 tommy 装机后真机反馈再修的，**提交说明里的「已修」以真机反馈为准**。

---

## 目录

1. [微信样式改版](#一微信样式改版)
2. [每条回复气泡的播放控制](#二每条回复气泡的播放控制)
3. [回复音频推到 App 本地（cc.reply-audio）](#三回复音频推到-app-本地)
4. [直播时移缓冲](#四直播时移缓冲)
5. [说话动效：绿框 ＋ 金属柱子](#五说话动效)
6. [处理中卡片](#六处理中卡片)
7. [按住说话与音频会话](#七按住说话与音频会话)
8. [手表 App](#八手表-app)
9. [服务端（CloseCrab）](#九服务端closecrab)
10. [提交索引](#十提交索引)

---

<a name="一微信样式改版"></a>
## 一、微信样式改版

### 做了什么

Chris 12-07 23:17 指着微信说「要这样的」。手机上**整套方块行 ＋ 横滑分页 ＋ 底部说话条 ＋ 控制栏都不用了**
（visionOS 仍走原来的 `tileLayout`）。

**两级结构**（`42c8b10`）：首页 `CCChatListView` 一个 bot 一行，点一行先 `rooms.activate` 再推进全屏聊天。
开屏选 bot 页（`StartView`）手机上去掉，启动自动 `startAll` 一次（`5e377a3`）。

**会话列表**（`d18c529` → `d8395c5` → `99e5a78` → `125e46b`）：

- 头像：48pt **圆角方块**（圆角 ＝ 边长 1/8），底色按房间名哈希从 7 组浅色里挑，深色模式压暗一档；
  emoji 居中约 60% 字号，有图片就铺满。组件 `CCSquareAvatar`，聊天页顶上的小头像也用它
- 掉线 / bot 不在 → 头像去色 ＋ 半透明；**静音不调淡头像**（跟掉线分不清），只看铃铛斜杠。没有未读红点
- **灰底白行**：整页和顶部导航同一个灰（`CCChatLook.page`），行是白的，**最后一行底下自己画一条通栏细线**
- 分隔线从文字列起、通到屏幕右边
- 时间中文化 `CCChatTime`：凌晨 / 早上 / 上午 / 中午 / 下午 / 晚上 h:mm、昨天、星期X、M月d日、跨年带年
- 搜索框：放大镜 ＋「搜索」一起居中，聚焦或有字后靠左；按名字筛 bot
- bot 名**首字母大写只改显示**（`CCBotName.display`），列表、状态行、菜单、iPad 标题、重连提示都走它
- **按最后一条消息时间倒序**（跟行上显示的时间同一口径，抽成 `CCChatListRow.lastMessage`，含 `[语音]`），
  没消息的排最后，同时间按原顺序（显式下标兜底）。聊天页顶部小头像的顺序不变
- 预览跳过每轮的「用时 · 步数」行（`isTally`）
- 左滑：静音 / 取消静音、换头像；长按出同样菜单（`ad3a551`，原来方块上双击静音，方块删了就没入口了）
- 右上角描边 ⊕ 下拉：管理房间 / 设置

**聊天页**（`dead573` `b0d3f47` `29dd6c8` `a16341c` `f34ae81` `67009fa` `d010645`）：

- bot 左边头像 ＋ 灰（浅色模式白）气泡，自己右边绿气泡 ＋ 头像，气泡侧边小尖角（`CCBubbleTail`）
- 隔 5 分钟以上插一行时间（今天「晚上 7:20」、昨天、更早「11月24日 下午1:27」）
- 文字消息按房间存本地 JSON（`CCChatHistory`，最近 200 条，按 id 覆盖以兼容流式转写），
  `ChatView` 用本地记录打底再叠当前会话；列表预览也读它
- 导航栏中间一排小头像（`CCChatHeader`）：**单击切到那个 bot、双击静音**；当前那个放大加绿框、其余变小变淡；
  **最多 4 个，当前这个必在**；下面一行小字是当前 bot 的状态
- 右上角 ⋯：黑色、无玻璃底，**就地弹出持久 popover**（`CCChatMenu` + `.presentationCompactAdaptation(.popover)`，与设置页共用 `CCVoiceModeControl`：iOS 只留竖排「默认 / 语音常开 / 头部控制」三档与固定常驻的四手势勾选（非头部控制档置灰保留原状态）+ 真实 HFP/外接麦/引擎就绪状态提示，「低灵敏度」开关留在全局设置页「声音与触感」里；点选当场刷新不收起，点外部才收起；Mac 同为 popover，含默认档说明与诊断入口；「静音」由顶部头像双击/Mac 右键切换，「挂断全部」保留在主界面右下角）
- 上沿硬边：去掉顶部渐隐和 iOS 26 滚动边缘模糊（`scrollEdgeEffectHidden`），导航栏用输入行同色实底 ＋ 0.5pt 细线，
  跟输入行上下对称（宽屏照旧渐隐）

**底部四格标签**（`ad3a551` `837447b` `d18c529` `5785e16`）：

- 聊天 / 房间（`CCRoomListView`）/ 设置（`CloseCrabSettingsView`）/ **挂断**
- 第四格不是一页：选中它时拦下来调 `rooms.endAll()`，标签停在原来那格。连着显示「挂断」（图标红、字同色），
  挂断后显示「连接」
- 不用 iOS 26 的浮动玻璃 `TabView`，自绘贴底扁平栏：`#F7F7F7` ＋ 细线、图标 ＋ 10pt 小字、选中品牌绿
- 设置 / 房间里点「完成」切回聊天（新环境值 `ccDone`；在标签里 `dismiss` 是空操作）
- 房间页勾选大家平等：当前那个也能勾掉（话筒挪到剩下第一个），勾掉最后一个 ＝ 全部挂断（`CCRoomSelection.toggleFree`）

**输入栏**（`e157ff1` `41c5ba5` `413e49b` `29dd6c8`）：

- 整条浅底 ＋ 顶上 0.5pt 细线，底色延到 Home 条下
- 左右 30pt 描边圆圈图标：左边键盘 / 喇叭切换（语音态这一行就是「按住 说话」，`CCTalkBar(flat: true)`），右边 ＋
- 中间 40pt 高、6pt 圆角
- 「常用短句」按钮（微信表情位）：点一句直接发给 bot（同打字那条路）；默认 8 句，左滑删、可排序、能加，存本机
- ＋ 面板（`CCPlusPanel`）：语音通话、重播、静音、独占音频、换头像；照片 / 拍摄占位
- 手机上去掉发送箭头，靠键盘的发送键（Mac / visionOS 保留）

**顺手删掉的**：顶上的房间成员牌 `CCRosterRow`（562 行，`70834e8`，它浮在聊天上压字）、
房间方块右上角的蓝色话筒角标（`8e9dc48`）、开文字框时的波形 / 活脸浮层。
语音发失败时气泡左边的小三角可以点，按原 clip id 重发（`20da976`）。

### 为什么

- 原来的方块行 ＋ 浮层，**一句话在屏幕上出现三遍**（语音气泡、转写行、服务端回显），状态卡和白点压住聊天（`1bdca57`）
- 微信是 Chris 每天在用的心智模型：照抄比自己设计更不需要解释

### Chris 纠正过的点（按时间）

| 时间 | 原来 | 纠正 |
|---|---|---|
| 12-08 06:53 | 底色写死深灰、前景自适应 → 浅色模式字几乎看不见 | `CCChatLook` 改深浅两套（`bb7dbb1`） |
| 12-08 07:04 | 列表右下角悬浮挂断 | 「位置离奇」→ 挪进标签栏当第四格 |
| 12-08 10:12 / 10:23 | ⋯ 带玻璃圆底、染绿、偏大；从底部弹面板 | 黑色 ⋯，就地下拉 |
| 12-08 11:25 | 标签栏染的是气泡浅绿 `#95EC69` | 品牌绿 `#07C160`；气泡色校正为 `#95EC69` |
| 12-08 13:08 | 主界面「跟微信质感差很多」 | 自绘扁平标签栏、白行灰底、搜索框 |
| 12-08 17:07 | 聊天页上沿是模糊边界 | 实色导航栏 ＋ 细线，跟输入行对称 |
| **12-09 09:29** | 09:17 那版把空白处也刷白、最后一行不画线 | 「**就是要露出不一样的地方，不能把背景跟 bot 弄成一个颜色**」→ 灰底白行、最后一行底下要线 |

### 关键文件

`VoiceAgent/Modules/CrabRoomList/Views/CCChatListView.swift`（列表、`CCChatHeader`、`CCChatMenu`、`CCSpeakingAvatar`）、
`CCChatListStyle.swift`（`CCSquareAvatar`、`CCChatTime`、`CCBotName`）、`CCRootView.swift`（两级导航、标签栏）、
`VoiceAgent/Modules/CrabChatUI/Views/ChatView.swift`（气泡、时间分隔、`CCChatLook`、`CCBubbleTail`）、`ChatInputView.swift`、
`CCPlusPanel.swift`（＋ 面板、常用短句）、`CCChatHistory.swift`、`CCRoomSelection.swift`。

### 坑

- **点进聊天页输入行晚出来一截**：标签栏在外层 `VStack` 按 `openRoom` 显隐，推进那一刻外层整块重排。
  改成标签栏用 `safeAreaInset` 挂在列表 / 房间 / 设置各页自己底部，跟列表一起滑走（`5785e16`）。
  之前还露出一块蓝色背景图 —— 背景图在手机上根本没机会露出来，换成实色底（`7667d04`）
- **搜索框左边多出一个「搜索」**：`TextField` 的 prompt 为 nil 时 iOS 拿**标签**当占位字，跟中间盖着的那组撞成两个。
  标签必须是 `EmptyView()`（`267bc61`）
- `CCBubbleTail` 是 `Shape`，要标 `nonisolated`，否则 Shape 一致性跨 MainActor 编译报错（`2e19ada`）
- 主线程原则（Chris 12-08 13:53「凡是会挡 UI 刷新的都不该在主线程」）：录音机预建、聊天记录 / 转写写盘挪到后台串行队列；
  **音频会话 `setCategory` 例外，仍在主线程**（见第七节）（`8abaaab`）
- plain 列表最后一行的系统分隔线不一定画，所以最后一行在行背景底边**自己画**

---

<a name="二每条回复气泡的播放控制"></a>
## 二、每条回复气泡的播放控制

### 做了什么

Chris 12-08 22:29：「前进 / 后退没了；按钮只在最后一条上，前面的都要有、点哪句重播哪句。」（`2104aea`）

- **每条**回复：后退 10 s / 暂停·继续·播放 / 重播 / 前进 10 s，只放图标
- 第五颗「**切到本地**」（`340d000`）：**文件到了 ＋ 这段正在直播 ＋ 还没切过来**三条都满足才显示。
  **2026-12-14 23:57 去掉**（Chris：播放键外的圆角框已表示文件到了）；点后退 / 暂停 / 继续 / 前进照样从远程位置切到本地
- 认段：服务端发回复文字时把 `lk.segment_id` 设成 **`ccr-<fid>`**（`publish_reply_text`），
  App `ChatView.fid(of:)` 去掉前缀就是服务端播放器里那一段的 fid，也是本地音频文件名 `<fid>.m4a`
- 正在放的就是这条 → 能暂停、能拖；不是这条 → 「播放 / 重播」从头放这条
  （本地有文件走本地；没有走 `CCPlaybackRemote.replay(fid:)` → 服务端 `replay` 带 fid）
- 认不出段的老记录（没有 `ccr-` 前缀），只在最后一条上给、作用于当前段
- 手表四角遥控走同一份判断（`CCLocalReplyPlayer.watch*`），手表不加第五颗

### 关键文件

`VoiceAgent/Modules/CrabChatUI/Views/ChatView.swift`（`CCReplyControls`、`fid(of:)`）、`VoiceAgent/Modules/CrabPlayback/Live/CCPlaybackRemote.swift`。

### 坑：本地播放时 ±10 秒灰着、进度条没了、图标不换（同一个根因，`125e46b`）

```swift
// 错：player 是 @ObservationIgnored，为 nil 时短路，room / fid 根本没被读到
func isLoaded(...) -> Bool { player != nil && self.fid == fid && self.room == room }
// 对：只读可观察的 room / fid（它们跟 player 同进同出）
func isLoaded(room: String, fid: String?) -> Bool { fid != nil && self.fid == fid && self.room == room }
```

SwiftUI 的 Observation **只登记 body 里实际读到的属性**。「没装」那一刻短路了，
气泡只登记了 `player`（还是 ignored 的），切本地之后没人通知它重算：`canSeek` 停在 false（两颗 `.disabled`）、
`isLocal` 停在 false（不画本地进度、图标看远程）。

同时把气泡控制从 `ChatView` 的 `@ViewBuilder` 方法（挂在倒置 `LazyVStack` 的 `ForEach` 行闭包里）
**拆成独立 View `CCReplyControls`**：自己的 body 就是观察范围，不靠懒加载行闭包。

另一个口径：「在放」**按听得见算** —— 远程在本端被静音（`speakerDucked`）时远程状态不算在放。

---

<a name="三回复音频推到-app-本地"></a>
## 三、回复音频推到 App 本地（`cc.reply-audio`）

### 做了什么

Chris 12-09 08:10 / 08:13 / 08:16（`340d000`，服务端 `4d96375` `2b5f721`）：

**服务端**：一段回复的 PCM 整段落盘写完（`playback.end()`）、fid 非空、**没被 barge-in 打断**，
才用 ffmpeg 编码，经 LiveKit **字节流**发出：topic `cc.reply-audio`，名字 `<fid>.m4a`，
attributes `fid` / `duration`，`destinationIdentities` ＝ 房间里**所有 app identity**（跟 `lk.chat` 同一个判据 `_app_sender_ok`，即 token 服务签给人的 `voice_assistant_user_*`）。

- 格式：**无损 ALAC**，48 kHz / 立体声 / 16 bit 照落盘 PCM 原样，`+faststart`（moov 前置），约 43 KB/s
- 上限：编码后 > **64 MB** 不发（约 25 分钟）；房间里没 app 不编码；失败只记 warning（旁路）
- 被打断的那段只写了半截，**不发** —— App 那段就一直走远程 RPC

**App**：`CCReplyAudioStore` 收进 `Application Support/CCReplyAudio/<房间>/<fid>.m4a`，**每房间只留最新 20 段**。
每个 `Room` 在 `CCRoomSlot.init` 里 `registerByteStreamHandler` 一次，只收 `<房间>-speaker` 发的。

### 本地 / 远程路由规则（现行）

1. **本地有这段的文件 → 四颗控本地（`CCLocalReplyPlayer`，`AVAudioPlayer`）；没有 → 照旧 `cc.playback.*` RPC。两条路互不影响**
2. 本地出声时，把 `<房间>-speaker` 的远程音轨在**本端** `volume = 0`。
   **不 `set(enabled:)`、不给服务器发 pause / stop** —— 服务器照常往下推，飞书卡片和别的设备完全不受影响
3. **文件到了不自动切。** 正在直播的那段，人点了「切到本地」（或在它上面点任何一颗）才切
4. 本地**暂停或播完 → 立刻把远程那路还回去**（12-09 10:00 定）；继续播再占回来。
   10:19 起「还」这件事交给直播时移决定：有积压先放积压，没有才还（第四节）

### 手动切本地的位置补偿

`handoffIfLive`：**先 RPC 拉一次 `progress`** 拿 `played`（不信轮询缓存，那个最多差 1 秒），
远程在出声的话再加 **RPC 往返时间的一半** —— `played` 是服务端回包那一刻的位置，回包路上这半程远程还在往前播。
在直播段上点 ±10 秒时，在远程位置上再挪 `delta`。补偿量、切换前后位置都记进 `CCPTTTrace`，**只读进度，不发任何控制给服务器**。

### 为什么

- **为什么要本地**：直播那路网不好时断断续续；本地有完整文件，重播 / 拖动不依赖网络和服务端状态
- **为什么不自动切**（Chris 08:16）：怕时间轴对不准，切的那一下卡、回闪或跳一段。先手动用，
  `CCPTTTrace` 里攒够补偿数据再评估能不能自动
- **为什么改无损**（Chris 09:37 真机）：第一版 AAC 单声道 24 kHz 32 kbps，「音质降得厉害」，要「和原来一模一样」，
  不怕容量（只留 20 段）、不怕慢。落盘 PCM 左右声道逐样本相同（TTS 单声道 `tostereo`），ALAC 自带声道去相关，
  立体声跟单声道编出来几乎一样大，所以不另做单声道。实测 29.9 s：PCM 5.7 MB → ALAC 1.30 MB，编码 0.15 s
- **为什么本地暂停 / 播完立刻还远程**（12-09 10:00，`1b27469`）：`a535764` 先做了一版「探测飞书那边点了重播 / 继续，
  就交还远程」（同段位置往回跳 > 2 秒 ＝ 重播、不出声变出声 ＝ 继续）。Chris：**为啥要查服务器信号，恢复原样就行** ——
  本地不放就别占着，远程原来那套（飞书重播 / 继续）本来就不用 App 管。探测逻辑整段删掉，
  「播完了等远程同一段播完再还」（`holdDuckFor`）也不走了

### 关键文件

`VoiceAgent/Modules/CrabPlayback/Live/CCReplyAudioStore.swift`、`CCLocalReplyPlayer.swift`、`CCRooms.swift`（`setSpeakerDucked` / `applySpeakerDuck`）、
`CCPlaybackRemote.swift`（`refresh` 里回调 `remoteDidRefresh`）；服务端 `closecrab/voice/livekit_out.py`（`publish_reply_audio`）、
`discord_voice_sidecar.py`（`_do_speak` 调度）。

### 坑

- **整段读进内存再放**（`AVAudioPlayer(data:)`）：几分钟也就十来 MB，换来「文件被 20 段上限删掉也不影响正在放的」
- `has(room:fid:)` 在 body 里调，**不能在里面懒加载 index** —— body 里改被观察状态会循环重画；index 只在 `register` 和收到新文件时写
- handler 挂一次就够：SDK 2.17.0 的 handler 表跨断线重连保留（`Room.cleanUp` 只 reset 正在收的流），同一 topic 重复注册会抛 `handlerAlreadyRegistered`
- 播完回调异步回主线程，旧段的回调靠 `generation` 认出过期
- 服务端 ffmpeg 要 `stdin=DEVNULL`（`dd6cee8`）：碰终端会 SIGTTOU 挂起整个后台作业

---

<a name="四直播时移缓冲"></a>
## 四、直播时移缓冲（`c06d4b9`）

### 做了什么

Chris 12-09 10:19：本地回放出声期间，bot 那张嘴新说的话**不再打断本地、也不丢**，先存起来；
本地一停就从积压处接着放，追上直播再把远程那路还回去。全 App 一个 `CCLiveTimeshift`，跟本地回放器一样一次管一个房间。

**三个状态**：

| 状态 | 条件 | 远程那路 | 缓冲 |
|---|---|---|---|
| `idle` | 没绑房间 | 原样出声 | — |
| `buffering` | 本地在出声 | 本端静音 | 收到的帧追加进 FIFO |
| `playing` | 本地停了、缓冲非空 | 仍静音 | 用自己的 `AVAudioEngine` ＋ `AVAudioPlayerNode` 按块放，新帧接着追加；**放空 → 回 `idle`、远程复原** |

- 本地停的时候缓冲是空的 → 直接回 `idle`（等于原来的规则：还远程）
- 本地在 `playing` 时又出声 → 时移先停，**已交给播放器还没放完的块退回缓冲头**，一点不丢
- 本地换到别的房间 → 旧房间的积压不要了
- 本地在放的正是远程在推的那段（手动切到本地的直播段）→ 远程那份是重复的，缓冲清掉（`dropDuplicate`）
- 原来 `remoteDidRefresh` 里「新的一段开始就停本地」那条**去掉了**
- 「压不压远程」从此**由时移一处决定**：`CCRoomSlot.setSpeakerDucked` 只是本地回放报告出不出声，真正拧音量的是 `applySpeakerDuck`

**缓冲**：只存说话声 —— 连续静音 > 0.5 s 丢，最多 5 分钟，块长 ≤ 0.2 s，提前排 3 块（够主线程偶尔慢一拍不断音）。

**积压控制条**：聊天页最底下、输入栏上方，有积压才出现：「积压 N 秒」/ 进度（`played / (played + backlog)`）/「最新」。
拖到最右 ＝ 跳到最新：丢掉积压、退出时移、远程复原，本地正出声也停掉。

### 为什么远程静音了还录得到（读过 client-sdk-swift 2.17.0 ＋ WebRTC M150 源码）

- `RemoteAudioTrack.volume` → `RTCAudioSource.volume` → `AudioRtpReceiver::OnSetVolume` →
  `AudioReceiveStreamImpl::SetGain` → `ChannelReceive::SetChannelOutputVolumeScaling`，**只存一个增益**
- `RemoteAudioTrack.add(audioRenderer:)` 挂在 sink 上，数据来自 `ChannelReceive::GetAudioFrameWithInfo` 里的
  `audio_sink_->OnData`，源码注释原话「Pass the audio buffers to an optional sink callback, **before applying scaling/panning**」，
  增益在它**后面**才乘

⇒ 音量拧到 0 只影响混进扬声器那一份，renderer 拿到原幅度。
**不能用 `set(enabled: false)`**：那会让服务端停发，renderer 也就没帧了。

### 为什么是这个设计：否掉的「按消息分段排队」

12-09 上午先提的是**按消息分段**：服务器另推一份无损原始音频，App 按消息编号拼成缓冲，
每条从哪开始到哪结束清清楚楚，轮到哪条播哪条，气泡上再标「未播、已缓冲几秒」。
Chris 否掉：**复杂度超标、容易失控，不这么做**。他自己提的是直播播放器的「时移」——
一个不分消息的公共 FIFO，播完接着播积压，拖到最右回直播。上线后评价「非常好的人性化优化」。

教训（已记进 memory `feedback_simple-design-over-clever`）：方案里一出现「靠轮询猜状态」「按段归属」，
先停下找业界现成的简单心智模型（直播缓冲、微信语音连播）。同一上午被否的还有第三节那条「探测飞书信号」。

### 关键文件

`VoiceAgent/Modules/CrabPlayback/Views/CCLiveTimeshift.swift`（466 行，含 `Recorder`）、`CCLocalReplyPlayer.swift`、
`CCRooms.swift`（`applySpeakerDuck`、`enforceMute` 里 `trackAppeared`）、`VoiceAgent/Modules/CrabChatUI/Views/ChatView.swift`（积压条）。

### 坑

- **静音帧会撑满积压**：服务端在 bot 不说话时不发包，但 WebRTC 照样每 10 ms 拉一帧（没包就是全 0）。
  不丢长静音，「积压」会被空白撑满、永远追不上 —— 所以有 `maxSilence = 0.5`
- 帧格式：每 10 ms 一帧，`RTCAudioRendererAdapter` 包成 **Int16 交错**的 `AVAudioPCMBuffer`（1 或 2 声道，采样率 ＝ 混音器输出率），
  经 SDK `MulticastDelegate` 串行队列送来
- `player.stop()` 也会触发已排块的完成回调，靠 `generation` 认出过期的
- 重连会换音轨对象：新出现的 `<房间>-speaker` 音轨要补挂 renderer（`trackAppeared`）
- 音频会话不碰，`AVAudioEngine` 就在 `CCAudioSessionPolicy` 管着的那个会话里出声

---

<a name="五说话动效"></a>
## 五、说话动效：绿框 ＋ 金属柱子

### 做了什么（`125e46b` `a535764` `c06d4b9`）

- **金属柱子找回来**：原组件就是 `CCVoiceBars`（09-15 `28bd5f5` 自接表头、`bea382f` 两条 bot 音轨都喂、
  10-05 `d7fb619` 换成跟活脸同款金属材质），原来接在 `CCRoomTileRow.face`；微信化改版换 `CCSquareAvatar` 时**只留了绿框，柱子丢了**。
  新增 `CCSpeakingAvatar`：说话时头像底色上一排身份色金属柱子，不说话显示原头像；接在会话列表头像和聊天页顶部小头像
- **保持 1 秒**：`CCRoomSlot.speakingShown` ＝ `isSpeaking` ＋ 保持。变真立刻变真，变假要连续 1 秒没声音。
  先做的 0.3 秒（09:43）不够 —— 短句之间常隔 0.5 秒，还是来回闪，09:56 改 1 秒。绿框、放大、柱子、`CCRoomTileRow` 的圈都用它
- **本地 / 时移也亮**：`CCRoomSlot.updateSpeaking` 合并四路：

  ```
  本地回放在说 || 时移在说 || 语音助手 agentState == .speaking || bot 参与者 isSpeaking（被本端静音的 <房间>-speaker 不算）
  ```

  本地 / 时移的 `isSpeaking` 按 **LiveKit SFU 默认门槛**算：-35 dBov、400 ms 窗口里超门槛 ≥ 40%；
  柱子电平用 `CCVoiceMeter` 同一个 -50…0 dB → 0…1 映射。本地回放读 `AVAudioPlayer` 电平，时移在主混音器上 tap
- `CCVoiceBars` 加 `localRoom`：本地装着这个房间的段时不挂远程渲染器，改吃本地电平
- 锁屏卡片的「在说话」也认本地播放、不认被静音的远程

### 为什么

直播时绿框全靠服务端活跃说话人检测；本地播放（尤其重播旧段）远程根本不推，所以不亮。
「被静音的远程不算」是因为本地暂停时远程还在推 —— 不排除的话绿框照闪。

### 关键文件

`VoiceAgent/Modules/CrabAppShell/Views/CCRooms.swift`（`updateSpeaking`、`speakingShown`、`speakingShownHold`）、`CCVoiceBars.swift`、
`CCChatListView.swift`（`CCSpeakingAvatar`）、`CCLocalReplyPlayer.swift`（`meterTick`）、`CCLiveTimeshift.swift`、`CCLiveActivity.swift`。

### 坑

- 表头 / 进度循环**只在出声时跑**（100 ms 一拍，`played` 每 0.2 s 写一次），暂停 / 停 / 播完即收；
  播放器被系统打断自己停了也要同步成暂停
- `CCRooms.swift` 里 `updateSpeakingShown` 上面的注释还写着「0.3 秒保持」，值已经是 1000 ms，以常量为准

---

<a name="六处理中卡片"></a>
## 六、处理中卡片（`f2f77e5`）

### 做了什么

Chris 12-09 08:2x：「一发消息就要看到服务器在干活，像飞书那样弹个卡片一直刷。」

- `CCWorkingCard`：转圈 ＋「处理中 · N 秒」，下面滚最近 4 条 `cc.bot.step`，新的从底下推上来、旧的往上淡出；
  没有流水时显示本轮任务 / 此刻动作。**在等人**（`wait` 非空）时转圈换橘色举手，卡片不收
- 挂在聊天列表最底（bot 头像 ＋ 同一套气泡），出现时滚到底；忙 → 不忙时淡出
- 忙 → 不忙时把「用时 X 秒 · N 步」写进 `CCChatHistory`（id `cct-<毫秒>`，`kind = tally`）——
  **聊天页没开着也会记**；画成居中小灰字，不挂播放控制，`lastAgentID` 跳过它，列表预览也跳过它

### 关键文件 / 坑

`VoiceAgent/Modules/CrabChatUI/Views/CCWorkingCard.swift`、`ChatView.swift`、`CCBotStatus.swift`（`busySince`、`roundSteps`、`stepSeq`）、`CCChatHistory.swift`。

- `busySince` 按协议里的 `sec` **倒推**，重进页面不归零
- `CCChatHistory.Line.kind` 是可选字段（缺省 nil），老数据照样解

---

<a name="七按住说话与音频会话"></a>
## 七、按住说话与音频会话

### 7.1 按住说话改成「录一段发给 bot」（12-07）

Chris 12-07：「按住就录音，松手就发送，直接发给 bot。跟飞书直接推语音走同一条路。」（`771387e`，服务端 `987bbd6`）

- `CCVoiceNote`：按住用 `AVAudioRecorder` 录 m4a，松手经 LiveKit 字节流 `sendFile`，topic `cc.voice`，只发给 `<房间名>-speaker`；
  服务端走飞书语音同一个 STT，`[channel: voice]` 注入
- 录音参数 16 kHz → **48 kHz 单声道 AAC 64 kbps**（`7c956d3`，120 秒约 0.96 MB，离服务端 5 MB 上限很远）
- 手指一接触就开录：iOS 上说话条用 UIKit 触摸层 `CCTouchPad`（不经 SwiftUI 手势识别），**按下同一帧变绿 ＋ medium 震**，不等 `record()` 返回
- **松手后多录 200 ms**（先 400 ms，Chris 17:32 定 200 ms），尾音不被截
- 上滑取消（手机 60 pt，0.8 回差防闪）；**多短都发**（0.5 秒误触门槛已删），空文件 / 超大才拦
- 「我」的语音气泡：本地留原声可回放（`CCVoiceClips`，每房间 20 条，跨重启），
  转写由服务端 `cc.voice.transcript` 按 clip id 回传、**写进同一个气泡**（不再挂一行在下面），`.json` 跟录音同 id 存，跨重启保留
- 回前台按了没反应（`408f0bd`）：不再要求房间此刻连着（先录，松手等连上最多 15 秒再发）、发送中也能按下一句、`sendFile` 套 15 秒上限
- AirPods（独占模式）：捏一下 ＝ 开 / 停录音，捏两下 ＝ 暂停 / 继续，捏三下 ＝ 重播（`CCVoiceNoteRules.headsetAction`）
- 每一步毫秒打点进 `CCPTTTrace`（os.Logger subsystem `com.higcp.closecrab`、category `ptt`，也进诊断页）

**静音判定的来回**（值得记）：客户端先后试过绝对电平门（-40 dBFS）、`measurement` 模式关 AGC、相对起伏 10 dB，
都被手机自动增益搅乱。Chris 16:29 拍板：**客户端完全不判静音，录到什么都发**，交给服务端 chirp_3（静音返回空）。
理由：误拦一句话比多发一段静音糟（`ab675a5`）。

### 7.2 三档语音模式（2026-12-27 17:08 最终规格）

> **2026-12-27 17:08 最终定案**：设置「声音与触感」和房间「⋯」菜单改用递进式三选一分段选择器（`CCStore.voiceMode`，默认「**默认模式**」），Mac 端仅展示实际可用的「默认模式」：
> 1. **默认模式**：不常开麦，界面按住说话用手机麦；头部手势不触发任何动作，仅记日志。
> 2. **语音常开**：麦一直待命（未插外接麦用耳机麦 HFP；插外接麦用外接麦、耳机留 A2DP 出声且物理静音键即说话键；插外接麦时默认模式自动切入语音常开，已在头部控制则不动，拔掉恢复原档）；头部手势同样仅记日志。
> 3. **头部控制**：包含语音常开的全部行为，并在选择器下方展开四个独立可勾选并分别持久化的手势按钮（默认全勾）：**点头**（开始/发送说话，沿用 ≤800ms / amp≤0.20）、**摇头**（跳过当前音频）、**摆头**（选推荐项 `opts[0]`）、**画圈**（上左下右重播）；取消勾选的仅记日志。
>
> 升级迁移：原开着「无手模式一」⇒「头部控制」（四手势全勾）；原只开着「独占音频」⇒「语音常开」；两个都没开 ⇒「默认模式」。

原来的「耳机控制」开关曾改名「独占音频」（`57e9dac`，代码里仍叫 `headsetControl`）。Chris 12-07 19:06 拍板：
**两种模式跟锁屏 / 前后台完全无关，App 不自行切换会话，都常驻可录会话，按下只剩 `record()`**（`238412b`）。

| | 独占（开） | 共享（关） |
|---|---|---|
| 会话 | `voiceNoteResident`：playAndRecord，**不混音** | `voiceNoteTransient`：playAndRecord ＋ `mixWithOthers` |
| 锁屏卡片 / 耳机按键 | 有（不混音才有资格当 Now Playing） | 没有 |
| 录哪个麦 | 跟着输出走：蓝牙耳机用耳机麦（HFP / iOS 26 `bluetoothHighQualityRecording`），外放用机身麦 | **只用机身麦**；蓝牙耳机待在 A2DP 高音质放、不被抢（`9be7262`） |
| 后台按住说话 | 能（靠后台挂麦） | 不能 |
| 代价 | 别的 App（飞书语音输入法）用麦会慢 | — |

两种模式下麦克风都只在按住说话时才采集（类别是 playAndRecord ≠ 输入在跑）。

### 7.3 后台挂麦 `CCBackgroundMic`（`030ef47` `af14c16` `6e51eab`）

- **iOS 不让后台 App 新开录音**：后台调 `AVAudioRecorder.record()` 直接返回 false，连错误都不给（12-08 12:10 实测，手表显示「录音机起不来」）
- 只能「继续用」：场景进 `.inactive`（切后台第一步，此时还算前台）就起 `AVAudioEngine` 输入 tap 挂着；按下把 tap 进来的缓冲写成 m4a；
  回 `.active` 停（正在录的录完再停）。只在独占模式开，**代价：后台时橙点常亮**
- 打断结束、`AVAudioEngineConfigurationChange` 后自动重挂；按下时发现没在跑就地重挂（tommy 查到两次打断后引擎停了没挂回）
- 后台一段最长 **30 秒**（前台 120 秒）：后台是捏一下开、再捏一下停，第二下没捏上会把旁边谈话一直录进去
- 独占关着、App 在后台：直接失败并说明「打开独占音频才能用」，不再假装在录（`4831fb9`）

### 7.4 提示音（`f6ca9f3` → `70fb583`）

- 开录（`phase = .recording` 那一刻，前台录音机 / 后台挂麦两条路都算）一声 **Tink**，发送成功一声 **SentMessage**（iMessage 的「咻」）
- 用 `AVAudioPlayer` 在 PlayAndRecord 会话里放 `/System/Library/Audio/UISounds` 里的文件，找不到才退回系统音
- 原因：`AudioServicesPlaySystemSound` **跟静音键走**，Chris 手机开着静音，装好后一声没听到
- 耳机遥控原来收到命令就先响一声（录音机还没起来），挪掉；结束音也去掉，以发送音确认

### 7.5 关通知和灵动岛提醒（`028a4ed` `6f5c6f3`）

Chris 12-08 20:00：「灵动岛每回嘣一下变巨大、没用，不要弹通知。」

- 实时活动更新不再带 `AlertConfiguration`（卡片内容照常静默更新）
- `CCAskNotifier` 的「bot 在等你」系统通知关掉（`notificationsOn = false`），选项在 App 快捷回复和手表竖条上点。
  在这之前一步：手表 App 开着时手机不发这条通知（会镜像到手表盖住大按钮）

### 关键文件

`VoiceAgent/Modules/CrabVoiceInput/Views/CCVoiceNote.swift`、`CCVoiceNoteRules.swift`（纯 Foundation，有单测）、`CCHoldToTalk.swift`（`CCTalkBar`）、
`CCTouchPad.swift`、`CCVoiceClips.swift`、`CCAudioSessionPolicy.swift`（`exclusiveExplanation`、`followOutputForInput`）、
`CCBackgroundMic.swift`、`CCHaptics.swift`、`CCNowPlaying.swift`、`CCPTTTrace.swift`、`CCAskNotifier.swift`、`CCLiveActivity.swift`。
测试 `Tests/CCVoiceNoteRulesTests.swift`、`Tests/CCWatchVoiceTests.swift`。

### 坑

- **共享模式按下要 4 秒**：`setCategory(Playback → PlayAndRecord)` 实测卡 3.89–3.95 s，松手切回又卡 2.15–2.54 s，
  期间松手会录出 0 秒（tommy 实测，`fbd043d`）。根治是常驻可录会话（7.2），不是挪线程
- **回前台主线程卡 2–4 秒**：观察者判断要不要重设类别时连 `categoryOptions` 一起比，而系统读回来的选项**会被规整**
  （路由不支持时去掉 `bluetoothHighQualityRecording`），每次都判成「变了」重设一遍。改成**只比类别和模式**（`29d6382`）
- **会话操作挪后台队列又撤回**（`97bfef9` `ea21c9c`）：Chris 12-07 20:11「真变了需要重设时，没设好就该等，挪到后台反而状态不确定」。
  现在会话操作全在主线程同步，靠「真变了才重设」把次数压下来
- 录音期间 iOS 默认压掉触感和系统声音：要 `setAllowHapticsAndSystemSoundsDuringRecording(true)`，否则变绿那一下不震（`3718dcd`）
- `bluetoothHighQualityRecording`：iOS 26+；可跟 `allowBluetoothHFP` 同开（HFP 是退路）；只在 mode `.default` 下生效；欧盟暂不支持。
  走 HFP 时麦克风本身只有窄带，编码开到 48 kHz 也救不回来
- 录音机预建只建对象、**不 `prepareToRecord`**，免得输入链路常开、橙点常亮

---

<a name="八手表-app"></a>
## 八、手表 App

### 做了什么

**录音路线来回了一次**：12-07 先做手表本地录（`a45db18`），晚上改成纯遥控手机说话条（`7080eb0`），
12-08 16:30 Chris 定**改回手表自己录、手机只转发**（`0cd4c30`）：不管手机独占还是共享，手表自己开麦录、发到当前房间 bot。
手机 `CCWatchLink.relayVoice` 转发时带 clip id，转写能挂回手机聊天气泡；手表录的那段也挪进手机聊天框原声里。

**传输**（`b9311bf` `df632ab` `1f0bd89`）：

1. **快通道**：≤ 60 KB 时整段塞进 `sendMessage` 实时消息（秒到）。手表录音为此改 16 kHz / 24 kbps（约 3 KB/s，20 秒内都走快通道）
2. **短重试**：失败先 1 秒间隔最多重试 3 次，通道一恢复立刻重发
3. **兜底**：都不行才退 `transferFile`（后台慢传，常常 30 秒都没送到）
4. **手机按 clip id 去重**：`relayVoice` 记最近 50 个 id —— tommy 实测同一段快通道已送到并转写，手表却超时又走 `transferFile` 补送，bot 收到两条一样的话
5. 手表松手后 20 秒没收到手机回话就提示「手机没回话」回待机（修卡在「发送中」）

**界面**（`4831fb9` `33a5b1f` `676a690` `a0cca80` `6f5c6f3` `69bf881`）：

- **四角遥控**：左上倒退 10 s、右上前进 10 s、左下暂停 / 继续、右下重播（协议 `playToggle / replay / seekBack / seekFwd`，手机照当前房间播放器执行，走第二节同一份本地 / 远程判断）
- 布局：系统工具栏四角位（时间留正中），钮标签 44pt / 图标 19pt，大按钮占满中间；深色渐变底，常亮暗屏整体压暗；大按钮径向渐变 ＋ 顶部高光 ＋ 同色光晕
- **波形 ＋ 计时**（学系统语音备忘录）：录音时开电平（只画、不判静音），每 50 ms 取一次留最近 40 个，大按钮两侧画红色波形、最新在外侧往里流；按钮里显示 `00:06.9`
- **竖条选项**：bot 等你回话时（如「讲下一个 / 再细讲」），大按钮左右两侧竖长条、竖着写字，点了直接回。手机每秒对一次当前 bot 的 `CCQuickReply.choices`，变了推给手表（`qt` / `qs`），手表点了发 `quick`
- **120 秒连接宽限**：watchOS 熄屏 / 退后台时 `WCSession` 会报不可达，属正常；界面改成「两分钟内连上过就算连着」，**真发送时仍按当时真实可达性判**
- 加了 App 图标（手表 target 原来没有资源目录）

### 关键文件

`CloseCrabWatch/CloseCrabWatchApp.swift`（录音、快通道 ＋ 重试、宽限）、`CloseCrabWatch/CCWatchTalkView.swift`（布局、波形、竖条）、
`VoiceAgent/Modules/CrabWatchLink/Live/CCWatchLink.swift`（转发、去重、选项推送、遥控执行）、`CCWatchProtocol.swift`。

### 坑

- **`WCSession` 实时通道时通时断**，碰上断的那一下约 6 秒才报错；原来一报错就退 `transferFile` 排队，所以慢（tommy 12-08 18:0x）
- 快通道 ＋ 兜底 ＝ **至少一次**投递，接收端必须去重
- `isFrontmostTimeoutExtended` 在 watchOS 26 **不存在**（编译报错，`6f2f1ef`），延长前台只能靠用户设置「返回时钟 → 返回 App」
- 手表自排上排那版把时间挤走、角上钮没变大反把大按钮压小 —— 退回工具栏四角位（Chris 12-08 17:17）
- `Canvas` 闭包里不能引用 MainActor 静态量（`b77a4ec`）

---

<a name="九服务端closecrab"></a>
## 九、服务端（CloseCrab）

服务端接口的权威表是 CloseCrab 的
[`docs/livekit-cross-end-contract.md`](https://github.com/yangwhale/CloseCrab/blob/main/docs/livekit-cross-end-contract.md)
（`cc.voice` / `cc.voice.transcript` / `lk.transcription` / `cc.reply-audio` 都登记在那）。这里只记 App 侧要知道的结论。

### 9.1 `cc.voice` 收语音 ＋ STT（12-07）

- `livekit_out._register_voice_stream` / `_deliver_voice`：只收 app identity，按 stream id 去重，512 B ～ 5 MB；
  在飞书 loop 里用频道自己的 STT 转写，飞书回显一行（**不挡注入**，省约 0.85 s），`inject_synthetic_text(..., voice=True)` 注入
- 结果按 clip id 经 `cc.voice.transcript` 只回给发送方：`ok / no_voice / failed`。
  没人声：飞书写一行、不念；真失败：念一句让 App 听得见
- STT 换 **chirp_3**（`us`）当不编造的引擎：Gemini 会把静音和 AGC 底噪「转写」成整段解说词，而且总围着 prompt 里举例的术语转
  （prompt 里的术语例子也删了）；chirp_3 静音 / 白噪声返回空。`asia-southeast1` 的 chirp_3 cmn-Hans-CN 已返回 403，默认区改 `us`
- 最近 20 段 App 录音归档到 `~/voice-regression/audio/app-<日期>/`，供复盘

### 9.2 静音判定门槛 8 → 4 dB（`e7deb29`，12-09 08:20）

`closecrab/utils/stt.py` 在调 STT 之前有一道能量门：20 ms 帧，p95 帧能量 ≥ -45 dBFS **且** p95 − p10 ≥ `VOICE_MIN_DYNAMIC_DB` 才算有人声。

- 12-09 08:17 / 08:19 实测：Chris 在嘈杂环境说话，底噪很响（p10 约 -22 dBFS），两段正常说话的起伏只有 **7.4 / 7.6 dB**，被 8 dB 门槛判成「无人声」直接丢
- 降到 **4 dB**：仍高于稳态噪声的 1–3 dB；真没人声时 chirp_3 会返回空，这道门只是省一次调用

### 9.3 回复文字回显（`publish_reply_text`，`1a40131`）

负责人 12-07：聊天框里只有自己的语音条，看不到 bot 回了什么。一条完整回复（有 fid）开播时，**剥掉情感标签**后经
`lk.transcription` 发给房间里所有人，attributes `lk.segment_id = "ccr-<fid>"`、`lk.transcription_final = "true"`。
工具提示音那一档不发。**这个 `ccr-<fid>` 就是第二节气泡认段、第三节对音频文件的钥匙。**

另：12-07 带 clip id 的新版 App 不再收「我说的话」的 `lk.transcription` 回显（转写已经写进自己的语音气泡，再回显是同一句两遍），老版照旧（`d2603bb`）。

### 9.4 `cc.reply-audio`

见第三节。服务端文件 `closecrab/voice/livekit_out.py`（`publish_reply_audio`、`_reply_audio_ffmpeg_cmd`），测试 `test_reply_audio.py`
（ffprobe 核 codec / 采样率 / 声道 / 位深，解码回 s16le 跟源逐字节一致）。

---

<a name="mac-同步"></a>
### 文字先到、声音后补（2026-12-14 起）

原来的设计是「字随声出」：服务端在这段回复**开播**时才发文字。服务端说话队列是串行的，前面一段 TTS 卡住，
后面几轮的回复文字全被压着 —— 12-14 15:30 那段卡了 258 秒，Chris 后面三条消息的回复在 App 里一条都没出来。

现在：
- **文字一生成就上屏**：服务端播放器收下这段的那一刻就发 `lk.transcription`（`ccr-<fid>`），紧挨着之前先发
  数据包 `cc.reply.meta {fid, queued, log}`。
- **声音照旧按顺序排队**，补进同一个气泡：排队期间气泡的播放控制位画「⏳ 待播」（`CCReplyMeta.isPending`），
  轮到它（`cc.playback.progress` 的 fid 对上）或整段音频到了（`cc.reply-audio`）换回四颗按钮。
  服务端那段要是被丢了（打断 / 合成失败），10 分钟后「待播」自己撤掉、回到普通的「播放」（点了走 `cc.playback.replay` → 不行再 `cc.audio`）。
- **回复属于哪一轮由服务端明说**（`cc.reply.meta.log`，补拉行也带 `log`），步骤图标和角标按它挂
  （`CCTurnSteps.assign(explicit:)`）；没明说的老行才按先后猜。三个任务叠在一起时三条回复各挂各的角标。

## 附：同步到 macOS（12-09 11:10 起）

Chris 12-09 11:10：「手机 App 上的改动都同步到 MacBook 的 CloseCrab App 上去。」**本机 Linux 编不了，未经 Xcode 验证。**

- 布局照微信 Mac 版两栏（`CCRootView.macChatLayout`，`#if os(macOS)`，**iPad 宽屏仍走 `wideLayout` 不变**）：
  左栏 `CCChatListView`（加 `selected` 选中灰行、搜索框右边一颗「＋」：管理房间 / 设置 / 连接·挂断全部），
  右栏聊天页（`page(chat: true, inlineQuickReply:)`，`.id(房间名)` 换 bot 整页重建），标题栏放 `CCChatHeader` ＋ `CCChatMenu` ＋ 原来的三颗。
- Mac 也去掉开屏选 bot 页、启动自动连一次（`usesChatList`）；原底部说话条 ＋ 控制栏不再出现；⌘T「显示字幕」变灰。
- `CCChatHeader` 在 Mac 上不挂双击静音（会拖慢单击，09-21 侧栏否过），改右键；头像和状态并排；「⋯」菜单去掉「独占音频」（`CCAudioSessionPolicy` 只有 iOS）。
- 常用短句接进 Mac 输入行（`CCPhrasesSheet` 放开到 macOS，行尾垃圾桶代替左滑删）。
- 回复音频本地缓存 / 本地播放 / 五颗控制 / 时移 / 说话动效 / 处理中卡片本来就是跨平台代码，Mac 直接用；「切到本地」图标在 Mac 上是笔记本。
- 没搬：后台挂麦、手表、灵动岛 / 锁屏卡片、底部四格标签栏、手机样式按住说话、＋ 面板、独占 / 共享音频。

### 12-09 重做：照微信 Mac 版截图三栏（上面那版两栏被否）

Chris：「这个是微信的 MacBook 页面，你再看看你做的那个，你是认真的吗？」照截图逐项重做，实现集中在
`CCMacChatLayout.swift`（整份 `#if os(macOS)`），**iOS / iPad 布局不动**：

- 窗口 `.windowStyle(.hiddenTitleBar)`，最小 900 × 600；三栏 = 60pt 图标栏 ｜ 250pt 会话列表 ｜ 聊天页。
- 图标栏（`CCMacRail`，#E3E3E3，红黄绿浮在顶上）：我的头像（无用户头像，默认灰底人形方块）、聊天（绿实心气泡）、
  房间（弹管理房间 sheet / ⌘K）、设置（⌘, 窗口），最底部挂断全部 / 连接（原「＋」菜单里那条挪到这）。
- 会话列表（`CCMacChatList`，#EEEEF0 底，行无白底）：搜索框左对齐 ＋「⊕」（管理房间 / 设置）；行 36pt 方块头像、名字 14、
  时间 11、预览 12、铃铛斜杠、淡分隔线；选中行整行 #16AB71 绿、**白字**（截图如此）；金属竖条 ＋ 绿框保留；右键静音 / 换头像。
- 聊天页：标题栏（`CCMacChatHeader`）只有左边 bot 名 ＋ 右边语音通话、⋯（⋯ 里加了「诊断」）；去掉小头像条和状态字。
  底 #FAFAFA，对方气泡 #EEEEF0，我的 #95EC69 右侧带头像，字 14；五颗播放键缩到 12pt。
- 输入区（`CCMacComposer`）：底部一整块圆角描边大框，约占窗口高 1/4（`containerRelativeFrame`，最少 140）；
  `NSTextView` 包一层，回车发送 / Shift+回车换行 / 输入法拼字时回车归输入法；下面一排：常用短句（笑脸）、按住说话麦克风
  （同一套 `CCVoiceNote`）、右下角「发送」（空灰、有字变绿）。不自动抢焦点（否则窗口内按住空格说话失效）。

<a name="十提交索引"></a>
## 十、提交索引

时间 HKT。

### agent-starter-swift

| hash | 时间 | 一句话 |
|---|---|---|
| `771387e` | 12-07 15:00 | 按住说话改成录一段 m4a 发给 bot（`cc.voice`） |
| `a45db18` | 12-07 15:13 | 手表大按钮也改按住录、经手机发 bot |
| `f3c9f13` | 12-07 15:22 | 整段静音不发 ＋ 上滑取消 |
| `bef4b5a` | 12-07 15:45 | 静音判定防 AGC：measurement 模式 ＋ 相对起伏 |
| `238d5de` | 12-07 16:29 | 会话预热 ＋ 分步毫秒日志 `CCPTTTrace`；去掉 measurement |
| `ab675a5` | 12-07 16:30 | 客户端不再判静音，交给服务端 |
| `51c1943` | 12-07 16:32 | 前台常驻 playAndRecord，按下只做 `record()` |
| `0c94b41` | 12-07 16:34 | 常驻会话绑「耳机控制」开关 |
| `3e6517c` | 12-07 16:43 | 用正在听的设备的麦（AirPods 耳机麦 / 外放机身麦） |
| `3718dcd` | 12-07 17:02 | 各状态加触感，录音期间允许触感 |
| `fbd043d` | 12-07 17:15 | UIKit 触摸层一接触就开录；多短都发 |
| `4070530` | 12-07 17:25 | 松手多录 400 ms |
| `7c956d3` | 12-07 17:39 | 聊天框回放自己原声；48 kHz / 64 kbps；松手多录改 200 ms |
| `9d36f92` | 12-07 17:50 | 按下同一帧变绿 ＋ 震；手表录音进手机聊天气泡 |
| `7080eb0` | 12-07 18:06 | 转写挂气泡；手表改纯遥控；AirPods 捏一下开关录音 |
| `fdbae61` | 12-07 18:41 | 会话只跟开关绑定，不跟前后台变 |
| `57e9dac` | 12-07 18:52 | 「耳机控制」改名「独占音频」 |
| `238412b` | 12-07 19:08 | 两种模式都常驻可录会话 |
| `408f0bd` | 12-07 19:46 | 回前台按了没反应：不要求房间连着、发送有上限 |
| `29d6382` | 12-07 20:06 | 只比类别 / 模式，不比被规整的选项；自愈挪出主线程 |
| `97bfef9` | 12-07 20:12 | 撤回挪出主线程，保留「真变了才重设」 |
| `ea21c9c` | 12-07 20:12 | 按下 / 松手 / 切开关的会话操作也回主线程 |
| `cd1c752` | 12-07 20:13 | 注释同步 |
| `70834e8` | 12-07 22:51 | 删顶上房间成员牌 |
| `1bdca57` | 12-07 22:52 | 聊天去重、不再遮挡 |
| `20da976` | 12-07 23:02 | 发失败的语音点三角按原 id 重发 |
| `8e9dc48` | 12-07 23:03 | 去掉房间方块蓝色话筒角标 |
| `e157ff1` | 12-07 23:06 | 转写跨重启保留；说话条并进输入行 |
| `42c8b10` | 12-07 23:22 | 微信式两级：会话列表 → 全屏聊天 |
| `dead573` | 12-07 23:30 | 气泡头像、回复存本地、标题去重 |
| `b0d3f47` | 12-07 23:31 | 照微信参考图细调：配色、尖角、时间分隔 |
| `2e19ada` | 12-07 23:55 | `CCBubbleTail` 标 nonisolated |
| `ad3a551` | 12-08 00:11 | 列表左滑静音 / 换头像；底部标签栏 |
| `f1126db` | 12-08 00:12 | NowPlaying 关键状态打进 `CCPTTTrace` |
| `29dd6c8` | 12-08 01:06 | 导航栏小头像（单击切换、双击静音）；＋ 面板 |
| `bb7dbb1` | 12-08 06:54 | 配色跟随深浅色 |
| `a16341c` | 12-08 06:55 | 当前头像放大加绿框；列表右下角挂断（后挪走） |
| `f34ae81` | 12-08 06:56 | 小头像最多 4 个 |
| `837447b` | 12-08 07:05 | 挂断挪进标签栏第四格 |
| `41c5ba5` | 12-08 07:13 | 输入行照微信尺寸重排 |
| `413e49b` | 12-08 07:38 | 常用短句按钮 |
| `920f863` | 12-08 10:13 | ⋯ 改微信样式 |
| `67009fa` | 12-08 10:24 | ⋯ 就地下拉菜单 |
| `a63a499` | 12-08 11:26 | 品牌绿 `#07C160`；「完成」切回聊天 |
| `69bf881` | 12-08 11:42 | 手表 App 图标 |
| `5e377a3` | 12-08 11:58 | 房间勾选平等；去掉开屏选 bot 页，启动自动连 |
| `030ef47` | 12-08 12:13 | 后台挂麦 `CCBackgroundMic` |
| `d18c529` | 12-08 13:09 | 首页照微信重做：扁平标签栏、白行、搜索、⊕ |
| `7667d04` | 12-08 13:51 | 去背景图改实色底 |
| `8abaaab` | 12-08 13:53 | 录音机预建、写盘挪出主线程 |
| `5785e16` | 12-08 14:14 | 标签栏挂到各页底部，修输入行晚出来 |
| `4831fb9` | 12-08 14:33 | 手表修卡「发送中」、四角遥控 |
| `af14c16` | 12-08 14:52 | 后台挂麦被打断后自动重挂 |
| `6e51eab` | 12-08 15:27 | 后台录音最长 30 秒 |
| `f6ca9f3` | 12-08 15:28 | 开录 / 发送两声提示音 |
| `c6df07c` | 12-08 15:29 | 发送音换 Tink |
| `85f8676` | 12-08 15:30 | 开录 Tink、发送 iMessage 咻 |
| `70fb583` | 12-08 15:35 | 提示音走 `AVAudioPlayer`，静音模式也响 |
| `9be7262` | 12-08 16:07 | 共享模式只用机身麦，耳机继续 A2DP |
| `0cd4c30` | 12-08 16:32 | 手表改回自己录，手机只转发 |
| `b9311bf` | 12-08 16:44 | 手表走快通道（`sendMessage` 带数据） |
| `33a5b1f` | 12-08 16:59 | 手表重新排版；熄屏不再显示没连上（120 s 宽限） |
| `676a690` | 12-08 17:00 | 手表波形 ＋ 计时 |
| `b77a4ec` | 12-08 17:01 | 手表波形编译修复 |
| `d010645` | 12-08 17:07 | 聊天页上沿硬边 ＋ 细线 |
| `a0cca80` | 12-08 17:17 | 手表退回工具栏四角布局 |
| `df632ab` | 12-08 18:07 | 手表快通道短重试 |
| `1f0bd89` | 12-08 18:57 | 手机按 clip id 去重手表语音 |
| `6f5c6f3` | 12-08 19:58 | 手表竖条选项；手表开着时手机不发通知 |
| `028a4ed` | 12-08 20:01 | 关通知、灵动岛不再展开提醒 |
| `6f2f1ef` | 12-08 20:12 | 去掉不存在的 `isFrontmostTimeoutExtended` |
| `2104aea` | 12-08 22:31 | 每条回复气泡四颗播放键，按 fid 认段 |
| `340d000` | 12-09 08:21 | 回复音频存本地（20 段），本地有就本地放；第五颗切到本地 |
| `f2f77e5` | 12-09 09:21 | 处理中卡片 ＋「用时 · 步数」行 |
| `d8395c5` | 12-09 09:23 | 会话列表精修：方块头像、中文时间、搜索居中 |
| `99e5a78` | 12-09 09:29 | 改回灰底白行，最后一行画线（Chris 纠正） |
| `125e46b` | 12-09 09:49 | 本地播放控件修复；本地也亮绿框；金属柱子找回；按最后消息排序 |
| `267bc61` | 12-09 09:53 | 搜索框多出「搜索」占位字 |
| `a535764` | 12-09 09:57 | 说话保持 0.3 → 1 秒；探测飞书动作交还远程（随即撤） |
| `1b27469` | 12-09 10:00 | 本地暂停 / 播完立刻还远程，删探测逻辑 |
| `c06d4b9` | 12-09 10:33 | 直播时移缓冲 `CCLiveTimeshift` ＋ 积压控制条 |

### CloseCrab（`closecrab/voice`、`closecrab/utils/stt.py`、`docs`、测试）

| hash | 时间 | 一句话 |
|---|---|---|
| `987bbd6` | 12-07 15:00 | `cc.voice` 收 App 语音，走飞书语音同一条 STT |
| `67c43ba` | 12-07 15:13 | 契约表：手表也走 `cc.voice` |
| `d02747e` | 12-07 15:20 | STT 前加能量门；Gemini 无人声输出空 |
| `3e58919` | 12-07 15:44 | 加 chirp3 引擎（`us`）；归档最近 20 段 App 录音 |
| `649de98` | 12-07 15:57 | 无人声保持安静 |
| `f7b2fdb` | 12-07 16:00 | 无人声飞书写一行、不念 |
| `c806941` | 12-07 16:23 | 飞书回显不挡注入（省约 0.85 s） |
| `545140d` | 12-07 18:01 | `cc.voice.transcript` 把转写回给 App |
| `ef65f58` | 12-07 18:13 | 转写也经 `lk.transcription` 进 App 聊天 |
| `d2603bb` | 12-07 22:52 | 带 clip id 的新版 App 不再回显 |
| `1a40131` | 12-07 23:06 | 回复文字进 App 聊天框（`ccr-<fid>`） |
| `e7deb29` | 12-09 08:20 | 静音判定起伏门槛 8 → 4 dB |
| `4d96375` | 12-09 08:21 | `cc.reply-audio` 推回复完整音频（AAC） |
| `dd6cee8` | 12-09 08:21 | 回复音频 ffmpeg `stdin=DEVNULL` |
| `2b5f721` | 12-09 09:49 | 回复音频改无损 ALAC，上限 64 MB |
