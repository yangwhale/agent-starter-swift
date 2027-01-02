#if os(iOS)
import Observation
import AVFAudio
import Foundation
import LiveKit
#if os(iOS)
import CallKit
import UIKit
#endif

/// 不说话的时候，把麦克风还给别的 App。
///
/// ## 症状
///
/// Chris 2026-09-20：「每一次我要用豆包语音输入法的时候，都得等半天它才能
/// 把麦抢过来。我日常大多数时候那个麦克风都是关着的。」
///
/// ## 为什么会这样（扒的是 client-sdk-swift 2.17.0 的源码，不是猜的）
///
/// 三件事叠在一起：
///
/// 1. **连上房间那一刻必定开一次麦。** `Session.start()` 里：
///    ```swift
///    dispatchesAgent = try await connect()
///    try await room.localParticipant.setMicrophone(enabled: true)   // 无条件
///    ```
///    `preConnectAudio: false` 也绕不过去，它只管「什么时候开」不管「开不开」
///    （详见 `CCMicPolicy` 开头那段）。我们随后立刻按回去，但已经晚了。
///
/// 2. **SDK 里那个标记是粘性的。** `AudioSessionEngineObserver`：
///    ```swift
///    // Sticky: true once recording engaged, cleared when the WebRTC engine stops.
///    var hasRecorded: Bool = false
///    …
///    guard state.isRecordingEnabled || state.hasRecorded else { return .playback }
///    ```
///    只要这一次连接里录过音，音频类别就钉在 `.playAndRecord` 上，**静音不松手**，
///    要等 WebRTC 引擎整个停下来才清。而我们的引擎一直在跑（要放 bot 的声音）。
///
///    这是它**故意**的，注释写着：中途换类别会把苹果的 Voice Processing I/O
///    拆掉、回声消除失效。对「正在通话」是对的 —— 但我们是**挂一整天、偶尔
///    说一句**，两种用法的最优解正好相反。
///
/// 3. **我们同时挂好几个房间，还声明了 `UIBackgroundModes: audio`。**
///    每连一个房间触发一次第 1 条，退到后台也照样占着。
///
/// ## 这个类做什么
///
/// 把「什么时候该占麦克风」这个决定从 SDK 手里拿回来：
///
/// - 关掉它的自动配置（`isAutomaticConfigurationEnabled = false`）——
///   ⚠️ **关掉之后它就彻底不碰 session 了**：不设类别、不激活、也不释放
///   （`configureIfNeeded` 第一行就是 `guard isAutomaticConfigurationEnabled`）。
///   所以这三件事下面都得自己做，少一件就是「一点声音都没有」。
/// - 把自己插进它的观察者链最前面。**不自己去 App 各处埋钩子**：
///   引擎会把 `isRecordingEnabled` 直接递给我们，那是唯一权威的信号，
///   比在 `CCRooms` / `CCMicPolicy` 每个改麦的地方各挂一处可靠得多。
/// - 类别只看当下：**在录音就 `.playAndRecord`，没录音就 `.playback`。**
///   没有那个粘性标记。
///
/// ## ⚠️ 光有上面这些还不够：静音模式也得换
///
/// 默认静音模式是 `.voiceProcessing` —— 它靠把输入节点静音来实现静音，
/// **引擎还在录**，于是 `isRecordingEnabled` 依然是 true，我们这边照样会
/// 判成要占麦。所以 `install()` 里把它切成 `.restart`（静音时真的把录音
/// 引擎停掉）。
///
/// 代价：重新开麦要等引擎重启，比原来慢一点。**这正是我们想换的那笔交易** ——
/// 拿「开口时慢一点」换「不说话时别人能用麦」。
///
/// ## 没有开关了
///
/// 原来整套受设置页「不说话时让出麦克风」控制（默认开），关掉就退回 SDK 原来的行为。
/// Chris 2026-12-16 18:17：「从来没用过」—— 开关删了，行为固定成原来的默认（一直自管）。
/// 真要退回 SDK 行为，得改代码重编。
@MainActor
@Observable
final class CCAudioSessionPolicy {
    static let shared = CCAudioSessionPolicy()

    /// **引擎此刻真的在采集。** 界面拿它当「可以开口了」的判据。
    ///
    /// 为什么不用「按下去了」：那是**意图**，不是事实。按下到真的通，中间
    /// 隔着 `setMicrophone` 的往返，换成 `.restart` 静音模式之后还多一次
    /// 引擎重启。绿灯亮在意图上，人就会对着一个还没通的麦说话，第一个字
    /// 直接丢 —— 而丢字这件事当场看不出来，只能靠「说完发现没人回」发现。
    ///
    /// 为什么不用 `LocalMedia.isMicrophoneEnabled`：那是**轨道**的状态，
    /// 比意图准，但仍然不等于「音频引擎已经在往里灌采样」。这一条是引擎
    /// 自己报上来的，是这条链上最靠后、也最接近事实的那个信号。
    var isCapturing = false

