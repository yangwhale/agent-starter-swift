# LiveKit Swift SDK 升级流程（fork 版）

> 2026-12-20 建（Chris 17:22：「升级 LiveKit SDK 是个什么流程？把脚本和步骤都写好，之后也得持续更新。」）
>
> 配套脚本：[`tools/livekit-sdk-upgrade.sh`](../tools/livekit-sdk-upgrade.sh)（`--help` 看用法）。
> **每次升级或改补丁，都要同步改本文档（补丁清单、版本记录）和脚本顶部的「当前状态」变量。**

## 现状一览

| 项 | 值 |
|---|---|
| App 用的 SDK | fork `https://github.com/yangwhale/client-sdk-swift` |
| 钉的提交 | `cf47515934c18b0c5df5cf336946ce1ce284afe1` |
| fork 分支 | `closecrab/on-demand-audio-renderer` |
| 上游基线 | 官方 `2.17.0`（`f07831a7f06bca9e2fc2e136db591b7b42f16d8d`） |
| 依赖写在哪 | `VoiceAgent.xcodeproj/project.pbxproj` 的 `XCRemoteSwiftPackageReference "client-sdk-swift"`；`VoiceAgent.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` 的 `client-sdk-swift` 那条 pin |
| 上游最新（12-20 查） | `2.21.0`（`d7fa66c`，12-07 发布）；main 在它之后又有 7 个提交。**仍没有等价修复**，见下文 |

## 为什么用 fork

官方 SDK 里每条远端音轨（`RemoteAudioTrack`）在创建时就**无条件**把 `AudioRendererAdapter`
挂到 WebRTC 音轨上；WebRTC 于是每 10 ms 递一帧 `AVAudioPCMBuffer`，`MulticastDelegate.notify`
在没有任何订阅者时也照样往串行队列派一个闭包。后台挂着房间、零对话时，这一圈空转是 App
CPU 的大头（7 房间真锁屏占 App CPU 的 67%）。证据、源码行号、实测数字见
[`power-background-2026-12.md`](power-background-2026-12.md) 第 13 项。

上游没有修，所以我们在 fork 上打补丁，App 钉 fork 的提交。**这是长期维护负担**：
每次想跟上游新版本，都要把补丁重新打一遍、重新验证。所以升级时第一件事永远是——
**看上游新版本是不是已经有了等价修复；有了就丢掉对应补丁，能全丢就回到官方。**

## 我们的补丁

按 cherry-pick 顺序。脚本顶部 `PATCHES` 变量是这张表的机器版，两边要一致。

| # | 提交 | 改了什么 | 为什么 | 上游怎么算「已修」 |
|---|---|---|---|---|
| 1 | `2c7cbce5d40b66868789fbcc50abf6806a4ebdf2` | ① 新增 `Sources/LiveKit/Support/OnDemandAttachment.swift`：有订阅者才挂 sink、最后一个走了立刻摘，挂/摘在私有串行队列上做（不占调用方线程、RTC 执行器和协作线程池），每次按「当前」订阅状态对齐，所以任意交错的 add/remove 都收敛到对的终态；② `RemoteAudioTrack` 改用它：第一个 `add(audioRenderer:)` 才 `LKRTCAudioTrack.add(_adapter)`，最后一个 `remove` 后 `remove(_adapter)`；③ `MulticastDelegate.notify` 加 `guard !delegates.isEmpty else { return }`；④ 新增 `Tests/LiveKitCoreTests/OnDemandAttachmentTests.swift`（8 个用例） | 去掉零订阅时每 10 ms 的 buffer 分配 / GCD 派发 / 销毁（第 13 项） | `RemoteAudioTrack.init` 里不再无条件 `add(adapter)`，且挂载跟着渲染器增减走；`notify` 无订阅者早退。两样都有才算全修；只有后者，只能丢掉 ③ |
| 2 | `cf47515934c18b0c5df5cf336946ce1ce284afe1` | `OnDemandAttachment` 加 `teardown` 参数；`RemoteAudioTrack` 销毁时（`invalidate()`）用 `track.park { remove(adapter) }` 摘除，跟官方 2.17.0 的 `deinit` 一样 | 补丁 1 初版在 `deinit` 里经 `blocking` 同步跳 RTC 执行器；断开房间时一大批销毁动作挤在这条串行队列上。改回官方原来的并发释放队列 | 跟着补丁 1 走：补丁 1 丢了它也丢 |

