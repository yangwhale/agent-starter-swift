# 案例：App 在后台为什么费电，以及一项一项怎么省（2026-12）

> 搜这些词应该能找到这里：耗电 / 省电 / 后台 / 唤醒 / wakeups / audiomxd / 闲置休眠 /
> 探活 / 单连接 / singlePeerConnection / ICE lite / 语音处理 / 回声消除 / voice processing /
> cc.playback.state / 轮询 / CCPowerMeter / xctrace。
>
> 前一篇 [power-profile-2026-09-22.md](power-profile-2026-09-22.md) 讲的是**前台说话时**的电耗
> （结论：渲染侧天花板 9%，大头在 WebRTC）。这一篇讲的是**后台挂着、没人说话时**的电耗。
>
> 写法约定：**边优化边写，发现一项记一项**。每一项都按「现象 → 证据 → 怎么改 → 效果 → 状态」写，
> 证据标明是**实测**还是**推断**。

## 一句话版本

后台挂着不说话时，电主要花在三处：**音频引擎在后台空转**（连带系统音频进程 audiomxd 一起转）、
**每个房间一条长连接的保活和轮询**、**每秒一次的播放状态查询**。
最管用的一招是**闲置半小时就休眠**：停掉音频、App 被系统挂起，唤醒次数少 95%。
其余几项是在「没睡的那半小时」里继续往下压。

## 先讲怎么量的（量法本身踩过的坑）

- **工具**：`xctrace` 的 Power Profiler + Activity Monitor 模板（进程级 CPU、唤醒），
  加 App 自己的打点 `CCPowerMeter`（每分钟一条：CPU、空闲唤醒、中断唤醒、主线程被唤醒次数、RPC 次数、
  数据包、连上几个房间）。脚本在 `UITests/run-power-ab.sh`，汇总 `power_summary.py`。
- **防锁屏**：手机锁了测试就作废。做法是测试时用一个黑屏的「保持」小程序（启动参数 `-ccPowerHold`，
  用 `devicectl` 拉起，不挂在 XCTest 上，否则测试收尾会把它杀掉）顶住屏幕。
- **插着线充电，量不到绝对耗电**：Power Profiler 的「每小时耗电」读数是 0。所以全篇比的是 CPU 和唤醒次数，
  不是毫瓦。
- **xctrace 里叫 Idle Wake Ups 的那一列，数值跟中断唤醒逐样本相同**，不能拿去对 App 打点里的空闲唤醒。
- **Power Profiler 模板只录进程级**，没有线程维度。要知道「哪个线程在醒」，得录 System Trace / Time Profiler。
- **Mac 上的 App 一有操作，手机的闲置计时就会清零**（跨设备联动，见第 3 项），测休眠时 Mac 不能动。
- 测前测后核对持久化设置一致（在线房间、当前房间、静音名单），保证测试没改用户的设置。

## 基线（2026-12-19 晚，iPhone 17 Pro Max，Wi-Fi，后台 10 分钟/组）

App 自己打点，后台每分钟均值：

| 场景 | CPU | 空闲唤醒/分 | 中断唤醒/分 | 主线程醒/分 | RPC/分 |
|---|---|---|---|---|---|
| 7 个房间都连着 | 7.48% | 3369 | 8212 | 1527 | 57 |
| 只连当前 1 个房间 | 2.35% | 2069 | 4835 | 990 | 57 |
| 7 个房间 + 1 分钟就休眠 | 休眠后被系统挂起，没有采样 | | | | |

拿 7 个房间减 1 个房间再除以 6，估出**每多一个房间**：CPU +0.86 个百分点，空闲唤醒 +217/分，
中断唤醒 +563/分。**1 个房间时的固定部分**：CPU 约 1.5%、空闲唤醒约 1850/分 —— 每秒醒三十多次，
这是最不正常的地方。

---

## 逐项记录

### 1. 定期探活 → 改成有事件才探 ✅

- **现象**：为了修「房间卡住不重连」，加过每 30 秒 / 2 分钟挨个探一次房间活没活着。
- **问题**：后台也在探，等于给每个房间加了一个定时闹钟。Chris：「为了这点事你能把我的电给我废了。」
- **怎么改**：完全去掉定期探活，只在三种时候探：回到前台、网络切换、切换房间。（`CCReconnectPolicy.periodicProbe = false`）
- **状态**：已上（bcebc9f）。单独效果没量，量级应该不大，属于「不该有的开销」。

### 2. 每个房间两条连接 → 一条 ✅

- **现象**：LiveKit 默认每个房间开两条 PeerConnection（一条发、一条收），7 个房间就是 14 条。
- **怎么改**：打开 `RoomOptions.singlePeerConnection`，一个房间只用一条。
- **状态**：已上（00a80d2）。单独效果没量。

### 3. 闲置半小时就休眠（最管用的一项）✅ 实测

- **现象**：后台只要音频引擎开着，iOS 就不会挂起 App，App 会一直醒着。
- **怎么改**：用户半小时没有任何操作（**只看用户有没有在关注 App，不看 bot 忙不忙**），就停掉音频、交还音频会话，
  系统随即把 App 挂起。时长可选 15 / 30 / 60 分钟 / 从不。计时是**全局的**：在 Mac 上动一下，
  服务端把「用户刚活跃过」广播给所有设备（`cc.attention`），手机的计时也清零。
- **效果（实测）**：进后台 60 秒（测试档设成 1 分钟）准时睡下，之后整段被挂起；
  按进程统计的空闲唤醒比 7 个房间一直连着少 **95%**；系统音频进程 audiomxd 同一秒从约 12.5% CPU 掉到约 0。
