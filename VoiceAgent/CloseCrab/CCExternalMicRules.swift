import Foundation

/// 外接麦的物理静音键 ＝ 按住说话按钮 —— 纯规则，只依赖 Foundation（`Tests/CCExternalMicRulesTests.swift`）。
/// 动手那一层在 `CCExternalMic`（只做 iPhone / iPad，走 `CCBackgroundMic` 的常开引擎；Chris 12-21 15:13：Mac 没这个需求）。
///
/// ## 要什么（Chris 2026-12-21 15:01 / 15:06）
///
/// iPhone 插着 USB 外接麦（猛犸 Moma），麦上有个**开关式**静音键（按一下开、再按一下关）。
///
/// 1. 插上：自动切「独占音频」＋ 麦克风常开，一直采集外接麦，锁屏也能采。
/// 2. 拔掉：回到插之前的样子（独占音频原来开就开、关就关；输入回手机麦 —— 这条由 `CCInputPickRules` 管）。
/// 3. 输入从全零变成有声 ⇒ 完全等于按下按住说话（同一声「叮」、同一套暂停播放、开始录）。
/// 4. 再变回全零 ⇒ 等于松手（同一套发送：`cc.voice`、输入框附件照带）。
///
/// ## 判据是「零 vs 非零」，不是音量门槛
///
/// 12-21 14:58 Chris 录的只开关麦那段（`voice-regression/audio/app-20261221/041.wav`，48 kHz int16）：
/// **关麦时每个采样点精确为 0**；开麦不说话的底噪每 10 ms 峰值最小 5、一般 55–170；关麦前那下咔哒峰值约 700。
/// 录的时候会话 mode 是 `.default`（没有回声消除），零是真零。所以按「每 10 ms 一小块里有没有 |x| > 2」判开 / 关，
/// 留 2 个 int16 刻度的容差，不按音量猜。
///
/// ## 去抖
///
/// 静音键是机械开关，主要防按键弹跳和缓冲边界：连续「有声」够 `openHold`（100 ms）才算开麦，
/// 连续全零够 `closeHold`（300 ms）才算关麦。时长按**采样数**累计，不看墙上时钟、不看回调一块多大 ——
/// 采样率、缓冲大小换了（路由切换、iOS 给的块从 2048 变 4800）结论一样。
///
/// ## 进模式时麦已经开着
///
/// 只有「从全零变成有声」才算按下。刚进模式（插上 / App 启动时就插着 / 引擎重挂）时还没见过全零，
/// 麦开着也**不**当按下 —— 不然插上那一下就莫名其妙开录。要先见到一次连续全零（关麦），之后开麦才算。
/// 界面上这时写「先关麦，再开即说」。
nonisolated enum CCExternalMicRules {
    /// 连续有声多久算开麦（秒）。
    static let openHold: TimeInterval = 0.1
    /// 连续全零多久算关麦（秒）。
    static let closeHold: TimeInterval = 0.3
    /// 刚开始检测（插上 / 引擎重挂）时，要**更长**的连续全零才算「见过关麦」（秒）。
    ///
    /// Chris 12-21 16:21：麦开着插上，还没关麦就开录了，第一次关麦把没准备好的那段发了出去。
    /// 推断原因：引擎刚起 / 路由切换重挂时，输入头一小段送的是全零缓冲（设备还没出数），
    /// 凑够 300 ms 就被当成「关过麦」，紧接着真实底噪进来 ⇒ 按下。
    /// 所以等关麦这一步改成：先丢掉 `warmup` 那一截不数，再要求连续全零够 `armHold`。
    static let armHold: TimeInterval = 0.8
    /// 每次开始检测后先丢掉不数的时长（秒）：引擎 / 设备起步那几百毫秒的假全零。
    static let warmup: TimeInterval = 1.0
    /// 判零 / 非零的小块长度（秒）。块内任何一个采样超过容差 ⇒ 这一块算「有声」。
    static let chunk: TimeInterval = 0.01
    /// 「零」的容差，按 int16 刻度：|x| ≤ 2 算零（041.wav 开麦底噪每 10 ms 峰值最小 5）。
    static let zeroToleranceInt16 = 2
    /// 同一个容差换成浮点采样（AVAudioEngine 给的是 Float32，满刻度 1.0 ＝ int16 的 32768）。
    /// 取 2.5 个刻度：16 位源换成浮点后 2 刻度是 6.1e-5 算零、3 刻度 9.2e-5 不算，中间留半格防舍入。
    static let zeroTolerance: Float = (Float(zeroToleranceInt16) + 0.5) / 32768

    /// 有没有插着外接麦：输入里有 USB / Lightning 麦、线路输入（`CCInputPickRules.Kind.external`）。
    /// iOS 传「当前输入 ＋ 可选输入」，Mac 传「系统默认输入」那一个。
    static func externalPresent(_ inputs: [CCInputPickRules.Kind]) -> Bool {
        inputs.contains(.external)
    }

    /// 后台闲置休眠要不要让路：外接麦模式开着时不睡（不然锁屏一阵子引擎被停，开麦就没反应）。
    /// 接线在 `CCIdleSleep.evaluate`（`CCIdleSleepPolicy.Clock.setKeepAwake`）。
    static func blocksIdleSleep(modeActive: Bool) -> Bool { modeActive }

    /// 外接麦模式开着时 `cc.voice` 字节流 attributes 多带的键（Chris 12-22 12:00 / 12:03：锁屏只拿麦克风时，
    /// 发一句话希望马上有个响应）。服务端（`channels/livekit.py` 的 `_VOICE_EXTMIC_ATTR`）见到 `cc.extmic=1`、
    /// 转写出文字就立刻念一句 Zello 式即时应答（「Copy that，马上整！」这类，不用模型、中间提示那一档）。
    /// 老服务端不认这个键，忽略。Mac 没有外接麦模式，永远不带。
    static let voiceAttr = "cc.extmic"

    /// 发 `cc.voice` 时要合进 attributes 的那部分：模式开着 ⇒ `["cc.extmic": "1"]`，否则空（跟原来一样）。
    static func voiceAttributes(modeActive: Bool) -> [String: String] {
        modeActive ? [voiceAttr: "1"] : [:]
    }

    // MARK: - 模式：插 / 拔

    /// 外接麦模式。主线程上用（路由变化 / 用户切独占音频开关）。
    struct Mode: Equatable, Sendable {
        enum Action: Equatable, Sendable {
            /// 把「独占音频」开关设成这个值（iOS）。
            case setExclusive(Bool)
            /// 进模式：开常开采集、开始零 / 非零检测。
            case startCapture
            /// 出模式：停检测（正在讲的那段按松手发出去，见 `Gate.reset`）、常开采集不再因为外接麦挂着。
            case stopCapture
        }

        /// 在外接麦模式里。
        private(set) var active = false
        /// 进模式前「独占音频」是开是关 —— 拔掉时恢复成它。nil ＝ 不用恢复（没进过模式，或进模式后用户自己切过开关）。
        /// **要持久化**（`CCStore.externalMicPriorExclusive`）：插着外接麦时 App 被杀，下次启动还得知道拔掉后该回到哪。
        private(set) var priorExclusive: Bool?
        /// 管不管「独占音频」（iOS 管；留着这个开关是为了将来别的平台只要检测、不碰独占设置时能直接用）。
        let managesExclusive: Bool

        /// - Parameter savedPrior: 上次存下来的 `priorExclusive`（App 重启接着用）。
        init(managesExclusive: Bool, savedPrior: Bool? = nil) {
            self.managesExclusive = managesExclusive
            priorExclusive = managesExclusive ? savedPrior : nil
        }

        /// 路由（输入设备）变了，或启动时第一次看。
        /// - Parameters:
        ///   - externalPresent: 现在插着外接麦吗（`CCExternalMicRules.externalPresent`）。
        ///   - exclusive: 「独占音频」此刻开着吗。
        mutating func route(externalPresent: Bool, exclusive: Bool) -> [Action] {
            if externalPresent {
                guard !active else { return [] }
                active = true
                var out: [Action] = []
                if managesExclusive {
                    // 启动时就插着、上次存过 prior（上次插着时被杀）：沿用老的 prior —— 此刻的「开」是我们上次替他开的。
                    if priorExclusive == nil { priorExclusive = exclusive }
                    if !exclusive { out.append(.setExclusive(true)) }
                }
                out.append(.startCapture)
                return out
            }
            // 没插着
            var out: [Action] = []
            if active {
                active = false
                out.append(.stopCapture)
            }
            // 恢复插之前的独占设置。不在模式里但存着 prior ＝ 上次插着时 App 被杀、这次启动时已经拔了：照样恢复。
            if managesExclusive, let prior = priorExclusive {
                priorExclusive = nil
                if prior != exclusive { out.append(.setExclusive(prior)) }
            }
            return out
        }

        /// 用户自己切了「独占音频」开关（不是我们替他切的）。模式里切过 ⇒ 他接管了，拔掉时不再改回去。
        mutating func userSetExclusive() {
            guard active else { return }
            priorExclusive = nil
        }
    }

    // MARK: - 开关检测：零 / 非零 → 按下 / 松开

    enum Event: Equatable, Sendable {
        /// 开麦了 ⇒ 按下按住说话
        case press
        /// 关麦了（或拔掉时正在讲）⇒ 松手发送
        case release
    }

    /// 检测器状态。
    enum GateState: Equatable, Sendable {
        /// 刚开始检测，还没见过信号（Chris 12-21 17:27 定的规则）：插上后**第一次有声只算「发射器连上了」**，不算按下。
        /// 全零在这里不管 —— 发射器没开机、引擎起步的假全零都是全零，跟关麦分不开。
        /// 典型：无线接收器先插上、发射器关着（全零），开机那一下底噪进来，原来会被当成开麦（16:41）。
        /// Chris 17:30：接收器没插上时发射器的静音键按不动，所以「开着机但静着音插上」不会发生。
        case waitingForSignal
        /// 见过信号了，等第一次关麦：麦开着也不算按下（见类注释「进模式时麦已经开着」）。
        case waitingForClose
        /// 关着麦，等开麦。
        case armed
        /// 开着麦（已经发过「按下」），等关麦。
        case talking
    }

    /// 零 / 非零状态机。音频线程上用（调用方自己加锁），值类型，测试直接推。
    struct Gate: Equatable, Sendable {
        private(set) var state: GateState = .waitingForSignal
        /// 开始检测后还要丢掉多少秒不数（见 `warmup`）。
        private(set) var warmupLeft: TimeInterval = CCExternalMicRules.warmup
        /// 连续「有声」累计的秒数（按采样数算）。
        private(set) var openRun: TimeInterval = 0
        /// 连续全零累计的秒数。
        private(set) var closeRun: TimeInterval = 0
        /// 没凑满一小块的采样：已经有几个、里面有没有超过容差的、按哪个采样率数的。
        private var partialCount = 0
        private var partialOpen = false
        private var partialRate: Double = 0

        init() {}

        /// 喂一块浮点采样（单声道，或多声道里的一路）。跨块凑满 `chunk` 才判一次。
        /// 采样率变了（引擎重挂、换设备）⇒ 没凑满的那一截作废、从新采样率重新数（状态和累计不清）。
        /// 一块很长时可能同时出「松开」和「按下」，按发生顺序返回。
        mutating func feed(_ samples: UnsafeBufferPointer<Float>, sampleRate: Double) -> [Event] {
            guard sampleRate > 0 else { return [] }
            if sampleRate != partialRate {
                partialRate = sampleRate
                partialCount = 0
                partialOpen = false
            }
            let per = Swift.max(1, Int((sampleRate * CCExternalMicRules.chunk).rounded()))
            let tol = CCExternalMicRules.zeroTolerance
            var out: [Event] = []
            for x in samples {
                if x > tol || x < -tol { partialOpen = true }
                partialCount += 1
                if partialCount == per {
                    if let e = step(open: partialOpen, seconds: Double(per) / sampleRate) { out.append(e) }
                    partialCount = 0
                    partialOpen = false
                }
            }
            return out
        }

        /// 判好的一小块：有声没有、多长。
        mutating func step(open: Bool, seconds: TimeInterval) -> Event? {
            // 起步那一截不数：假全零不能算关过麦（只在等关麦时才可能处在这段，reset 后才重置）。
            if warmupLeft > 1e-9 {
                warmupLeft -= seconds
                return nil
            }
            if open {
                openRun += seconds
                closeRun = 0
            } else {
                closeRun += seconds
                openRun = 0
            }
            // 1e-9：0.01 × 10 在浮点里不一定正好到 0.1
            let slack = 1e-9
            switch state {
            case .waitingForSignal:
                if openRun + slack >= CCExternalMicRules.openHold { state = .waitingForClose }
                return nil
            case .waitingForClose:
                if closeRun + slack >= CCExternalMicRules.armHold { state = .armed }
                return nil
            case .armed:
                guard openRun + slack >= CCExternalMicRules.openHold else { return nil }
                state = .talking
                return .press
            case .talking:
                guard closeRun + slack >= CCExternalMicRules.closeHold else { return nil }
                state = .armed
                return .release
            }
        }

        /// 停检测（拔掉 / 出模式 / 引擎停了）。正在讲 ⇒ 返回「松开」：**跟松手一样把这段发出去**，不丢。
        /// 之后回到「等信号」—— 重新开始检测（拔插 / 引擎重挂）时第一次有声只算连上，不能直接当按下。
        mutating func reset() -> Event? {
            let wasTalking = state == .talking
            self = Gate()
            return wasTalking ? .release : nil
        }
    }

    // MARK: - 界面

    /// 按住说话按钮待机时的文案（外接麦模式时）。nil ＝ 不在模式里，照原来的「按住说话」。
    static func idleLabel(modeActive: Bool, gate: GateState) -> String? {
        guard modeActive else { return nil }
        switch gate {
        case .waitingForSignal: return "外接麦：等麦克风连上"
        case .waitingForClose: return "外接麦：先关麦，再开即说"
        case .armed, .talking: return "外接麦：开麦即说"
        }
    }

    // 开麦触发的这段在录时的文案在 `CCVoiceNoteRules.externalHeldLabel`（「关麦发送」）——
    // 放那边是因为手表 target 也编 `CCVoiceNoteRules`，不能让它依赖这个文件。
}