**行为差异**（真机验证时专门看）：`add(audioRenderer:)` 返回后要过一次 WebRTC 阻塞调用才开始收帧，
渲染器可能少收开头 0–1 帧（每帧 10 ms）。App 里用渲染器的两处：`CCVoiceBars`（说话柱子）、
`CCLiveTimeshift`（直播时移，先挂渲染器再压远程音量）。渲染器对象没 `remove` 就被释放时，
sink 会一直挂到音轨销毁——跟官方一样耗电但不出错；App 里两处都成对 `remove`。

## 升级步骤

```
① 看上游 → ② fork 开新分支打补丁 → ③ 跑单测 → ④ App 改钉 → ⑤ 提交推送
→ ⑥ tommy 编译装机 → ⑦ 真机验证 → ⑧ 耗电快检 → ⑨ 更新版本记录
```

①–④ 在 cc-tw 上用脚本做；⑥–⑧ 要 Mac 和真机。

### ① 看上游新版本改了什么

```bash
tools/livekit-sdk-upgrade.sh <新版本>          # 例：2.21.0；默认 dry-run，不推不改
```

脚本会列出：上游从当前基线到新 tag 之间**碰过** `RemoteAudioTrack.swift`、`MulticastDelegate.swift`、
`AudioRenderer.swift`、`RTCMediaTrack.swift`、`RTC.swift`、`Sources/LiveKit/Audio/` 的提交，和标题里带
RemoteAudioTrack / AudioRenderer / MulticastDelegate / 音频引擎等关键词的提交；再把新版本里
`RemoteAudioTrack` 的 init/deinit 和 `MulticastDelegate.notify` 打出来并做粗判断（只是 grep，**结论要人看代码定**）。

另外人工读一遍：

- `CHANGELOG.md` 这几个版本的条目（`git -C <临时克隆> diff <旧基线>..<新版本> -- CHANGELOG.md`），
  或 GitHub Releases 页面。重点：`RemoteAudioTrack`、`AudioRenderer`、`MulticastDelegate`、
  音频引擎 / `AudioManager` / 音频会话、重连和单 PeerConnection 这类会改 App 行为的项；
- 新版本 `Package.swift` 的 `swift-tools-version`（决定 Mac 上要多新的 Xcode）和它自己的依赖
  （`webrtc-xcframework` 等，App 的 `Package.resolved` 要跟着变，脚本第 6 步会打出来）。

**判断**：补丁对应的问题上游已修 → 从脚本 `PATCHES` 里删掉那条（并改本文档补丁表）。
全部已修 → 不用 fork 了，按下面「回退 → 改回官方」改钉官方新版本，跳到 ⑤。

### ② 在 fork 上基于新 tag 开分支、cherry-pick 补丁

分支名 `closecrab/<上游版本>`（如 `closecrab/2.21.0`）。dry-run 已经在临时克隆里试过一遍；
没冲突的话，真做就是：

```bash
tools/livekit-sdk-upgrade.sh 2.21.0 --test --push --pin-app
```

脚本做的事：`cherry-pick -x`（说明里留「cherry picked from」方便追溯），顺手删掉说明里的 AI 署名行；
`--test` 不过不推；fork 上已有同名分支不覆盖。

**有冲突**：脚本停下、保留临时克隆并打印冲突文件。进去手工解决 →
`git cherry-pick --continue` → 剩下的补丁接着 `git cherry-pick -x` → `git push origin closecrab/<版本>` →
`tools/livekit-sdk-upgrade.sh --pin-commit <新 HEAD 完整提交号>` 改钉 App。手工解决后**别再用版本号跑脚本**，
它会从 tag 重建分支，冲掉手工结果。