- **状态**：已上（33672b6；服务端 d8153ed）。

### 4. 后台音频 I/O 空转，系统音频进程 audiomxd 吃约 12–13% CPU（固定部分的大头）✅ 2×2 实测彻底拆清

- **现象**：不睡的时候，1 个房间、7 个房间，甚至 **0 个房间只开纯本地音频引擎**，`audiomxd` 都吃约 9%–13% CPU、每分钟中断唤醒 3,100–4,200 次。这部分**跟房间数无关**。
- **修正旧推断**：此前推断「App 自己每秒约 75 次唤醒来自音频 I/O 跟 audiomxd 交互」——**通宵实测推翻**：0 房间纯 `AVAudioEngine` 空放（`S0-audio-only`）时，`audiomxd` 照样吃 11.65% CPU，但 `VoiceAgent` 自身仅 **0.16%** CPU、中断唤醒仅 **3.8 次/分**（`AURemoteIO::IOThread` 纯以 50.0 Hz 做 `mach_msg2_trap`）；App 自身 75–265 次/秒的中断唤醒来自 WebRTC `worker_thread`（见第 14 项），不是 CoreAudio。
- **证据（实测，各 `*-power.trace` `sysmon-process` 表，2026-12-20 通宵）**：
  - `S0`（App 未运行）：`audiomxd` **1.13%**（中位 0.89%，1,186.5 wk/分）。
  - `S0-audio-only-playback`（0 房间，纯 `AVAudioEngine` 放静音，`.playback`）：`audiomxd` **8.79%**（中位 8.79%，3,128.8 wk/分，`mach_sc/s` 212.8），`VoiceAgent` **0.15%**（4.0 wk/分）。
  - `S1-no-vp-playback`（1 房间 WebRTC，关 VP + `.playback`）：`audiomxd` **8.89%**（中位 8.90%，3,128.6 wk/分，`mach_sc/s` 214.5）——与 0 房间 `.playback` 仅差 0.10%。
  - `S0-audio-only`（0 房间，纯 `AVAudioEngine` 放静音，`PlayAndRecord`，无 WebRTC/VPIO）：`audiomxd` **11.65%**（中位 11.65%，3,130.0 wk/分，`mach_sc/s` 363.1）。
  - `S1-jarvis-muted` / `S1-jarvis-unmuted` / `S7-lock`（1–7 房间，`PlayAndRecord` + VP 开）：`audiomxd` **11.69% / 12.26% / 12.09%**（`mach_sc/s` 364.6–365.5）。
  - `S7-sleep`（休眠后，第 1–5 分钟）：`VoiceAgent` 归 **0.00%**，`audiomxd` 中位降至 **0.03%**。
- **拆解结论**：`audiomxd` 12% CPU ＝ **1.1%** 系统底噪 ＋ **~7.7%** 持续音频输出硬件管道固定成本（只要后台保活音频就去不掉，靠第 3 项闲置休眠归零）＋ **~2.9–3.4%** 常驻 `PlayAndRecord`（含少量 VP）开销（见第 8 项）。
- **取舍**：Chris 定的原则——**后台 / 锁屏能持续播放是 App 的根本，不能动**。所以不在后台停引擎，继续由第 3 项半小时休眠兜底，第 8 项切 `.playback` 原想砍掉可省的那 3 个百分点，但按下开麦慢到 1.5 秒，12-20 撤回。

### 5. 每个房间的长连接：保活、网络轮询与 WebRTC `worker_thread` 🔎 实测修正

- **现象（通宵干净窗口实测，剥离对话后）**：
  - 7 房间全静音（`S7-all-muted`，`S7-all-muted-power.trace` `sysmon-process`）：`VoiceAgent` **3.05%**（中位 2.98%），对比 1 房间静音（`S1-jarvis-muted` **1.05%**），每多一个静音房间实测 **+0.33 个百分点 CPU**（此前基线估 +0.86% 混入了对话回复、旧 1Hz 轮询及未静音音轨的 `AudioRendererAdapter` 放大）。
  - 7 房间真锁屏（`S7-lock`，3 个未静音＋4 个静音，零对话）：`VoiceAgent` **3.27%**（`CCPowerMeter` **3.26%**），中断唤醒 **9,181 次/分**（对比 1 房间 ~4,500 次/分，每多一房间约 **+780 次/分**；亮屏未锁下更高，见第 15 项）。
- **修正旧推断（System Trace 线程级实测）**：此前推断每房间唤醒大头在 `network_thread` 的 `WaitPoll`。通宵 `System Trace`（`context-switch` + `syscall` 表）实测证明：`network_thread` 在干净 1 房间（`S1-no-vp-playback`）仅唤醒 **6.9 次/秒（0.19% CPU）**、在 7 房间真锁屏（`S7-lock`）仅 **12.7 次/秒（0.34% CPU）**；真正随房间数暴涨的是两处：① WebRTC **`worker_thread`** 的 `psynch_cvwait` 定时循环（见第 14 项，占 `wk_int` 95%–100%）；② LiveKit SDK **`AudioRendererAdapter`** 空挂渲染器每 10ms 派发 GCD（见第 13 项，占 `S7-lock` App CPU 的 67%！）。
- **已做**：服务端开 ICE lite（第 7 项），搭配第 6 项后单房间整机 Wi-Fi 包率从 16.0 降至 7.2 包/秒（−55%）。
- **还没做**：后台断开非当前房间暂不动；优先修第 13 项（SDK 空挂渲染器），不动多房间体验即可先砍掉多房间一大半 CPU。