    /// 真机上用来确认它到底有没有生效 —— 诊断页读这个。
    /// 没有这行的话，「改了没效果」和「改了但没跑到」长得一模一样。
    var lastApplied: String = "（还没配置过）"

    /// 最近一次自愈：什么时候、为什么。诊断页看这个。
    var lastRecovery = "（还没发生过）"

    /// 激活失败退避重试进行中且仍未恢复时，顶部显示的可见提示条文案（`CCRootView` 读这个）。
    var recoveryBannerTitle: String?
    var recoveryBannerDetail: String?
    var recoveryFailures: Int = 0
    @ObservationIgnored var recoveryState = CCAudioRecoveryRules.Backoff.State()
    @ObservationIgnored var retryTask: Task<Void, Never>?
    @ObservationIgnored var disconnectReleaseTask: Task<Void, Never>?

    /// 「已让出」状态（被其他 App / 输入法打断，或遇 !pri / cannotInterruptOthers / isOtherAudioPlaying）：
    /// 停录音与放音、不重试、回前台不自检激活，只等 shouldResume / 被动静默≥2s / 用户主动操作恢复。
    var isYielded = false
    var yieldReason: String?
    @ObservationIgnored var yieldState = CCAudioRecoveryRules.AudioYield.State()
    @ObservationIgnored var passiveProbeTask: Task<Void, Never>?
    @ObservationIgnored var callEndRestoreTask: Task<Void, Never>?
    #if os(iOS)
        @ObservationIgnored var callObserver: CXCallObserver?
        @ObservationIgnored var callObserverRelay: CallObserverRelay?
    #endif

    /// CallKit 当前是否有活跃通话（`!call.hasEnded`）。visionOS 上无 Telephony 恒为 false。
    var hasActivePhoneCall: Bool {
        #if os(iOS)
            return callObserver?.calls.contains { !$0.hasEnded } ?? false
        #else
            return false
        #endif
    }

    /// 界面低调提示文案（仅语音常开 / 头部控制处于已让出态时显示，不弹失败）。
    var yieldedHint: String? {
        guard isYielded, voiceMode.keepsVoiceAlwaysOn else { return nil }
        return CCAudioRecoveryRules.AudioYield.yieldedHintText
    }

    /// 只有无喇叭蓝牙麦（如大疆 DJI Mic Mini 2）且没有其他耳机时的顶部轻提示（同一次连接只弹一次，自动 8 秒收起）。
    var micOnlyNotice: String?
    @ObservationIgnored var micOnlyNoticeTask: Task<Void, Never>?