### ③ 跑 fork 单测

`--test` 在 docker `swift:6.2` 里跑。**只能跑一部分**：整个 LiveKit 包依赖 Apple 专有的
`LiveKitWebRTC` 二进制，Linux 编不了；脚本只把补丁自己的 `OnDemandAttachment.swift`、
`MulticastDelegate.swift` 和 `OnDemandAttachmentTests.swift` 抽出来，配上 Linux 替身
（`Loggable` / `StateSync` / `NSHashTable`）单独编、跑 8 个用例（6 个挂/摘、2 个 notify）。
`RemoteAudioTrack.swift` 本身只有 ⑥ 在 Mac 上随 App 一起编时才验得到。

单测编不过、而补丁 cherry-pick 是干净的，多半是上游给这两个文件加了新依赖——在脚本 `run_tests`
的 `LinuxStubs.swift` 里补替身即可。在 Mac 上可以跑全量：`swift test --filter OnDemandAttachmentTests`。

### ④ App 改钉新提交

`--pin-app`（必须和 `--push` 一起；cherry-pick 每次提交号都不同，没推的提交 Xcode 拉不到）或
`--pin-commit <SHA>`。脚本：

- 精确替换 `project.pbxproj` 里 `XCRemoteSwiftPackageReference "client-sdk-swift"` 那块：
  `repositoryURL = "https://github.com/yangwhale/client-sdk-swift"`、`kind = revision; revision = <SHA>;`；
- 在 docker 里起一个模拟 App 根工程的小包（fork 钉 revision ＋ `components-swift` 钉现在的版本），
  `swift package resolve` 一次，用解出的**全套 pin** 重写 `Package.resolved`
  （SDK 升级常带着 `webrtc-xcframework` 等一起变）；会核对 `client-sdk-swift` 只剩 fork 一条；
- 打印 `git diff`，**不自动提交**。

`Package.resolved` 的 `originHash` 保留旧值，Xcode 打开时会自己刷新——tommy 编完如果这一行有变化，一起提交即可。

**其他包的约束**：`components-swift` 也依赖官方 `client-sdk-swift`（0.1.7 写的是 `from: "2.13.0"`）。
同一个 identity，根工程的依赖优先，fork 会覆盖它（4335d59 那次核过，脚本每次也核）。要留意的是
**大版本**：上游出 3.x 时 `from: 2.x` 的约束就不再兼容，得先看 `components-swift` 有没有跟进的版本。
脚本第 6 步会把两边的约束打出来。

### ⑤ 提交、推送

```bash
cd ~/agent-starter-swift-pipeline
git fetch origin && git rebase origin/feat/chat-pipeline
git add VoiceAgent.xcodeproj/project.pbxproj \
        VoiceAgent.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved \
        docs/livekit-sdk-upgrade.md tools/livekit-sdk-upgrade.sh
git commit -F <说明文件>        # 写清楚：上游版本、fork 分支、fork 提交、丢了/保留了哪些补丁
git push origin feat/chat-pipeline
```

只 `git add` 自己的文件；不用裸 `git stash`。提交说明不带 AI 署名。

### ⑥ 派 tommy 编译装机

App 只能在 Mac 上编（cc-tw 没有 Xcode）。派 tommy 拉分支、在 Xcode 里 Resolve Package Versions、
编译、装真机。**Santa 规矩：只走公司批准的签名；被 Santa 拦了就停下报告，不找绕过办法。**
新版本 `swift-tools-version` 要求更新的 Xcode 时，先确认 Mac 上的 Xcode 够新。

### ⑦ 真机验证清单