### 6. 每秒一次的播放状态查询 → 后台十秒一次 ✅ 正式通宵实测确认

- **现象**：锁屏卡片挂着号，让 App 每秒向服务器拉一次播放状态（RPC `cc.playback.state`），后台也照拉，一分钟 57 次。
- **正式通宵前后对比（100% 无对话干净窗口）**：
  - **1 房间对比**（基线 `20261219/meter/power-meter-S1.jsonl` 14 分钟 & `S1.trace` `sysmon-process` → 新版 `overnight-20261220/meter/power-meter-S1-jarvis-unmuted.jsonl` 6 分钟干净窗口 & `S1-jarvis-unmuted-power.trace`）：
    - 主线程唤醒：**989.5 → 22.3 次/分（−97.7%）**；
    - `cc.playback.state` RPC：**56.9 → 5.9 次/分（−89.6%）**；
    - 数据包（`data_n`）：**45.8 → 2.3 条/分（−95.0%）**；
    - `VoiceAgent` CPU：打点 **2.35% → 1.33%**（`sysmon-process` **2.41% → 1.31%，−45.6%**）；
    - 连带 `WidgetRenderer_Activities` CPU：**2.24%（中位 1.46%，347.8 wk/分）→ 0.12%（中位 0.00%，9.9 wk/分，−95%）**（见第 12 项）。
  - **7 房间对比**（基线 `S7` 11 分钟含对话 **1,526.8 次/分**、不含 `cc.reply.got` 的 6 分钟均值 **1,255 次/分** → 新版 `S7-lock` 9 分钟零对话 **23.9 次/分（−98.1%）**，CPU 5.67% → 3.26%）。
- **主线程唤醒调用栈归因（实测，`*-systrace.trace` `context-switch-sample` 表）**：
  - 闲置时剩余 ~24 次/分主线程唤醒来自 `CFRunLoopServiceMachPort`（10 秒轮询 + 60 秒打点）、同步 `ActivityKit` XPC（`BSXPCServiceConnectionMessage sendSynchronouslyWithError`，9 次/分）与 `NSXPCConnection`（10 次/分），主线程 CPU 仅 **0.02%–0.03%**。
  - 有对话/播放回放时（`S7-systrace.trace` 23:27，主线程 1,383 次/分、0.68% CPU），大头为本地播放器的同步 `AudioQueueXPC_Client`（`GetProperty`/`QueueGetCurrentTime` 949 次）、`ActivityKit` 同步 XPC（267 次）和 SwiftUI `AttributeGraph` 刷新。
- **怎么改**：前台照旧每秒一次；后台正在放这个房间的语音时也保持每秒；后台没在放就十秒一次；回到前台先立刻刷一次。（`CCPlaybackPollPolicy`）
- **状态**：已上（`e3aaaff`），通宵正式实测确认收益极大。

### 7. 服务器开 ICE lite ✅ 实测

- **是什么**：WebRTC 连上以后，两边会定时互相发「连通性检查」包保活。ICE lite 让服务器只应答、不主动发。
- **效果（实测，lk-hk 抓包 120 秒）**：App 每条闲置连接 1.91 → 0.98 包/秒（**−49%**）；
  bot 连接只 −12%。全站估算约 −23%（推算）。
- **状态**：2026-12-19 22:08 生效。服务端配置记录在 CloseCrab `infra/lk-hk/README.md`。

### 8. 语音处理（回声消除）一直开着，其实用不着 ✅ 已实测；⏪ 切类别 12-20 撤回（开麦太慢）；按住说话时暂停、松手继续（12-20 09:20）

- **现象**：只连 1 个房间、没在录音、独占音频关着，音频引擎依然开着语音处理（`vp_enabled=True`），
  音频会话停在「边放边录」（`PlayAndRecord`）。（tommy 短测打点，实测）
- **为什么会这样**：LiveKit 是一套通话 SDK，默认按打电话来配。
- **为什么用不着**：语音处理是给「一边外放对方声音、一边录你说话」准备的，用来减掉回声。
  我们的说话方式是**按住说话**（半双工），平时只是在听。唯一的边角情况是 bot 正在外放、你按下去插话，
  这个原打算用「按下时暂停或压低播放」解决（12-20 08:15 Chris 一度改为按下不做任何处理；08:42 撤回切类别时定下按下压低留着；09:20 改成按下暂停、松手继续，见下面「最终处理」）。（Chris 12-19 23:32：「我是 PTT 模式，没必要做回声消除」）
- **实测结果（2×2 因子对照，推翻「audiomxd 13% 主要来自语音处理」的推断）**：
  来源：`S1-jarvis-unmuted-power.trace`、`S1-no-vp-playback-power.trace`、`S0-audio-only-power.trace`、`S0-audio-only-playback-power.trace` 的 `sysmon-process` 表（各 300s 干净窗口，`-ccPowerNoVP YES`，`9b58871`）：
  - **1 房间**：`S1-jarvis-unmuted`（VP 开 + `PlayAndRecord`）→ `S1-no-vp-playback`（VP 关 + `.playback`）：`audiomxd` **12.26% → 8.89%**（**−3.37 个百分点 / −27.5%**），Mach 系统调用 **365.5 → 214.5/s（−41.3%）**，中断唤醒基本不变（3,205.7 → 3,128.6 次/分）；`VoiceAgent` 1.31% → 1.36% 基本不变。整机总 CPU 负载（`sysmon-system.cpu-total-load`）从 49.43 降至 **45.18（−4.25）**。
  - **0 房间（无 WebRTC / 无 VPIO）**：`S0-audio-only`（`PlayAndRecord`）→ `S0-audio-only-playback`（`.playback`）：`audiomxd` **11.65% → 8.79%**（**−2.86 个百分点**），Mach 系统调用 **363.1 → 212.8/s（−41.4%）**，整机总 CPU 负载 42.41 → **37.45（−4.96）**。
