#if os(iOS)

import AVFoundation
import Foundation
import Observation

/// 后台闲置休眠 —— 动手那一层（iPhone / iPad）。规则全在 `CCIdleSleepPolicy`（离线测过），
/// 全局联动（别的设备上的操作也复位）的接线在 `CCAttention`。
///
/// ## 后台能不能数满 30 分钟
///
/// 能，而且这正是要解决的问题本身：App 声明了 `UIBackgroundModes: audio`，后台时音频会话常驻激活
/// （`CCAudioSessionPolicy` 两种模式都常驻 playAndRecord）、WebRTC 播放引擎连着房间在跑、
/// 「独占音频」开着时还挂着后台麦（`CCBackgroundMic`）—— iOS 不挂起正在用音频的 App，
/// 12-17 / 12-19 两轮耗电分析看到的就是「后台一直不被挂起」。进程在跑，`Task.sleep` 就会按时醒。
///
/// 最稳的写法照样兜着：**不数 tick，比墙上时钟**。定时器只是「到截止时刻来看一眼」，
/// 醒来用 `Date()` 跟起点比；万一 iOS 提前挂起了 App（那本来就省电了），下次任何回调进来
/// （回前台 / 网络切换 / 属性变化 / 遥控命令）都会先 `evaluate()` 一次，过了点就收。
///
/// ## 睡的时候做什么（顺序见 `CCIdleSleepPolicy.sleepSteps`）
///
/// 停后台挂麦 → 停本地播放 → 停每秒进度轮询 → 撤 Now Playing → 断开所有房间（`wantConnected = false`，
/// 不触发重连；锁屏实时活动随之结束）→ `setActive(false)` 交还音频会话。没有活跃音频以后 iOS 会按常规挂起 App。
///
/// ## 醒
///
/// **只有回前台能叫醒。** 后台叫醒（手表 / 别的设备上的操作）要重开音频会话、重连全部房间，
/// 而后台起音频 iOS 不保证成功 —— 做一半比不做更糟。回前台：恢复会话 → 重连原来连着的全部房间
/// （`CCRooms.resumeFromIdle` → `startAll`）→ bot 那张嘴进房时聊天页照常补拉（`cc.history`），
/// 挂起期间的回复由此补回；回复音频照旧按需 `cc.audio` 取。
///
/// Mac 上不做（Mac 没有「挂起」这回事，也不靠电池撑一整天），整个文件只在 iOS 编。
@MainActor
@Observable
final class CCIdleSleep {
    static let shared = CCIdleSleep()

    /// 已经睡了（诊断页 / 日志看）。
    private(set) var asleep = false
    /// 最近一次睡 / 醒的时刻。
    private(set) var lastSleepAt: Date?
    private(set) var lastWakeAt: Date?

    @ObservationIgnored private var clock = CCIdleSleepPolicy.Clock()
    @ObservationIgnored private weak var rooms: CCRooms?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// 睡之前房间是连着的（用户没挂断）—— 醒来要连回去。用户自己挂断的不替他连。
    @ObservationIgnored private var reconnectOnWake = false
    @ObservationIgnored private var sleeping: Task<Void, Never>?

    private init() {}