| # | 项 | 怎么看 |
|---|---|---|
| 1 | 说话柱子起落 | bot 说话时柱子跟着跳、停了落回去（`CCVoiceBars`，渲染器按需挂/摘） |
| 2 | 直播时移开头 | 新一段直播回放开头不缺字（补丁可能少收开头 0–1 帧，专门听第一个字） |
| 3 | 切房间 | 来回切，柱子和声音跟着走，不串房间 |
| 4 | 锁屏解锁 | 锁屏后台播放正常，解锁回来柱子、播放状态正常 |
| 5 | 断网重连 | 关 Wi-Fi / 飞行模式再恢复，自动重连、声音恢复（新版本重连逻辑常有改动，重点看） |
| 6 | 按住说话 | 按住时播放暂停、松手继续，录音正常发出 |
| 7 | 连续折腾 20 分钟 | 上面几项混着反复做 20 分钟，不闪退、不卡死 |

### ⑧ 耗电快检（不用全套）

1 房间干净闲置（`S1`，只连当前房间、无对话）跑一组，再录 60 秒 System Trace，跟版本记录里上一行比：

- `AURemoteIO::IOThread` 的 `kevent_id` 应为 **0**（官方 SDK 时 53–93 次/秒）——这是补丁有没有生效的直接判据；
- App CPU、空闲唤醒/分不应比上一版高。

`S1` 一组可以用 `SCENARIOS="S1" UITests/run-power-ab.sh <xctestrun> <UDID>`（tommy 在 Mac 上跑，
用法见脚本头部注释）；量法和坑见 [`power-background-2026-12.md`](power-background-2026-12.md)「先讲怎么量的」。

### ⑨ 更新版本记录

在下面「版本记录」表加一行；同时改脚本顶部 `CURRENT_BASE_TAG` / `CURRENT_BASE_COMMIT` /
`CURRENT_FORK_BRANCH` / `CURRENT_FORK_COMMIT` / `PATCHES`（脚本最后会打印该填的值），
以及本文档「现状一览」和补丁表里的提交号。

## 回退

**改回上一个 fork 提交**：

```bash
tools/livekit-sdk-upgrade.sh --pin-commit <上一个提交的完整 40 位提交号>   # 看版本记录表
```

或者直接 `git revert` 改钉的那个 App 提交。

**改回官方**（不要 fork 了，或者 fork 出问题要立刻止血）：手工改两处——

- `project.pbxproj` 里 `XCRemoteSwiftPackageReference "client-sdk-swift"`：
  `repositoryURL = "https://github.com/livekit/client-sdk-swift";`，
  `requirement` 改成 `kind = upToNextMajorVersion; minimumVersion = <版本>;`（例：`2.17.0`）；
- `Package.resolved` 里 `client-sdk-swift` 那条：`"location" : "https://github.com/livekit/client-sdk-swift"`，
  `"state" : { "revision" : "<该版本 tag 的提交>", "version" : "<版本>" }`。
  2.17.0 是 `f07831a7f06bca9e2fc2e136db591b7b42f16d8d`。换了版本的话其他 pin 也可能要变，让 Xcode Resolve 一次再提交。

App 代码不用动：fork 和官方 API 完全一样。

## 版本记录

| 日期 | 上游版本 | fork 分支 | fork 提交 | App 提交 | 验证结果摘要 |
|---|---|---|---|---|---|
| 2026-12-20 | v2.17.0 | `closecrab/on-demand-audio-renderer` | `cf47515` | `4335d59` | S1：AURemoteIO `kevent_id` 53–93/s → 0、`madvise` 3270 → 0、App CPU ~1.5% → ~0.78%、空闲唤醒约减半；说话时渲染器按需挂/摘生效；功能压测 0 闪退；S7-lock 未测完 |

## 维护约定

- 每次升级、改补丁、丢补丁、回退，**同一个提交里**更新：本文档（现状一览、补丁表、版本记录）
  ＋ 脚本顶部「当前状态」变量。
- 脚本步骤或判断规则变了（比如上游挪了文件、单测替身要补），文档和脚本一起改。
- 上游合并了等价修复后，优先回到官方，结束 fork 维护。
- 耗电依据的来龙去脉留在 [`power-background-2026-12.md`](power-background-2026-12.md) 第 13 项，本文档只管「怎么升」。