- **结论修正**：可省的 **~2.9–3.4 个百分点** `audiomxd` CPU 中，**绝大部分（~2.86%）纯粹来自 `AVAudioSessionCategoryPlayAndRecord` 类别本身**（即使 0 房间未启 VPIO 也一样多吃 2.86% 与 150 次/秒 Mach 调用），WebRTC VP 在未录音时仅多 ~0.04–0.6%；而剩余 **~8.8%** 属于后台纯播放（`.playback`）硬件输出管道本身，不可进一步靠关 VP 消掉。
- **改法过程（12-20）**：08:01 Chris 拍板「平时纯播放、按住说话才开麦」，`b9de63f` 做成共享模式平时 `.playback`、按下切到可录，
  同时按下把播放压低到 0.1（`CCPTTDuck`）；08:15 改为 A / B 两档实测选档（`8fafdd1`，A ＝ 平时 `.playback` 按下切类别，
  B ＝ 常驻 PlayAndRecord ＋ 关平台语音处理），同时去掉了压低。
- **实测结论（12-20 08:42，Chris 装机试 A 档）**：**按下切类别，开麦至少要 1.5 秒**，Chris 判定完全不可接受
  （原话「开麦时间至少要一秒半，完全不行，给我弄回原来那样」）。
- **最终处理（12-20 撤回）**：
  - 会话**回到 `b954b0f` 原样**：共享模式平时常驻 `voiceNoteTransient`（PlayAndRecord ＋ 混音），按下不切任何类别、直接 `record()`；
    语音处理配置也回到原样（不沿用 B 档的关平台语音处理）。A / B 两档、`-ccPTTSessionMode`、松手留 2 秒再切回、`PTT_LATENCY` 打点一并删掉。
  - 08:42 先保留了按下压低播放（压到 0.1，`CCPTTDuck`；09:02 改成只在外放时压）。
  - **按住说话时暂停、松手继续（12-20 09:20）**，取代压低。Chris 09:19：「按住按钮的时候，你能先把声音扣住吗？不管是本地还是远程的，
    先暂停一下，我松手以后你再继续播。」暂停走服务端播放状态（`cc.playback.pause` / `resume`），**所有设备一起停、一起继续**
    （听的只有他一个人，09:20「挺好，改一个试试」）；不看路由，戴不戴耳机都停。
    - 按下：按住说话发往的那个房间在放（服务端在放，或本机正放着这个房间的段）才发暂停，并记下「这次是按住说话停的」；没在放什么都不做。
      本机有这段文件时本地播放器当场停（`CCPlaySyncDriver.perform` 本地先动），直播段服务端播放器一起停、不再推流。
      开麦不等 RPC，暂停异步发。
    - **按下当场本地先静（12-20 09:32）**：Chris 试 `b4ce004` 觉得暂停比按下晚约 0.3 秒，要求「无脑先把本地停一下，停了以后再发信号给服务器」。
      改成同一帧先把本地播放器 pause、这个房间的远程音轨音量拧 0（`CCRoomSlot.pttSilenced`，跟房间静音叠加），再发服务端暂停；
      服务端暂停落定前对齐也不会把本地放起来（`pttLocalHeld`）。
    - **松手当场还原（12-20 09:36）**：Chris「松手直接把音量调回来，然后告诉服务器接着播就完了，别等流到了再调音量，来了就播」。
      松手那一刻远程音量按规则还原（静音房间仍是 0）、本地「先停着」撤掉；要继续就异步发继续，不等回执。服务端暂停期间不推流，不漏声。
    - 松手（录完发送、作废、失败）：只有是我们停的、期间本机没手动按过播放控制、而且现在还停在那段（或暂停撞上换段时服务端记的
      「下一段先停住」）才发继续；别的设备按了继续 / 重播 / 跳过 / 停止就不动。服务端继续是从暂停的位置接着放，不跳段不重放。
      继续在松手（尾音录完）时就发，赶在这条语音转写完之前 —— 服务端在暂停着时收到新消息会解除暂停、丢掉旧段（`user_returned`）。
    - **松手一定继续（12-21 08:20）**：00:18 Chris 按住说话时发了暂停，松手按上面那套「还停在那段才继续」判成不继续，继续一次没发；
      服务端 12-20 17:45 起新消息不再自动解除暂停，于是一直「用户暂停中」，后面 4 段回复推到 App 都不放。改成：按住期间发过暂停，
      松手就原样发不点名的 `cc.playback.resume`（不经 App 本机状态换算），唯一例外是按住期间本机手动点了暂停 / 停止 / 跳过；
      不看停在哪段、换没换段；连按由最后一次松手继续。（「直接发不点名继续」的旁路 08:57 撤掉，改走按钮那条路，见下。）
    - 12-21 08:45 给继续加过重试 / 欠账 / 重连补发（`c8a4100`），08:57 撤掉，见下一条。
    - **直接复用播放控制按钮（12-21 08:57 Chris 拍板）**：按住说话不再有自己的一套暂停 / 继续。按下：本机当场静音（保留），
      这个房间在放就等于点一下「暂停」按钮；松手：本机还原，按下时点过暂停就等于点一下「播放 / 继续」按钮 —— 同一个函数
      `CCLocalReplyPlayer.perform`、同一条路径，之后什么时候播起来交给按钮原有的同步机制，可靠性跟按钮一样，不另加重试。
      只留一个例外：按住期间手动点了暂停 / 停止 / 跳过，松手不点播放（停止之后点播放会变成从头重播）。
      每个房间的点暂停 / 点播放排成一串依次做，连按时不会乱序。
    - 不归服务端管的声音（历史语音、自己的原声回放、直播时移的积压）本地直接暂停、松手接着放。
    - 执行在 `CCPTTPause`，规则在 `CCPTTAudioRules`（`Tests/CCPTTAudioRulesTests.swift`，39 条）。压低那套（`CCPTTDuck`、各播放器的
      压低音量）全部删掉。
  - 代价：上面实测的 ~2.9–3.4 个百分点 `audiomxd` 不省了 —— 按下零等待优先。