    /// 诊断页那一行。
    var summary: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let s = lastSleepAt.map { "睡 \(f.string(from: $0))" } ?? "没睡过"
        let w = lastWakeAt.map { " · 醒 \(f.string(from: $0))" } ?? ""
        return "\(CloseCrabConfig.shared.idleSleep.label) · \(s)\(w)"
    }

    func attach(rooms: CCRooms) {
        self.rooms = rooms
    }

    private var choice: CCIdleSleepPolicy.Choice { CloseCrabConfig.shared.idleSleep }

    // MARK: - 入口

    /// scenePhase 变了（`CCRootView` 调，**要在别的前后台处理之前**：回前台先把会话恢复，再谈重连。
    /// 唯一排在它前面的是 `CCPlaybackRemote.setForeground`，休眠中它什么都不动，理由见 `CCRootView`）。
    func scene(active: Bool) {
        let now = Date()
        if active {
            if clock.enterForeground(now: now) { wake() }
            cancelTimer()
        } else {
            clock.enterBackground(now: now)
            evaluate()
        }
    }

    /// 用户在后台的动作（锁屏卡片 / 耳机 / 手表…）。前台时调也无妨（前台本来不计时）。
    func touch(_ i: CCIdleSleepPolicy.Interaction) {
        evaluate()                 // 先看一眼：已经过点了的话这一下不该把它续上
        if clock.note(.user(i), now: Date()) {
            CCPTTTrace.mark("闲置计时复位（\(i.rawValue)）")
        }
        evaluate()
    }

    /// 别的设备上的操作（服务端广播的最后活跃时刻，`CCAttention.remote` 调）。
    func noteRemote(at t: Date) {
        evaluate()
        if clock.noteRemote(at: t, now: Date()) {
            CCPTTTrace.mark("闲置计时复位（别的设备上的操作）")
        }
        evaluate()
    }

    /// 设置里改了时长。
    func settingChanged() { evaluate() }

    /// 外接麦模式进 / 出（`CCExternalMic`）：开着期间不睡，拔掉那一刻重新数（规则见 `Clock.setKeepAwake`）。
    func externalMicChanged(_ on: Bool) {
        clock.setKeepAwake(CCExternalMicRules.blocksIdleSleep(modeActive: on), now: Date())
        CCPTTTrace.mark("闲置休眠：外接麦模式\(on ? "开着，不睡" : "关了，从现在重新计时")")
        evaluate()
    }

    /// 看一眼到没到点；到点就睡，没到就把定时器定到截止时刻。任何回调都可以随手调。
    func evaluate() {
        switch clock.check(now: Date(), choice: choice) {
        case .idle:
            cancelTimer()
        case let .wakeAt(d):
            schedule(d)
        case .sleep:
            cancelTimer()
            sleep()
        }
    }

    // MARK: - 定时器

    private func schedule(_ deadline: Date) {
        cancelTimer()
        let delay = max(0, deadline.timeIntervalSinceNow)
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.timer = nil
            self.evaluate()
        }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    // MARK: - 睡 / 醒

    private func sleep() {
        guard !asleep else { return }
        asleep = true
        lastSleepAt = Date()
        reconnectOnWake = rooms?.wantConnected ?? false
        let minutes = choice.rawValue
        CCPTTTrace.mark("闲置 \(minutes) 分钟没互动 → 休眠（醒来\(reconnectOnWake ? "重连" : "不重连，用户本来就挂断了")）")
        CCDiagLog.log("CCIdleSleep", "后台闲置 \(minutes) 分钟 → 休眠")
        CCPowerMeter.shared.mark("idle_sleep")
        sleeping = Task { @MainActor [weak self] in
            guard let self else { return }
            for step in CCIdleSleepPolicy.sleepSteps {
                // 睡到一半用户回来了：剩下的不做（醒的那条路会把做过的恢复）。
                guard self.asleep else { return }
                await self.perform(step)
                CCPTTTrace.mark("休眠：\(step.rawValue)")
            }
            // 兜底：断开房间后 WebRTC 引擎停下要一点时间，第一次交还会话可能被「I/O 还在跑」拒掉。
            try? await Task.sleep(for: .seconds(3))
            if self.asleep, !Task.isCancelled { CCAudioSessionPolicy.shared.retryIdleRelease() }
            self.sleeping = nil
        }
    }

    private func perform(_ step: CCIdleSleepPolicy.Step) async {
        switch step {
        case .stopBackgroundMic:
            CCBackgroundMic.shared.suspendForIdle()
        case .stopLocalPlayback:
            CCLiveTimeshift.shared.jumpToLatest()
            if CCLocalReplyPlayer.shared.room != nil { CCLocalReplyPlayer.shared.stop() }
        case .stopProgressPolling:
            CCPlaybackRemote.setIdleSuspended(true, slots: rooms?.slots ?? [])
        case .clearNowPlaying:
            CCNowPlaying.shared.clear()
        case .disconnectRooms:
            await rooms?.suspendForIdle()
        case .releaseAudioSession:
            CCAudioSessionPolicy.shared.setIdleSuspended(true)
        }
    }

    private func wake() {
        guard asleep else { return }
        asleep = false
        lastWakeAt = Date()
        sleeping?.cancel()
        sleeping = nil
        CCPTTTrace.mark("回前台 → 从休眠恢复（\(reconnectOnWake ? "重连全部房间" : "不重连")）")
        CCDiagLog.log("CCIdleSleep", "回前台 → 恢复")
        CCPowerMeter.shared.mark("idle_wake")
        // 顺序：先把会话要回来（播放引擎起来时会话得是激活的），再放开轮询、连房间。
        CCAudioSessionPolicy.shared.setIdleSuspended(false)
        CCPlaybackRemote.setIdleSuspended(false, slots: rooms?.slots ?? [])
        if reconnectOnWake, let rooms {
            reconnectOnWake = false
            Task { await rooms.resumeFromIdle() }
        }
    }
}

#endif
