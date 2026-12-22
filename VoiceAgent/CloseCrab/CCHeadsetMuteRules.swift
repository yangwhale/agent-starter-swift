import Foundation

/// 耳机静音手势 ＝ 按住说话（Chris 2026-12-22 17:42 / 17:46）的**纯逻辑**，只依赖 Foundation，离线可测
/// （`Tests/CCHeadsetMuteRulesTests.swift`）。动手那一层在 `CCHeadsetMute`。
///
/// 场景：没插外接麦、只戴 AirPods、「独占音频」开着、手机多半锁屏。捏一下 ＝ 解除静音，叮，开始说；
/// 再捏一下 ＝ 静音，咻，发出去。跟外接麦上那颗静音键一样，只是**直接用系统给的静音信号**，不看声音强度。
///
/// 为什么走静音手势而不是播放键：耳机的麦被占着的时候，捏一下多半不再当播放 / 暂停，而是「静音」手势
/// （Mac 上别人实测过；iPhone 上是推断，这一版就是来验的）。万一仍然发播放键，老路（`CCNowPlaying.headset`）照旧接着，
/// 两样都来时只认先到的静音手势（`swallowsRemoteSingle`）。
nonisolated enum CCHeadsetMuteRules {
    /// 该不该在这个模式里。外接麦优先；麦常开（实时流）时不进 —— 静音是整个 App 一起静的。
    static func shouldBeActive(exclusive: Bool, bluetoothInput: Bool, externalMic: Bool, micAlwaysOn: Bool) -> Bool {
        exclusive && bluetoothInput && !externalMic && !micAlwaysOn
    }

    enum Action: Equatable, Sendable {
        /// 调系统接口把 App 输入设成静音 / 不静音。
        case setMuted(Bool)
        case press
        case release
    }

    static let idleLabel = "耳机：捏一下说话，再捏发送"
    /// 静音手势之后这么久以内的「捏一下」遥控命令当成同一下，不重复响应。
    static let sameGesture: TimeInterval = 0.8

    /// 账本。`muted` 是我们认为系统此刻的静音状态：**自己设之前先改它**，设完系统回来的同值通知就是回声，忽略。
    struct State: Equatable, Sendable {
        private(set) var active = false
        private(set) var muted = false
        private(set) var lastGestureAt: Date?

        /// 进模式：先静音，等捏。
        mutating func enter() -> [Action] {
            guard !active else { return [] }
            active = true
            lastGestureAt = nil
            return mute(true)
        }

        /// 出模式：正在讲的按松手发出去；一定要解除静音，不然别的录音全是空的。
        mutating func exit(held: Bool) -> [Action] {
            guard active else { return [] }
            active = false
            lastGestureAt = nil
            muted = false
            return (held ? [.release] : []) + [.setMuted(false)]
        }

        /// 系统说静音状态变了。
        /// - Parameter held: 现在有没有在录（谁按的都算）。
        mutating func changed(muted now: Bool, held: Bool, at t: Date) -> [Action] {
            guard active, now != muted else { return [] }      // 没变 ＝ 自己设的回声
            muted = now
            lastGestureAt = t
            if now { return held ? [.release] : [] }
            return held ? [] : [.press]
        }

        /// 按下没被接（房间没连上、还在忙）：静回去，下一次捏仍然是「开始说」。
        mutating func pressRefused() -> [Action] { active ? mute(true) : [] }

        /// 别的地方按下了说话（屏幕、播放键那条老路）：先解除静音，不然录到的是空的。
        mutating func recordingWillStart() -> [Action] { active ? mute(false) : [] }

        /// 录完了（松手、到最长时长、取消、失败）：回到静音。
        mutating func recordingDidEnd() -> [Action] { active ? mute(true) : [] }

        /// 接口没设成：账本改回系统真实的状态。
        mutating func sync(muted actual: Bool) { muted = actual }

        /// 刚处理过静音手势，又来一条「捏一下」的遥控命令：同一下，吞掉。
        func swallowsRemoteSingle(at t: Date) -> Bool {
            guard active, let g = lastGestureAt else { return false }
            let d = t.timeIntervalSince(g)
            return d >= 0 && d < CCHeadsetMuteRules.sameGesture
        }

        private mutating func mute(_ on: Bool) -> [Action] {
            guard muted != on else { return [] }
            muted = on
            return [.setMuted(on)]
        }
    }
}