- **状态**：12-20 撤回切类别，会话回到常驻 PlayAndRecord；按住说话时暂停、松手继续（12-20 09:20）。

### 9. 语音常开 / 头部控制（原「独占音频」）：后台挂着麦克风 ✅ 正式通宵实测确认

- **2026-12-27 17:08 说明**：设置改用三档递进选择器「**默认模式 / 语音常开 / 头部控制**」（默认「默认模式」，即不常开麦、不挂后台麦）；选「语音常开」或「头部控制」时常开麦待命（仅「头部控制」档额外启用四个独立勾选的头部手势）。
- **现象**：处于「语音常开」或「头部控制」档时，`CCBackgroundMic`（`VoiceAgent/Modules/CrabAudio/Live/CCBackgroundMic.swift:105`）会在进后台时再起第二套 `AVAudioEngine` 挂 `inputNode.installTap(bufferSize: 2048)`，为的是后台也能按住说话。
- **通宵实测代价**（`S7-headset-on` 4 分钟干净窗口 `power-meter-S7-headset-on.jsonl` & `S7-headset-on-power.trace` `sysmon-process`，`bg_mic_running=True`，对比 `S7-lock` / `S7-all-muted` `bg_mic_running=False`）：
  - `VoiceAgent` **空闲唤醒直接翻倍**：**4,239–4,273 → 8,432 次/分（+4,193 次/分 / +99%）**；
  - `VoiceAgent` CPU：干净打点 **3.06%–3.26% → 3.69%**（`sysmon-process` 全窗 4.28%），`audiomxd` `mach_sc/s` 从 365 升至 **419.5/s**。
- **怎么改**：默认改成关（Chris 12-19 21:23：「以后也默认关」）。关着时后台 / 锁屏照常能放声音。
- **状态**：已上（`963bb6a`），通宵实测坐实省下约一半空闲唤醒。

### 10. 静音房间：实时流不推，回复录音照下（设计如此）ℹ️

- **实时音频流**：静音时服务器只停发给这台设备的那一路，别的设备照收（LiveKit 给每个接收端单独转发）。抓包确认静音时下行 0 个包。
- **回复录音**：bot 的整段回复录音不走音频流，当文件推给房间里每台设备，静音房间也照下。**这是故意的**：
  解除静音想听前面几条时，文件已经在本地，不用再拉流。
- **静音还在闪**：「谁在说话」是服务器单独发来的小消息，不需要收到声音；App 收到「在说话」但一帧没收到时，
  会切到两条正弦波叠出来的模拟动画。

### 11. bot 静音时还在往服务器发包（不影响手机）ℹ️

- bot 不说话时每秒约 4.75 个上行包，是 Opus 开着 DTX 时的舒适噪声包（每 420 ms 一大一小）。
  LiveKit 的 mute 只让服务器别转发，不停上行。**手机从这些 bot 收到 0 个包**，跟手机耗电无关。
- 真要停只能撤轨（unpublish），7 个 bot 合计只省约 47 包/秒，还要付重新握手的成本。未做。

### 12. 锁屏卡片的渲染进程也在吃电 ✅ 已随第 6 项大幅缓解（实测）

- **现象（基线，第 6 项之前）**：系统的锁屏卡片渲染进程 `WidgetRenderer_Activities` 在后台吃 2.2–2.95% CPU、约 350 次唤醒/分，App 没跑和休眠后接近 0（实测）。
- **通宵实测（含 `e3aaaff` 后台 10 秒轮询）**：
  来源：`S1-jarvis-unmuted-power.trace`、`S1-no-vp-playback-power.trace`、`S1-jarvis-muted-power.trace`、`S7-all-muted-power.trace` 的 `sysmon-process` 表（均为无对话的干净 300s 窗口）：
  - `WidgetRenderer_Activities` 中位 CPU 全部降至 **0.00%**（均值 **0.12%–0.23%**），中断唤醒降至 **5.9–9.9 次/分**（较基线 ~350 次/分下降 **97%–98%**，5 分钟内仅剩 2 次短暂尖峰）。
  - 在 `S7`（23:18–23:25）与 `S1-active`（23:34–23:41）期间因 Chris 正与 `jarvis` 对话，该进程分别出现 101 / 21 个活跃样本（均值 0.94% / 0.65%，中位 0.06% / 0.01%，唤醒 65.0 / 14.3 次/分）。