    func handleMicOnlyNotice(_ action: CCInputPickRules.BluetoothHFP.NoticeAction) {
        switch action {
        case .none:
            break
        case let .show(text):
            micOnlyNotice = text
            micOnlyNoticeTask?.cancel()
            micOnlyNoticeTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled else { return }
                self?.micOnlyNotice = nil
            }
            log("无喇叭蓝牙麦提示：\(text)")
        case .dismiss:
            dismissMicOnlyNotice()
        }
    }

    func dismissMicOnlyNotice() {
        micOnlyNoticeTask?.cancel()
        micOnlyNoticeTask = nil
        if micOnlyNotice != nil { micOnlyNotice = nil }
    }

    /// 静音模式设成了什么。
    ///
    /// ## 为什么这条必须上诊断页
    ///
    /// `.restart` 是「让出麦克风」成立的**前提**：默认那个 `.voiceProcessing`
    /// 的静音法是「引擎照录、只把输入置零」，那样闭麦期间麦克风仍然被占着。
    /// 设失败的话整个功能静默退化 —— 开关看着是开的、策略也装上了、
    /// 诊断页一切正常，**只有麦克风灯还亮着**。
    ///
    /// ⚠️ 原来它只 `print` 一行。2026-09-21 Chris 报「让出不生效」时，
    /// 我手上有诊断页却**分不清是这里失败了还是自愈把麦抢回去了** ——
    /// 两者在诊断页上长得一模一样。
    /// ⇒ **一个功能的前提条件，要跟这个功能的状态摆在一起看得见。**
    var muteMode = "（还没设过）"

    /// 最近十几条音频事件，带毫秒时间戳。诊断页看这个。
    ///
    /// Chris 2026-10-05：「bot 在放的时候按语音输入法，要等好几秒才切过来。」
    /// 那几秒落在哪一步 —— 系统打断我们、我们的引擎停下、别人拿到设备、
    /// 还是我们又把会话抢了回来 —— **没有时间戳就只能猜**。
    /// 这里把打断开始/结束、路由变化、每次 setCategory/setActive 的结果按时间排好，
    /// 一次测试就能看出时间花在谁身上。
    var timeline: [String] = []

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    /// `persist`：顺带写进落盘的诊断日志（`CCDiagLog`，标签 `audio`）。`CCPTTTrace` 自己落盘（标签 `ptt`、时间更准），
    /// 转进这里时传 false，免得同一行写两遍。
    func log(_ text: String, persist: Bool = true) {
        if persist { CCDiagLog.shared.write("audio", text) }
        timeline.append("\(Self.stamp.string(from: Date())) \(text)")
        // 40 条：按住说话一次按下就有十来行分步计时（CCPTTTrace），14 条装不下一次完整的。
        if timeline.count > 40 { timeline.removeFirst(timeline.count - 40) }
    }

    /// 最近一次引擎通过 `AudioEngineObserver` 报上来的放音 / 录音状态（只读，供 `CCPowerMeter` 打点）。
    var engineFlags: (playout: Bool, recording: Bool)? { observer.engineFlags() }

    let observer = Observer()
    var installed = false
    var recoveryInstalled = false
    /// 我们自己管类别时，最后一次算出来的那套。自愈要原样再设一遍。
    ///
    /// ⚠️ **释放那条路不写它**（`report` 传的 `config` 是 nil）。
    /// 所以让出麦克风之后，这里存的仍然是「上一次录音用的那套」——
    /// 见 `isReleased`，自愈必须先看那个再决定要不要用这份配置。
    var lastConfig: AudioSessionConfiguration?

    /// 「只放音」时用的类别。**替换 LiveKit 自带的 `.playback`，只差一个选项。**
    ///
    /// SDK 那份是 `categoryOptions: [.mixWithOthers]`（源码注释：对听众来说混音是对的）。
    /// 而**带 `.mixWithOthers` 的 app 当不了 Now Playing** —— 系统只把锁屏卡片和
    /// 耳机按键交给「主音频 app」，混音的 app 不算。
    ///
    /// 2026-09-24 Chris：「跟耳机按钮联动的功能还不好使」。`CCNowPlaying` 的处理器
    /// 注册得好好的，就是**永远收不到** —— 因为系统压根没把我们当成可以控制的那个。
    /// 那份代码里我写了「三个前提缺一个，这就是补的那一个」，**其实缺的是两个**：
    /// 我把「会话是媒体类的」当成了已满足，只看了 category，没看 options。
    ///
    /// ⇒ 一般化：**「类别对了」不等于「配置对了」** —— 同一个 category，
    /// 一个 option 就能把资格整个取消，而且不报任何错。
    ///
    /// ## 代价（这是个产品取舍，写清楚）
    ///
    /// 去掉混音之后，**bot 开口时别的 app 的声音会被打断**（音乐、播客暂停），
    /// 不再是叠在一起放。bot 说完、会话释放时带着 `.notifyOthersOnDeactivation`，
    /// 被打断的那个会自己恢复。
    ///
    /// 对这个 app 来说这反而更合理：bot 在跟你说话时，音乐在底下同时响本来就听不清。
    /// 但它**是**一个行为变化，不是纯修 bug。
    ///
    /// `mode` 照抄 SDK 那份的 `.spokenAudio` —— 只改我们要改的那一个选项。
    ///
    /// ⚠️ **`nonisolated` 不能省。** 这个类是 `@MainActor`，而读它的地方是
    /// `Observer.apply` —— 跑在音频引擎的线程上。不标的话 Swift 6 会报跨 actor 访问。
    /// `AudioSessionConfiguration` 本身是 `Sendable`（SDK 里声明的），所以可以这么标。
    nonisolated static let nowPlayable = AudioSessionConfiguration(category: .playback,
                                                       categoryOptions: [],
                                                       mode: .spokenAudio)

    /// 现在是不是「已经把麦克风让出去了」。
    ///
    /// ## 这个标记是 2026-09-21 补的，补的是一个**机制互相抵消**的 bug
    ///
    /// Chris：「不说话时让出麦克风为啥不生效，麦克风的灯还是亮着。」
    /// 诊断页显示「录音中 → PlayAndRecord」＋「回前台自检 → 已重新激活」，
    /// 而他确认**麦克风是关着的**。
    ///
    /// 源码对上了：`recover()` 每次回前台都跑，做的事是
    /// **把类别设回 `lastConfig` 然后无条件 `setActive(true)`**。
    /// 而 `lastConfig` 在释放时不更新 —— 它存的还是录音那套。
    ///
    ///     闭麦 → 释放（麦让出去了）→ 切后台 → 切回前台
    ///          → 自愈把「录音那套」原样装回来 → **麦克风被抢回来**
    ///          → 引擎状态没变，`apply()` 的去重挡住，**再也不会让出去**
    ///
    /// ⚠️ 两边单独看都完全正常：自愈成功了、让出也成功过。
    /// **是顺序一叠才互相抵消** —— 这类 bug 在任何一侧的日志里都看不出问题。
    ///
    /// ⇒ 一般化：**加一个「无条件恢复」之前，先列出它会覆盖掉哪些正常状态。**
    /// 「无条件」是为了不依赖猜出来的判据（那个理由现在依然成立），
    /// 但它的代价是**它也不区分「坏了」和「本来就该是这样」**。
    /// 外设输入日志（`CCInputProbe.sessionSummary`）只读它，所以是 `private(set)`。
    var isReleased = false

    /// 当前三档语音模式：默认模式 / 语音常开 / 头部控制（`CCStore.voiceMode` 的运行时镜像）。
    var voiceMode: CCVoiceMode = CCStore.voiceMode
    /// 「头部控制」档下的四个独立手势勾选（全部默认开，各自独立持久化）。
    var headGestureNod: Bool = CCStore.headGestureNod
    var headGestureShake: Bool = CCStore.headGestureShake
    var headGestureWobble: Bool = CCStore.headGestureWobble
    var headGestureCircle: Bool = CCStore.headGestureCircle
    /// 兼容访问：当前档位是否处于语音常开（「语音常开」或「头部控制」）。
    var headsetControl: Bool { voiceMode.keepsVoiceAlwaysOn }
    /// 用户主动「挂断全部」期间的会话挂起态（保留模式与勾选配置，重连时按原配置自动恢复）。
    var disconnected = false
    /// 音频会话是否处于主动释放态（后台闲置休眠 或 用户点「挂断全部」）。
    var isSessionSuspended: Bool {
        sessionGate.isSessionSuspended
    }
    /// 音频会话实际是否处于语音常开（独占持麦）态：「语音常开」或「头部控制」且未处于挂断/休眠释放态。
    var isExclusiveActive: Bool {
        sessionGate.effectiveExclusive
    }
    /// 头部控制实际是否生效：仅「头部控制」档 且 未处于挂断/休眠释放态。
    var isHeadControlActive: Bool {
        sessionGate.effectiveHeadControl
    }
    /// 四个独立手势勾选快照。
    var headGestureToggles: HeadGestureToggles {
        HeadGestureToggles(
            nod: headGestureNod,
            shake: headGestureShake,
            wobble: headGestureWobble,
            circle: headGestureCircle
        )
    }
    /// 四个独立手势勾选的紧凑日志/诊断串。
    var gestureTogglesSummary: String {
        headGestureToggles.logSummary
    }
    var sessionGate: CCAudioRecoveryRules.SessionGate {
        CCAudioRecoveryRules.SessionGate(
            voiceMode: voiceMode,
            idleSuspended: idleSuspended,
            disconnected: disconnected,
            yielded: isYielded
        )
    }

    /// 切档过程实时状态（默认 / 语音常开 / 头部控制；以真实路由、CCHeadset 与常开引擎状态驱动，不用假定时器）。
    var transitionPhase: CCAudioRecoveryRules.VoiceModeTransition.Phase = .idle
    @ObservationIgnored var transitionState = CCAudioRecoveryRules.VoiceModeTransition.State()
    @ObservationIgnored var transitionAppliedToken: UInt64 = 0
    @ObservationIgnored var transitionTimeoutTask: Task<Void, Never>?
    @ObservationIgnored var transitionPollTask: Task<Void, Never>?
    @ObservationIgnored var transitionBannerTask: Task<Void, Never>?
    @ObservationIgnored var transitionDispatchTask: Task<Void, Never>?
    @ObservationIgnored var transitionRetryTask: Task<Void, Never>?
    /// 最近一次 `AVAudioSession.routeChangeNotification` 的时间，用于切档前等待抖动路由（如 reason=8/3）稳定。
    @ObservationIgnored var lastRouteChangeAt: Date? = nil
    /// 最近一次路由变化的单调时钟（秒），供 `CCNowPlaying` 过滤入耳检测自动 play/pause。
    @ObservationIgnored var lastRouteChangeUptime: TimeInterval? = nil
    /// 最近一次蓝牙耳机 `newDeviceAvailable` 的单调时钟（秒）。
    @ObservationIgnored var lastBTNewDeviceUptime: TimeInterval? = nil
    /// 最近一次 `oldDeviceUnavailable`（摘下/断开耳机）的单调时钟（秒）。
    @ObservationIgnored var lastBTOldDeviceUptime: TimeInterval? = nil

    /// 摘下耳机（`oldDeviceUnavailable`）后，新的蓝牙 `newDeviceAvailable` 还没到达前的重连空窗期。
    var awaitingBTReconnect: Bool {
        guard let oldAt = lastBTOldDeviceUptime else { return false }
        return oldAt > (lastBTNewDeviceUptime ?? -.infinity)
    }

    /// 专用串行切档队列：把耗时 2–4s 的 `AVAudioSession.setCategory` / `setActive` 移出主线程，
    /// 让界面立刻渲染转圈与状态文案；同一时刻只跑一次切档，过期的旧点击自动跳过。
    nonisolated static let switchQueue = DispatchQueue(label: "cc.audio.policy.switch", qos: .userInitiated)
    nonisolated static let switchTokenLock = NSLock()
    nonisolated(unsafe) private static var latestSwitchToken: UInt64 = 0

    nonisolated static func writeLatestSwitchToken(_ token: UInt64) {
        switchTokenLock.lock()
        latestSwitchToken = token
        switchTokenLock.unlock()
    }

    nonisolated static func readLatestSwitchToken() -> UInt64 {
        switchTokenLock.lock()
        let v = latestSwitchToken
        switchTokenLock.unlock()
        return v
    }

    /// ⚠️ 必须保持 `nonisolated`：Swift 6 (-default-isolation=MainActor) 下若在 `@MainActor` 方法里直接写
    /// `switchQueue.async { ... }`，闭包会被推断为 MainActor 隔离导致后台队列 SIGTRAP。
    nonisolated static func dispatchSwitch(observer: Observer, active: Bool, token: UInt64, invalidateFirst: Bool) {
        switchQueue.async {
            guard readLatestSwitchToken() == token else { return }
            if invalidateFirst {
                observer.invalidateActive()
            }
            let result = observer.setHeadsetControl(active)
            guard readLatestSwitchToken() == token else { return }
            Task { @MainActor in
                CCAudioSessionPolicy.shared.finishSwitchApply(
                    token: token,
                    succeeded: result.ok,
                    errorText: result.errorText
                )
            }
        }
    }

    /// 切三档语音模式（默认模式 / 语音常开 / 头部控制）。
    /// - 同一档且已就绪时不重复切换；若该档上次切换失败，再次点击会立刻重试。
    /// - 切换中途又点了别的档会自动递增 token 打断旧任务，以最后一次点击为准。
    /// - Parameter auto: 是外接麦模式替用户切的（`CCExternalMic`），不是用户自己点的。
    func setVoiceMode(_ mode: CCVoiceMode, auto: Bool = false) {
        let isRetry = transitionPhase.isFailed(for: mode)
        let reclaimingFromYield = !auto && isYielded
        if mode == voiceMode, !auto, !isRetry, !reclaimingFromYield, !transitionPhase.isSwitching {
            return
        }
        if reclaimingFromYield {
            clearYieldStateForUserAction(source: "点击模式选择器(\(mode.label))")
        }
        #if os(iOS)
            if !auto { CCExternalMic.shared.userSetExclusive() }
        #endif
        let from = voiceMode
        let now = Date()
        voiceMode = mode
        CCStore.voiceMode = mode

        let btPresent = currentBluetoothHeadsetPresent()
        let (token, label) = transitionState.begin(
            from: from,
            to: mode,
            externalMicPresent: externalMic,
            bluetoothHeadsetPresent: btPresent,
            now: now
        )
        Self.writeLatestSwitchToken(token)
        transitionPhase = transitionState.phase
        cancelTransitionTasks()

        log("切档开始 #\(token)：\(from.label) → \(mode.label)\(auto ? "（外接麦自动）" : "")\(isRetry ? "（重试）" : "") 提示=「\(label)」（\(currentRouteLogSummary()) 生效常开=\(isExclusiveActive ? "开" : "关") 生效头控=\(isHeadControlActive ? "开" : "关") 手势(\(gestureTogglesSummary))）")

        #if os(iOS)
            HeadGestureDetector.shared.setVoiceMode(HeadGestureMode(mode), toggles: headGestureToggles)
        #endif

        // 挂断 / 休眠中只保存目标档位，不强行唤醒音频会话。
        if isSessionSuspended {
            transitionAppliedToken = token
            evaluateTransitionReadiness()
            return
        }

        // 启动 8s 超时保护与 200ms 真实状态轮询（仅切换中运行，不假装完成）
        startTransitionMonitors(token: token)

        // 若路由刚抖完（如 reason=8/3 连续出现），先等 400ms 静默稳定再派发 setCategory/setActive，避免硬切撞 '!pri'。
        scheduleSwitchDispatch(token: token, active: isExclusiveActive, invalidateFirst: isRetry || reclaimingFromYield, waitStartedAt: now)
    }

    func scheduleSwitchDispatch(token: UInt64, active: Bool, invalidateFirst: Bool, waitStartedAt: Date) {
        transitionDispatchTask?.cancel()
        let initialDelay = CCAudioRecoveryRules.VoiceModeTransition.routeSettleDelay(
            now: Date(),
            lastRouteChangeAt: lastRouteChangeAt,
            waitStartedAt: waitStartedAt
        )
        guard initialDelay > 0 else {
            Self.dispatchSwitch(observer: observer, active: active, token: token, invalidateFirst: invalidateFirst)
            return
        }
        let sinceMs = lastRouteChangeAt.map { max(0, Int((Date().timeIntervalSince($0) * 1000).rounded())) } ?? 0
        log("切档等路由稳定 #\(token)：距上次路由变化 \(sinceMs)ms，延迟 \(Int((initialDelay * 1000).rounded()))ms 后再配置")
        transitionDispatchTask = Task { @MainActor [weak self] in
            var delay = initialDelay
            while delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, self.transitionState.token == token else { return }
                delay = CCAudioRecoveryRules.VoiceModeTransition.routeSettleDelay(
                    now: Date(),
                    lastRouteChangeAt: self.lastRouteChangeAt,
                    waitStartedAt: waitStartedAt
                )
            }
            guard let self, !Task.isCancelled, self.transitionState.token == token else { return }
            self.transitionDispatchTask = nil
            let waitedMs = max(0, Int((Date().timeIntervalSince(waitStartedAt) * 1000).rounded()))
            self.log("切档路由已稳定 #\(token)：共等待 \(waitedMs)ms，开始配置音频会话")
            Self.dispatchSwitch(observer: self.observer, active: active, token: token, invalidateFirst: invalidateFirst)
        }
    }

    func finishSwitchApply(token: UInt64, succeeded: Bool, errorText: String?) {
        guard token == transitionState.token else { return }
        if !succeeded {
            let err = errorText ?? "音频会话配置失败"
            let s = AVAudioSession.sharedInstance()
            // 若此时明确有其他 App 正在播放/占着音频，视为让出而非弹失败或硬抢。
            if s.isOtherAudioPlaying || s.secondaryAudioShouldBeSilencedHint {
                cancelTransitionTasks()
                transitionState.cancel()
                Self.writeLatestSwitchToken(transitionState.token)
                transitionPhase = .idle
                enterYielded(reason: "切档时其他 App 占音(\(CCAudioRecoveryRules.Backoff.shortError(err)))", startPassiveProbe: true)
                return
            }
            guard let retry = transitionState.recordAttemptFailure(token: token, error: err) else { return }
            // 保持界面在「正在断开… / 切换中…」不提前弹失败，按 1s/2s/4s 退避重试（仍在 8s 总超时窗内）。
            log("切档配置失败 #\(token)（第 \(retry.attempt) 次，\(Int(retry.retryDelay))s 后退避重试，界面保持切换中）：\(err)")
            scheduleTransitionRetry(token: token, attempt: retry.attempt, delay: retry.retryDelay)
            return
        }

        transitionRetryTask?.cancel()
        transitionRetryTask = nil
        transitionAppliedToken = token
        if transitionState.attemptErrors > 0 {
            log("切档重试成功 #\(token)：第 \(transitionState.attemptErrors) 次重试后音频会话配置成功")
            cancelRecoveryRetry(clearBanner: true)
        }
        let active = isExclusiveActive
        #if os(iOS)
            CCNowPlaying.shared.setSystemControls(active)
            CCBackgroundMic.shared.exclusiveChanged(active)
            CCHeadsetMute.shared.evaluate("语音模式→\(voiceMode.label)")
            HeadGestureDetector.shared.setVoiceMode(HeadGestureMode(voiceMode), toggles: headGestureToggles)
        #endif
        evaluateTransitionReadiness()
    }

    func scheduleTransitionRetry(token: UInt64, attempt: Int, delay: TimeInterval) {
        transitionRetryTask?.cancel()
        transitionRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            guard case let .switching(activeToken, _, target, _, _) = self.transitionState.phase,
                  activeToken == token else { return }
            self.transitionRetryTask = nil
            self.log("切档自动重试 #\(token)（第 \(attempt) 次，目标=\(target.label)）")
            self.scheduleSwitchDispatch(
                token: token,
                active: self.isExclusiveActive,
                invalidateFirst: true,
                waitStartedAt: Date()
            )
        }
    }

    /// 路由变化、`CCHeadsetMute` 进出模式、`CCBackgroundMic` 启停、`onApply` 或自愈成功后通知：立刻按真实状态核对切档是否就绪。
    func transitionSignalChanged() {
        if transitionState.phase.isSwitching {
            evaluateTransitionReadiness()
        } else if transitionState.phase.isFailed(for: voiceMode) {
            evaluateTransitionRecovery(reason: "路由/状态恢复")
        }
    }

    func evaluateTransitionReadiness() {
        guard case let .switching(token, _, _, _, _) = transitionState.phase else { return }
        let snap = currentReadinessSnapshot(forToken: token)
        guard let done = transitionState.evaluate(token: token, snapshot: snap, now: Date()) else { return }
        cancelTransitionTasks()
        transitionPhase = transitionState.phase
        let retryNote = done.retries > 0 ? "（经 \(done.retries) 次重试成功）" : ""
        log("切档就绪 #\(token)：\(done.from.label) → \(done.target.label) 总耗时=\(done.durationMs)ms\(retryNote)（\(done.label)，\(currentRouteLogSummary())）")
        scheduleTransitionSuccessBannerDismiss(token: token)
    }

    /// 自愈或路由恢复后，若当前档位此前因超时停在 `.failed`，核对硬件快照就绪后立刻清掉失败提示并转成「已接通 ✓ / 已断开 ✓」。
    func evaluateTransitionRecovery(reason: String) {
        guard transitionState.phase.isFailed(for: voiceMode) else { return }
        let token = transitionState.token
        let snap = currentReadinessSnapshot(forToken: token)
        guard let done = transitionState.recoverAfterFailure(target: voiceMode, snapshot: snap, now: Date()) else { return }
        cancelTransitionTasks()
        transitionPhase = transitionState.phase
        log("切档自愈恢复 #\(done.token)：\(done.target.label) 总耗时=\(done.durationMs)ms（来源=\(reason)，经 \(done.retries) 次失败后恢复，\(done.label)，\(currentRouteLogSummary())）")
        scheduleTransitionSuccessBannerDismiss(token: done.token)
    }

    func scheduleTransitionSuccessBannerDismiss(token: UInt64) {
        let settledDelay = CCAudioRecoveryRules.VoiceModeTransition.settledBannerSec
        transitionBannerTask?.cancel()
        transitionBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(settledDelay))
            guard let self, !Task.isCancelled else { return }
            if self.transitionState.finishSuccessBanner(token: token) {
                self.transitionPhase = self.transitionState.phase
            }
        }
    }

    func failTransition(token: UInt64, reason: String) {
        guard let info = transitionState.fail(token: token, reason: reason, now: Date()) else { return }
        cancelTransitionTasks()
        transitionPhase = transitionState.phase
        log("⚠️ 切档失败 #\(token)：\(info.from.label) → \(info.target.label) 总耗时=\(info.durationMs)ms 重试次数=\(info.retries) 原因=\(info.fullReason)（\(currentRouteLogSummary())）")
    }

    func startTransitionMonitors(token: UInt64) {
        let timeoutSec = CCAudioRecoveryRules.VoiceModeTransition.timeoutSec
        transitionTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSec))
            guard let self, !Task.isCancelled else { return }
            self.evaluateTransitionReadiness()
            guard case let .switching(activeToken, _, target, _, _) = self.transitionState.phase,
                  activeToken == token else { return }
            let snap = self.currentReadinessSnapshot(forToken: token)
            let detail = CCAudioRecoveryRules.VoiceModeTransition.pendingReason(target: target, snapshot: snap)
            self.failTransition(token: token, reason: "超时(\(Int(timeoutSec))s)：\(detail)")
        }

        // 仅在切换进行中按 200ms 轻扫真实系统路由/引擎态，防止偶发漏通知；就绪或被打断立刻取消。
        transitionPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                guard case let .switching(activeToken, _, _, _, _) = self.transitionState.phase,
                      activeToken == token else { return }
                #if os(iOS)
                    if self.transitionAppliedToken == token {
                        CCHeadsetMute.shared.evaluate("切档核对")
                    }
                #endif
                self.evaluateTransitionReadiness()
            }
        }
    }

    func cancelTransitionTasks() {
        transitionTimeoutTask?.cancel()
        transitionTimeoutTask = nil
        transitionPollTask?.cancel()
        transitionPollTask = nil
        transitionBannerTask?.cancel()
        transitionBannerTask = nil
        transitionDispatchTask?.cancel()
        transitionDispatchTask = nil
        transitionRetryTask?.cancel()
        transitionRetryTask = nil
    }

    func currentBluetoothHeadsetPresent() -> Bool {
        let s = AVAudioSession.sharedInstance()
        let btPorts: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE]
        let outHasBT = s.currentRoute.outputs.contains { btPorts.contains($0.portType) }
        let inHasBT = (s.availableInputs ?? []).contains { btPorts.contains($0.portType) }
        return outHasBT || inHasBT
    }

    func currentReadinessSnapshot(forToken token: UInt64) -> CCAudioRecoveryRules.VoiceModeTransition.ReadinessSnapshot {
        let s = AVAudioSession.sharedInstance()
        let mix = s.categoryOptions.contains(.mixWithOthers)
        let outHFP = s.currentRoute.outputs.contains { $0.portType == .bluetoothHFP }
        let inHFP = s.currentRoute.inputs.contains { $0.portType == .bluetoothHFP }
        let inExt = s.currentRoute.inputs.contains { Self.inputKind($0.portType) == .external }
        #if os(iOS)
            let extActive = CCExternalMic.shared.active
            let headsetActive = CCHeadsetMute.shared.active
            let bgRunning = CCBackgroundMic.shared.isRunning
        #else
            let extActive = false
            let headsetActive = false
            let bgRunning = false
        #endif
        return CCAudioRecoveryRules.VoiceModeTransition.ReadinessSnapshot(
            sessionApplied: transitionAppliedToken == token,
            mixWithOthers: mix,
            bluetoothHeadsetPresent: currentBluetoothHeadsetPresent(),
            outputIsHFP: outHFP,
            inputIsHFP: inHFP,
            externalMicActive: extActive,
            inputIsExternalMic: inExt,
            headsetMuteActive: headsetActive,
            backgroundMicRunning: bgRunning,
            sessionSuspended: isSessionSuspended
        )
    }

    func currentRouteLogSummary() -> String {
        let s = AVAudioSession.sharedInstance()
        let outs = s.currentRoute.outputs.map { $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "") }.joined(separator: ",")
        let ins = s.currentRoute.inputs.map { $0.portType.rawValue.replacingOccurrences(of: "AVAudioSessionPort", with: "") }.joined(separator: ",")
        let mix = s.categoryOptions.contains(.mixWithOthers) ? "是" : "否"
        #if os(iOS)
            let hm = CCHeadsetMute.shared.active ? "开" : "关"
            let bg = CCBackgroundMic.shared.isRunning ? "跑" : "停"
            let ext = CCExternalMic.shared.active ? "开" : "关"
            return "出=\(outs.isEmpty ? "无" : outs) 入=\(ins.isEmpty ? "无" : ins) 混音=\(mix) CCHeadset=\(hm) bgMic=\(bg) extMic=\(ext)"
        #else
            return "出=\(outs.isEmpty ? "无" : outs) 入=\(ins.isEmpty ? "无" : ins) 混音=\(mix)"
        #endif
    }

    /// 兼容外接麦模式自动切档入口：
    /// - `on == true`：若当前是「默认模式」则自动切到「语音常开」，已在「语音常开」或「头部控制」则保持不动；
    /// - `on == false`：恢复「默认模式」。
    func setHeadsetControl(_ on: Bool, auto: Bool = false) {
        let next = CCAudioRecoveryRules.VoiceModeMigration.applyExternalMicAuto(current: voiceMode, setExclusive: on)
        guard next != voiceMode else { return }
        setVoiceMode(next, auto: auto)
    }

    /// 单独切「头部控制」档下的某个手势勾选（每个勾选独立持久化，立即同步至识别器）。
    func setHeadGesture(nod: Bool? = nil, shake: Bool? = nil, wobble: Bool? = nil, circle: Bool? = nil) {
        if let v = nod {
            headGestureNod = v
            CCStore.headGestureNod = v
        }
        if let v = shake {
            headGestureShake = v
            CCStore.headGestureShake = v
        }
        if let v = wobble {
            headGestureWobble = v
            CCStore.headGestureWobble = v
        }
        if let v = circle {
            headGestureCircle = v
            CCStore.headGestureCircle = v
        }
        #if os(iOS)
            HeadGestureDetector.shared.setVoiceMode(HeadGestureMode(voiceMode), toggles: headGestureToggles)
        #endif
        log("头部手势勾选 → 模式=\(voiceMode.label) 生效头控=\(isHeadControlActive ? "开" : "关") 手势(\(gestureTogglesSummary))")
    }

    func syncExclusiveAudio(reason: String) {
        let active = isExclusiveActive
        observer.setHeadsetControl(active)   // 主线程同步：真变了要重设就等它设好
        #if os(iOS)
            // 关：撤卡片 ＋ 禁掉远程命令（只清信息的话系统会留一张空白卡，见 setSystemControls）。
            // 开：重新启用，在播时的进度轮询会把卡片画回来。
            CCNowPlaying.shared.setSystemControls(active)
            // 关了：后台挂麦（场景那份）也不该再挂着 —— 外接麦拔掉、回到默认模式时走到这里。
            CCBackgroundMic.shared.exclusiveChanged(active)
            CCHeadsetMute.shared.evaluate(reason)
            HeadGestureDetector.shared.setVoiceMode(HeadGestureMode(voiceMode), toggles: headGestureToggles)
        #endif
    }

    /// 插着外接麦没有（`CCExternalMic` 插 / 拔时调）。独占开着时常驻会话换成 `voiceNoteExternalMic`
    /// （不带 HFP，耳机只出声、输入走外接麦），拔掉换回 `voiceNoteResident`。立刻生效。
    func setExternalMic(_ on: Bool) {
        guard on != externalMic else { return }
        externalMic = on
        observer.setExternalMic(on)
        log("外接麦 → \(on ? "插着：独占会话不带 HFP，耳机只出声" : "拔了：独占会话恢复 HFP（从耳机麦录）")")
    }
    /// 界面 / 诊断读。
    var externalMic = false

    /// 常驻会话三选一（规则在 `CCInputPickRules.session`，有测试）。
    nonisolated static func residentConfig(exclusive: Bool, externalMic: Bool) -> AudioSessionConfiguration {
        switch CCInputPickRules.session(exclusive: exclusive, externalMic: externalMic) {
        case .resident: voiceNoteResident
        case .residentExternalMic: voiceNoteExternalMic
        case .transient: voiceNoteTransient
        }
    }


    /// 闲置休眠中（`CCIdleSleep`）。为真时引擎闲着就**交还会话**（`setActive(false)`），不再常驻 ——
    /// 没有活跃的音频会话，iOS 才会按常规把 App 挂起。自愈（打断结束 / 回前台自检）在这期间也不抢回来。
    var idleSuspended = false

    private init() {}
}
#endif