- **结论**：此前 2.2–2.95% CPU 与 ~350 次/分唤醒的大头，确由第 6 项每秒一次的 `cc.playback.state` 轮询/状态刷新间接驱动；后台放慢到 10 秒后，闲置状态下该进程已基本归零。
- **状态**：已随第 6 项（`e3aaaff`）解决（闲置场景实测确认）。

---

## 状态总表

| # | 项 | 状态 | 效果 |
|---|---|---|---|
| 1 | 定期探活 → 事件驱动 | 已上 | 没单独量 |
| 2 | 单连接 | 已上 | 没单独量 |
| 3 | 闲置半小时休眠 + 跨设备计时 | 已上 | 唤醒 −95%（实测） |
| 4 | 后台音频空转 / audiomxd 12% | 2×2 拆清，保后台播放 | 7.7% 硬件输出固定＋2.9–3.4% PlayAndRecord |
| 5 | 每房间保活与轮询 | 实测修正，暂不断房间 | 静音每房间 +0.33% CPU；大头在 #13、#14 |
| 6 | 播放状态查询后台放慢 | 已上，正式实测确认 | 主线程唤醒 990→22/分（−98%），S1 CPU −46% |
| 7 | 服务器 ICE lite | 已上 | App 保活包 −49%，叠加 #6 后 Wi-Fi 包 −55% |
| 8 | 平时 `.playback`、按下才切可录 | **12-20 撤回**：按下切类别开麦至少 1.5 秒，Chris 判定不可接受；会话回到常驻 PlayAndRecord；按住说话时暂停、松手继续（12-20 09:20） | 可省的 audiomxd ~3% 放弃（按下零等待优先） |
| 9 | 独占音频默认关 | 已上，正式实测确认 | 空闲唤醒 8,432→4,239/分（−50%），CPU −0.5% |
| 10 | 静音房间行为 | 设计如此 | — |
| 11 | bot 上行舒适噪声 | 不影响手机，未做 | — |
| 12 | 锁屏卡片渲染进程 | 随第 6 项解决（实测） | 闲置中位 0.00%，唤醒 350→5–10/分（−97%） |
| 13 | SDK `RemoteAudioTrack` 空挂渲染器 | **已上线，验证通过**（12-20，fork `cf47515`） | S1 `kevent_id` 53.6–93.4/s→**0.0/s**、`madvise` 3,270→**0**；App CPU S1 **1.28%→0.73–0.78%**（−39–43%），S7-lock 中位 **3.23%→1.82%**（−44%）；说话脉冲实证按需挂/摘 |
| 14 | WebRTC `worker_thread` 定时唤醒循环 | 新发现（实测定位） | **占 `wk_int` 95%–100%**（1 房 70/s → 7 房 154–222/s） |
| 15 | 真锁屏对照（`S7-lock`） | 已实测 | 亮屏→锁屏 `wk_int` 自动 −33%，但 audiomxd 仍 12.1% |

## 通宵测试新发现（2026-12-19 → 20 夜）

> 这一节由通宵测试边测边补，每发现一项加一条，格式同上。

### 13. LiveKit SDK 无条件挂 `AudioRendererAdapter` + 空订阅照派发 GCD，每 10ms 白分配/销毁 `AVAudioPCMBuffer` 🔎 实测 + 源码坐实

- **现象**：无论有对话还是**零对话真锁屏**、无论未静音还是**全部静音**，`VoiceAgent` 的 `AURemoteIO::IOThread` 都在高频 `kevent_id` 唤醒多条匿名 GCD 线程，反复执行 `AVAudioPCMBuffer` 分配、空闭包异步派发、销毁（未静音时还触发高频 `madvise` 与 `os_unfair_lock` 争用）。
- **证据（实测 + 源码）**：
  - **零对话真锁屏 `S7-lock-systrace.trace`**（`context-switch` / `syscall` / `time-profile` 表，60.8s，7 房间，0 条聊天消息）：
    - `AURemoteIO::IOThread` 消耗 **0.81% CPU（占 App 2.15% 的 37.6%）**，60.8 秒内发出 **39,481 次 `kevent_id`（650 次/秒！）**，调用栈为 `kevent_id ← _dispatch_event_loop_poke ← _swift_dispatch_async ← MulticastDelegate.notify ← AudioRendererAdapter.render(pcmBuffer:)`。
    - 6 条匿名 GCD 线程（`0x185fce/0x18626e/0x186271/0x1859a8/0x185c60/0x18626f`）合计消耗 **0.63% CPU（占 29.4%）**、被唤醒 **17,042 次/分（284 次/秒）**。两项合计吃掉 **`S7-lock` 下 `VoiceAgent` 67% 的 CPU**！
  - **7 房间全静音 `S7-all-muted-systrace.trace`**（60.7s）：`AURemoteIO::IOThread` 依然发出 **36,174 次 `kevent_id`（596 次/秒）**，6 条 GCD 线程合计被唤醒 **18,000+ 次/分**。
  - **1 房间干净窗口**：`S1-no-vp-playback-systrace.trace`（61.0s）中 `AURemoteIO` 发出 3,267 次 `kevent_id`、4 条 GCD 线程执行 3,270 次 `madvise`（占 28.8% CPU）；`S1-jarvis-unmuted-timeprof.trace` 中 `ExtendedAudioBufferList_Destroy / deallocate` 占 18.0% 样本；`S1-jarvis-muted-timeprof.trace` 中 `AudioRendererAdapter` 占 22.4% 样本。
  - **对比 0 房间 `S0-audio-only-systrace.trace`**（61.0s）：没有 `RemoteAudioTrack` 时，`AURemoteIO::IOThread` **`kevent_id` 为 0**，仅 50.0 Hz `mach_msg2_trap`，整进程仅 0.16% CPU。
  - **SDK 源码坐实**（`client-sdk-swift`）：
    1. `Sources/LiveKit/Track/Remote/RemoteAudioTrack.swift:59–64`：`init` 时**无条件**把 `_adapter` 挂到 `LKRTCAudioTrack`（`add(adapter)`），哪怕没有任何订阅者；
    2. `Sources/LiveKit/Support/MulticastDelegate.swift:89–97`：`notify()` 在 `delegates` 为空时**不早退**，照样把捕获了 `AVAudioPCMBuffer` 的闭包 `_queue.async` 派进串行队列。
- **怎么改**：修改 `client-sdk-swift`（fork 或提上游 PR）：① `RemoteAudioTrack` 改成**按需挂载 `_adapter`**（首个 `add(audioRenderer:)` 时才 `LKRTCAudioTrack.add(_adapter)`，最后一个 `remove` 后立刻 `remove(_adapter)`）；② `MulticastDelegate.notify` 补 `guard !delegates.isEmpty else { return }` 兜底。
- **效果（2026-12-20 真机短测实测，App `4335d59` / SDK fork `cf47515`，数据见 `gs://chrisya-gpu-pg-uc1/power-ios/sdkfork-20261220/`）**：
  - **S1 干净闲置（1 房间 `jarvis` 未静音、常驻 `PlayAndRecord`、`vp=True`，对照 `overnight-20261220` 同配置 `S1-jarvis-unmuted` 及线程级基线 `S1-active` / `S1-no-vp-playback`）**：
    - `AURemoteIO::IOThread` `kevent_id`：**53.6–93.4 次/秒 → 0.0 次/秒**（`S1-jarvis-unmuted-systrace.trace`，60.9s 内 **0 次**，**−100% 彻底归零**）；
    - 全进程 `madvise`：**3,270 次/61.0s → 0 次/60.9s**（**−100% 彻底归零**）；匿名 GCD 线程全进程 `workq_kernreturn` 仅 1,054 次/60.9s（17.3/s）；
    - `VoiceAgent` App CPU（`CCPowerMeter` 干净后台窗）：基线 **1.28%**（中位 1.28%）→ 首轮 6 分钟 **0.73%**（中位 0.73%，**−43.0%**）、次轮 41 分钟长窗 **0.78%**（中位 0.77%，**−39.1%**，`power-meter-S1-jarvis-unmuted.jsonl` / `power-meter-S1-jarvis-unmuted-p2.jsonl`）；
    - `wk_idle`：基线 2,326 次/分 → 41 分钟长窗 **2,008 次/分**（−13.7%）；`wk_int`：基线 4,474 次/分 → **4,495–4,504 次/分**（基本不变，印证第 14 项 `worker_thread` 定时循环）。
  - **说话脉冲按需挂 / 摘验证（`S1-speak-pulse-systrace.trace`，90s，前台 `jarvis` 房间，5s 分桶见 `speak-pulse2-summary.txt`）**：
    - `0–30s` 静默：`AURemoteIO::IOThread` `kevent_id = 0.0/s`、`madvise = 0`；
    - `35–60s` Jarvis 说话期间（截图 `power-pulse2-20s.png` 确认顶部 5 根音量柱子正常起跳）：精确回升至 **50.0/s**（250 次/5s，1:1 匹配音频帧率）；
    - `65–90s` 停说后（截图 `power-pulse2-45s.png` 确认柱子自然落回头像、不定在半高）：瞬间跌回 **0.0/s**、`madvise = 0`，证实按需挂/摘生效。
  - **S7-lock 真锁屏（7 房间零对话、`PlayAndRecord`，`power-meter-S7-lock-fork.jsonl`，25 分钟干净窗，对照基线 `power-meter-S7-lock.jsonl`）**：
    - `VoiceAgent` App CPU：基线均值 **3.21%**（中位 **3.23%**）→ fork 版均值 **1.95%**（中位 **1.82%**，**均值 −39.3% / 中位 −43.7%**，实省 1.26–1.41 个百分点）；`wk_idle` 中位 4,760 → **3,951 次/分**；`S7-lock` 的 `System Trace` 与 `Activity Monitor` 因 MacBook 重启及 Xcode 27 导盘卡住未录完（按 Chris 17:21 指示收尾不再重录）。
  - **稳定性**：连续功能/前台/锁屏实测均 **0 闪退**（`systemCrashLogs` 无今日 `VoiceAgent` 崩溃），测前/测后持久化设置快照一字不差（`snapshot-pre.txt` ＝ `snapshot-post.txt`）。
- **状态**：**已上线，验证通过**（12-20，Chris 17:21 确认收尾继续使用 fork 版 SDK）。
  - **App 现在用的**：`https://github.com/yangwhale/client-sdk-swift`，钉提交 `cf47515934c18b0c5df5cf336946ce1ce284afe1`（分支 `closecrab/on-demand-audio-renderer`，基于官方 2.17.0 `f07831a`）。两个提交：`2c7cbce` 按需挂渲染器 ＋ `notify` 空订阅早退；`cf47515` 审查后补的 —— 音轨销毁时的摘除改回走 SDK 的释放队列（`park`），不排在串行 RTC 执行器后面（原 `2c7cbce` 在 `deinit` 里经 `blocking` 同步跳 RTC 执行器，断开房间时会跟一大批销毁动作挤在一条串行队列上）。
  - **行为差异**：`add(audioRenderer:)` 返回后要过一次 WebRTC 阻塞调用（通常不到 1 毫秒到几毫秒）才开始收帧，渲染器可能少收开头 0–1 帧（每帧 10 ms）。时移起点（`CCLiveTimeshift.bind`）先挂渲染器再压远程音量，理论上最多丢一帧，真机验证时专门听开头。渲染器对象如果没 `remove` 就被释放（弱引用自动清掉），sink 会一直挂到音轨销毁 —— 跟改之前一样耗电，不出错；App 里两处都成对 `remove`。
  - **改回官方（一行配置）**：Xcode 工程 `project.pbxproj` 里 `XCRemoteSwiftPackageReference "client-sdk-swift"` 把 `repositoryURL` 改回 `https://github.com/livekit/client-sdk-swift`、`requirement` 改回 `kind = upToNextMajorVersion; minimumVersion = 2.17.0;`，`Package.resolved` 里这一条改回 `location` 官方地址＋`revision f07831a7f06bca9e2fc2e136db591b7b42f16d8d`／`version 2.17.0`；或者直接 `git revert` 换依赖那个提交。App 代码一行没动，两边 API 完全一样。
  - **以后跟上游升级**：流程、补丁清单、真机验证清单和版本记录见 [`livekit-sdk-upgrade.md`](livekit-sdk-upgrade.md)，脚本 `tools/livekit-sdk-upgrade.sh`。

### 14. WebRTC `worker_thread` 定时等待循环是 `VoiceAgent` 中断唤醒（`wk_int`）95%–100% 的真正来源 🔎 实测

- **现象**：此前一直找不到 `VoiceAgent` 为什么单房间就有 4,500 次/分（75 次/秒）、7 房间达 9,000–16,000 次/分的中断唤醒（曾误猜音频 I/O 或 `network_thread`）。
- **证据（实测，`*-systrace.trace` `context-switch` 与 `syscall` 表对照 `CCPowerMeter` `wk_int`）**：
  - `S0-audio-only`（0 房间）：`worker_thread` 唤醒 **6.9 次/分（0.1/s）**，进程 `wk_int` **4 次/分**。
  - `S1-no-vp-playback`（1 房间）：`worker_thread` 唤醒 **4,219.4 次/分（70.3/s）**（`gettimeofday: 4,287` + `psynch_cvwait: 4,286`），进程 `wk_int` **4,516 次/分**。
  - `S7-lock`（7 房间真锁屏）：`worker_thread` 唤醒 **9,220.0 次/分（153.7/s）**（`gettimeofday: 9,343` + `psynch_cvwait: 9,342`），进程 `wk_int` **9,181 次/分**（1:1 吻合！）。
  - `S7-all-muted`（7 房间亮屏黑壳）：`worker_thread` 唤醒 **13,298.7 次/分（221.7/s）**（`gettimeofday: 13,448` + `psynch_cvwait: 13,447`），进程 `wk_int` **13,784 次/分**。
  - 调用栈全为 `libsystem_kernel:__psynch_cvwait / __gettimeofday ← _pthread_cond_wait ← LiveKitWebRTC:webrtc::NullSocketServer::Wait ← webrtc::Thread::Get ← webrtc::Thread::ProcessMessages`（每个 PeerConnection 在 `worker_thread` 上挂了高频定时任务，1 房约 70 Hz，每多 1 房加 15–25 Hz）。
- **怎么改**：属 WebRTC C++ 内部 `PeerConnection` 定时器，App 层无法单独调频；减少房间连接数（或进入第 3 项闲置休眠断开房间）才能降下来。
- **状态**：已定位根因（澄清了第 4、5 项的旧推断）。

### 15. 真锁屏对照（`S7-lock`）：锁屏让 `wk_int` 自动降 33%，但 `audiomxd` 仍 12.1% ✅ 实测

- **现象**：此前所有 4 组与对照均用黑屏防锁屏壳（亮度 60）测，不知道真实熄屏锁屏后 iOS 会额外省多少。
- **证据（实测，`S7-lock-power.trace` `sysmon-process` & `DisplayBrightnessLevel`、`power-meter-S7-lock.jsonl` 9 分钟全零对话、`S7-lock-systrace.trace`）**：
  - 屏幕亮度实测 **0.0**（确认真锁屏）。
  - `VoiceAgent`：CPU **3.27%**（打点 **3.26%**），`wk_idle` **4,239 次/分**，`wk_int` **9,181 次/分**（较亮屏黑壳 7 房间 `13,784–15,583/分` 降 **33%–41%**，源于 iOS 锁屏下定时器合并把 `worker_thread` 从 222 Hz 压到 154 Hz），`main_wake` **23.9 次/分**，`WidgetRenderer_Activities` 中位 **0.00%**（4.9 wk/分）。
  - `audiomxd`：仍为 **12.09%**（中位 12.06%，3,129.3 wk/分），几乎与亮屏一致。
- **结论**：真锁屏会顺带帮 App 合并约三分之一的定时唤醒，但**不会让 `audiomxd` 降下来**，也不影响 `AudioRendererAdapter` 650 次/秒空转；半小时闲置休眠（第 3 项）、修 SDK 空挂渲染器（第 13 项）与切 `.playback`（第 8 项）在锁屏态下收益完全成立。
- **状态**：已实测记录。
