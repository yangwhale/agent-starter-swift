#if os(iOS) || os(visionOS)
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
    private(set) var isCapturing = false

    /// 真机上用来确认它到底有没有生效 —— 诊断页读这个。
    /// 没有这行的话，「改了没效果」和「改了但没跑到」长得一模一样。
    private(set) var lastApplied: String = "（还没配置过）"

    /// 最近一次自愈：什么时候、为什么。诊断页看这个。
    private(set) var lastRecovery = "（还没发生过）"

    /// 激活失败退避重试进行中且仍未恢复时，顶部显示的可见提示条文案（`CCRootView` 读这个）。
    private(set) var recoveryBannerTitle: String?
    private(set) var recoveryBannerDetail: String?
    private(set) var recoveryFailures: Int = 0
    @ObservationIgnored private var recoveryState = CCAudioRecoveryRules.Backoff.State()
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var disconnectReleaseTask: Task<Void, Never>?

    /// 「已让出」状态（被其他 App / 输入法打断，或遇 !pri / cannotInterruptOthers / isOtherAudioPlaying）：
    /// 停录音与放音、不重试、回前台不自检激活，只等 shouldResume / 被动静默≥2s / 用户主动操作恢复。
    private(set) var isYielded = false
    private(set) var yieldReason: String?
    @ObservationIgnored private var yieldState = CCAudioRecoveryRules.AudioYield.State()
    @ObservationIgnored private var passiveProbeTask: Task<Void, Never>?
    @ObservationIgnored private var callEndRestoreTask: Task<Void, Never>?
    #if os(iOS)
        @ObservationIgnored private var callObserver: CXCallObserver?
        @ObservationIgnored private var callObserverRelay: CallObserverRelay?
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
    private(set) var micOnlyNotice: String?
    @ObservationIgnored private var micOnlyNoticeTask: Task<Void, Never>?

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
    private(set) var muteMode = "（还没设过）"

    /// 最近十几条音频事件，带毫秒时间戳。诊断页看这个。
    ///
    /// Chris 2026-10-05：「bot 在放的时候按语音输入法，要等好几秒才切过来。」
    /// 那几秒落在哪一步 —— 系统打断我们、我们的引擎停下、别人拿到设备、
    /// 还是我们又把会话抢了回来 —— **没有时间戳就只能猜**。
    /// 这里把打断开始/结束、路由变化、每次 setCategory/setActive 的结果按时间排好，
    /// 一次测试就能看出时间花在谁身上。
    private(set) var timeline: [String] = []

    private static let stamp: DateFormatter = {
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

    private let observer = Observer()
    private var installed = false
    private var recoveryInstalled = false
    /// 我们自己管类别时，最后一次算出来的那套。自愈要原样再设一遍。
    ///
    /// ⚠️ **释放那条路不写它**（`report` 传的 `config` 是 nil）。
    /// 所以让出麦克风之后，这里存的仍然是「上一次录音用的那套」——
    /// 见 `isReleased`，自愈必须先看那个再决定要不要用这份配置。
    private var lastConfig: AudioSessionConfiguration?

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
    private(set) var isReleased = false

    /// 当前三档语音模式：默认模式 / 语音常开 / 头部控制（`CCStore.voiceMode` 的运行时镜像）。
    private(set) var voiceMode: CCVoiceMode = CCStore.voiceMode
    /// 「头部控制」档下的四个独立手势勾选（全部默认开，各自独立持久化）。
    private(set) var headGestureNod: Bool = CCStore.headGestureNod
    private(set) var headGestureShake: Bool = CCStore.headGestureShake
    private(set) var headGestureWobble: Bool = CCStore.headGestureWobble
    private(set) var headGestureCircle: Bool = CCStore.headGestureCircle
    /// 兼容访问：当前档位是否处于语音常开（「语音常开」或「头部控制」）。
    var headsetControl: Bool { voiceMode.keepsVoiceAlwaysOn }
    /// 用户主动「挂断全部」期间的会话挂起态（保留模式与勾选配置，重连时按原配置自动恢复）。
    private(set) var disconnected = false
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
    private var sessionGate: CCAudioRecoveryRules.SessionGate {
        CCAudioRecoveryRules.SessionGate(
            voiceMode: voiceMode,
            idleSuspended: idleSuspended,
            disconnected: disconnected,
            yielded: isYielded
        )
    }

    /// 切档过程实时状态（默认 / 语音常开 / 头部控制；以真实路由、CCHeadset 与常开引擎状态驱动，不用假定时器）。
    private(set) var transitionPhase: CCAudioRecoveryRules.VoiceModeTransition.Phase = .idle
    @ObservationIgnored private var transitionState = CCAudioRecoveryRules.VoiceModeTransition.State()
    @ObservationIgnored private var transitionAppliedToken: UInt64 = 0
    @ObservationIgnored private var transitionTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var transitionPollTask: Task<Void, Never>?
    @ObservationIgnored private var transitionBannerTask: Task<Void, Never>?
    @ObservationIgnored private var transitionDispatchTask: Task<Void, Never>?
    @ObservationIgnored private var transitionRetryTask: Task<Void, Never>?
    /// 最近一次 `AVAudioSession.routeChangeNotification` 的时间，用于切档前等待抖动路由（如 reason=8/3）稳定。
    @ObservationIgnored private var lastRouteChangeAt: Date? = nil
    /// 最近一次路由变化的单调时钟（秒），供 `CCNowPlaying` 过滤入耳检测自动 play/pause。
    @ObservationIgnored private(set) var lastRouteChangeUptime: TimeInterval? = nil
    /// 最近一次蓝牙耳机 `newDeviceAvailable` 的单调时钟（秒）。
    @ObservationIgnored private(set) var lastBTNewDeviceUptime: TimeInterval? = nil
    /// 最近一次 `oldDeviceUnavailable`（摘下/断开耳机）的单调时钟（秒）。
    @ObservationIgnored private(set) var lastBTOldDeviceUptime: TimeInterval? = nil

    /// 摘下耳机（`oldDeviceUnavailable`）后，新的蓝牙 `newDeviceAvailable` 还没到达前的重连空窗期。
    var awaitingBTReconnect: Bool {
        guard let oldAt = lastBTOldDeviceUptime else { return false }
        return oldAt > (lastBTNewDeviceUptime ?? -.infinity)
    }

    /// 专用串行切档队列：把耗时 2–4s 的 `AVAudioSession.setCategory` / `setActive` 移出主线程，
    /// 让界面立刻渲染转圈与状态文案；同一时刻只跑一次切档，过期的旧点击自动跳过。
    nonisolated private static let switchQueue = DispatchQueue(label: "cc.audio.policy.switch", qos: .userInitiated)
    nonisolated private static let switchTokenLock = NSLock()
    nonisolated(unsafe) private static var latestSwitchToken: UInt64 = 0

    nonisolated private static func writeLatestSwitchToken(_ token: UInt64) {
        switchTokenLock.lock()
        latestSwitchToken = token
        switchTokenLock.unlock()
    }

    nonisolated private static func readLatestSwitchToken() -> UInt64 {
        switchTokenLock.lock()
        let v = latestSwitchToken
        switchTokenLock.unlock()
        return v
    }

    /// ⚠️ 必须保持 `nonisolated`：Swift 6 (-default-isolation=MainActor) 下若在 `@MainActor` 方法里直接写
    /// `switchQueue.async { ... }`，闭包会被推断为 MainActor 隔离导致后台队列 SIGTRAP。
    nonisolated private static func dispatchSwitch(observer: Observer, active: Bool, token: UInt64, invalidateFirst: Bool) {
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

    private func scheduleSwitchDispatch(token: UInt64, active: Bool, invalidateFirst: Bool, waitStartedAt: Date) {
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

    private func finishSwitchApply(token: UInt64, succeeded: Bool, errorText: String?) {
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

    private func scheduleTransitionRetry(token: UInt64, attempt: Int, delay: TimeInterval) {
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

    private func evaluateTransitionReadiness() {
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
    private func evaluateTransitionRecovery(reason: String) {
        guard transitionState.phase.isFailed(for: voiceMode) else { return }
        let token = transitionState.token
        let snap = currentReadinessSnapshot(forToken: token)
        guard let done = transitionState.recoverAfterFailure(target: voiceMode, snapshot: snap, now: Date()) else { return }
        cancelTransitionTasks()
        transitionPhase = transitionState.phase
        log("切档自愈恢复 #\(done.token)：\(done.target.label) 总耗时=\(done.durationMs)ms（来源=\(reason)，经 \(done.retries) 次失败后恢复，\(done.label)，\(currentRouteLogSummary())）")
        scheduleTransitionSuccessBannerDismiss(token: done.token)
    }

    private func scheduleTransitionSuccessBannerDismiss(token: UInt64) {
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

    private func failTransition(token: UInt64, reason: String) {
        guard let info = transitionState.fail(token: token, reason: reason, now: Date()) else { return }
        cancelTransitionTasks()
        transitionPhase = transitionState.phase
        log("⚠️ 切档失败 #\(token)：\(info.from.label) → \(info.target.label) 总耗时=\(info.durationMs)ms 重试次数=\(info.retries) 原因=\(info.fullReason)（\(currentRouteLogSummary())）")
    }

    private func startTransitionMonitors(token: UInt64) {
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

    private func cancelTransitionTasks() {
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

    private func currentBluetoothHeadsetPresent() -> Bool {
        let s = AVAudioSession.sharedInstance()
        let btPorts: Set<AVAudioSession.Port> = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE]
        let outHasBT = s.currentRoute.outputs.contains { btPorts.contains($0.portType) }
        let inHasBT = (s.availableInputs ?? []).contains { btPorts.contains($0.portType) }
        return outHasBT || inHasBT
    }

    private func currentReadinessSnapshot(forToken token: UInt64) -> CCAudioRecoveryRules.VoiceModeTransition.ReadinessSnapshot {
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

    private func currentRouteLogSummary() -> String {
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

    private func syncExclusiveAudio(reason: String) {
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
    private(set) var externalMic = false

    /// 常驻会话三选一（规则在 `CCInputPickRules.session`，有测试）。
    nonisolated static func residentConfig(exclusive: Bool, externalMic: Bool) -> AudioSessionConfiguration {
        switch CCInputPickRules.session(exclusive: exclusive, externalMic: externalMic) {
        case .resident: voiceNoteResident
        case .residentExternalMic: voiceNoteExternalMic
        case .transient: voiceNoteTransient
        }
    }

    // MARK: - 按住说话：录一段（`CCVoiceNote`）

    /// 按住说话能录的会话配置，两份只差一个 `.mixWithOthers`：
    ///
    /// - `.playAndRecord`：不然 `AVAudioRecorder` 录不到东西（只放音时会话是 `.playback`）。
    /// - **从「正在听的那个设备」的麦克风录**（Chris 12-07 16:36 / 16:41）：戴 AirPods 就用
    ///   AirPods 的麦，外放就用手机的麦。所以带 `.allowBluetoothHFP`（蓝牙耳机的麦才进得来），
    ///   iOS 26 起再带 `.bluetoothHighQualityRecording`（支持的 AirPods 走高质量双向链路，
    ///   不支持的设备退回 HFP）。代价：退回 HFP 时耳机输出降成通话窄带 —— Chris 16:39 认了
    ///   （App 播的主要是 TTS 语音）。
    /// - 输入跟着输出走：`followOutputForInput`（只在不一致时设一次 preferredInput）。
    ///   插着外接麦时独占改用 `voiceNoteExternalMic`（不带 HFP，耳机只出声），见下面那份的注释。
    /// - `.allowBluetoothA2DP`：不支持 HFP 的纯输出设备照样能放。
    /// - `.defaultToSpeaker`：没戴耳机时 bot 的声音别跑到听筒去。
    /// - `mode: .default`：保留系统自动增益（Chris 16:28：不要 measurement）。客户端不判静音，
    ///   静音交给服务端 chirp_3。
    ///
    /// **常驻**那份（耳机控制开着）不混音 —— 要当 Now Playing、收耳机按键；因为常驻，
    /// 蓝牙链路一直待在可录的模式上，按下不用再从 A2DP 切 HFP（那一切要好几百毫秒到秒级）。
    /// **临时**那份（耳机控制关着，按下才切）带混音 —— 不打断别的 App（比如语音输入法）。
    nonisolated static let recordOptions: AVAudioSession.CategoryOptions = {
        var o: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP, .allowBluetoothHFP, .allowAirPlay]
        #if os(iOS)
            o.insert(.bluetoothHighQualityRecording)
        #endif
        return o
    }()
    nonisolated static let voiceNoteResident = AudioSessionConfiguration(
        category: .playAndRecord, categoryOptions: recordOptions, mode: .default)
    /// **外接麦模式**（独占开着、插着外接麦）用的常驻会话：同 `voiceNoteResident`，
    /// 只是**不带 `.allowBluetoothHFP` / `.bluetoothHighQualityRecording`**（Chris 12-21 17:35：
    /// 「麦克风只走外接麦这一路，出声还是走耳机」）。
    ///
    /// 文档：两个蓝牙选项都带时同一设备 HFP 优先成对接入（入＝出＝耳机）；只带 A2DP 时
    /// A2DP 设备是「输出，录音走类别该用的输入」。所以去掉 HFP 以后耳机只出声，
    /// 输入落到外接麦，`setPreferredInput(USB)` 不再拆耳机链路。`.defaultToSpeaker` 只在没别的
    /// 输出时把声音放到扬声器（没戴耳机照旧外放）。为什么改：见 `CCInputPickRules` 开头 12-21 17:32 那节。
    nonisolated static let voiceNoteExternalMic = AudioSessionConfiguration(
        category: .playAndRecord,
        categoryOptions: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay],
        mode: .default)
    /// **共享模式（独占音频关）只用手机自己的麦，耳机照常放**（Chris 2026-12-08 16:06）：
    /// 「按一下就走手机麦克风采集，不打断耳机上的播放，飞书语音输入法的问题是它会把播放也抢走」。
    ///
    /// 做法是**不带 `.allowBluetoothHFP` / `.bluetoothHighQualityRecording`**：只允许 A2DP 的话，
    /// 蓝牙耳机只能当输出（A2DP 是单向的），输入自然落到机身麦；耳机一直待在 A2DP 高音质上，
    /// 不会为了录音切到通话模式（那一切就是「播放被抢走 / 变窄带」）。再加 `.mixWithOthers`：
    /// 别的 App 的声音照放。独占模式（`voiceNoteResident`）不变，仍从正在听的设备（AirPods）录。
    nonisolated static let voiceNoteTransient = AudioSessionConfiguration(
        category: .playAndRecord,
        categoryOptions: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay, .mixWithOthers],
        mode: .default)

    /// 让输入跟着输出走：插着外接麦（USB / Lightning / 线路输入）一律用它（Chris 12-21）；
    /// 否则输出在蓝牙耳机上就用那个耳机的麦，输出在机身（外放 / 听筒）就用机身麦。
    /// 已经一致就什么都不做 —— 设一次 preferredInput 就是一次路由变化。线程安全（只碰会话单例）。
    /// 输入端口 → `CCInputPickRules.Kind`。外接麦开关（`CCExternalMic`）判「插着没有」也用这一份。
    nonisolated static func inputKind(_ p: AVAudioSession.Port) -> CCInputPickRules.Kind {
        switch p {
        case .builtInMic: .builtIn
        case .headsetMic: .wiredHeadset
        case .usbAudio, .lineIn: .external
        case .bluetoothHFP: .bluetooth
        default: .other
        }
    }

    /// 输入选择的状态机（`CCInputPickRules.Guard`）：推外接麦把耳机拽走过就撤回、记住、不再推。
    /// 主线程（路由变化）和音频线程（`Observer.apply`）都会调，用锁隔开。
    nonisolated(unsafe) private static let inputLock = NSLock()
    nonisolated(unsafe) private static var inputGuard = CCInputPickRules.Guard()
    /// 蓝牙 HFP 多设备优先选有喇叭耳机（AirPods 优先于大疆蓝牙麦）状态机，共用 `inputLock`。
    nonisolated(unsafe) private static var bluetoothGuard = CCInputPickRules.BluetoothHFP.Guard()
    /// 上一条「本来想推外接麦但没推」的原因：变了才记，路由变化一多不刷屏。
    nonisolated(unsafe) private static var lastKeepReason: String?
    /// 上一条蓝牙 HFP 选择日志摘要：避免同一路由连续多次回调刷屏，但候选/选法/原因一变立刻记。
    nonisolated(unsafe) private static var lastBluetoothSummary: String?

    /// - Parameter why: 谁叫的（「路由变化 reason=1」「会话配好」），写进日志好还原现场。
    nonisolated static func followOutputForInput(_ session: AVAudioSession = .sharedInstance(), why: String) {
        guard session.category == .playAndRecord else { return }
        // 选哪类输入交给纯规则（有测试）：`CCInputPickRules.Guard` 包着 `want` ——
        // 插着外接麦就推它，但不在 HFP 输出上推、推完把耳机拽走了就撤回（Chris 12-21 17:32）。
        let kind = inputKind
        func output(_ p: AVAudioSession.Port) -> CCInputPickRules.Output {
            switch p {
            case .bluetoothHFP: .bluetoothHFP
            case .bluetoothA2DP, .bluetoothLE: .bluetooth
            case .builtInSpeaker: .speaker
            case .builtInReceiver: .receiver
            case .headphones: .headphones
            default: .other
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let route = session.currentRoute
        let inputs = session.availableInputs ?? []
        let availableKinds = inputs.map { kind($0.portType) }
        let shared = session.categoryOptions.contains(.mixWithOthers)
        let allowsHFP = session.categoryOptions.contains(.allowBluetoothHFP)
        let hasExternal = availableKinds.contains(.external)
        let outPort = route.outputs.first.map { CCInputPickRules.Port(output($0.portType), $0.uid) }
        let outName = route.outputs.first.map { "\($0.portType.rawValue)「\($0.portName)」" } ?? "?"
        let (decision, keepChanged): (CCInputPickRules.Decision, Bool) = inputLock.withLock {
            let d = inputGuard.decide(now: now,
                                      output: outPort,
                                      current: route.inputs.first.map { kind($0.portType) },
                                      available: availableKinds,
                                      shared: shared)
            var changed = false
            if case let .keep(r) = d {
                changed = r != nil && r != lastKeepReason
                lastKeepReason = r
            } else {
                lastKeepReason = nil
            }
            return (d, changed)
        }
        let mode = shared ? "共享" : "独占"

        // ⭐ 蓝牙 HFP 多设备优先选有喇叭耳机（AirPods 优先于无喇叭蓝牙麦如 DJI Mic Mini 2，Chris 12-28 13:45）。
        // 只在「非共享 + 未插 USB 外接麦 + 会话允许 HFP」下接管蓝牙 HFP 选择，USB-C 外接麦逻辑保持不变。
        if !shared && !hasExternal && allowsHFP {
            let hfpPorts = inputs.filter { $0.portType == .bluetoothHFP }
            let hfpCandidates = hfpPorts.map { CCInputPickRules.BluetoothHFP.Candidate(uid: $0.uid, name: $0.portName) }
            let curHFP = route.inputs.first(where: { $0.portType == .bluetoothHFP }).map {
                CCInputPickRules.BluetoothHFP.Candidate(uid: $0.uid, name: $0.portName)
            }
            let curOutBTUID = route.outputs.first(where: {
                $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
            })?.uid
            let wantBT: Bool = {
                if case .set(.bluetooth) = decision { return true }
                return false
            }()
            if !hfpCandidates.isEmpty || curHFP != nil {
                let (btOutcome, summaryChanged): (CCInputPickRules.BluetoothHFP.Outcome, Bool) = inputLock.withLock {
                    let o = bluetoothGuard.evaluate(
                        now: now,
                        candidates: hfpCandidates,
                        currentInput: curHFP,
                        preferredInputUID: session.preferredInput?.uid,
                        currentOutputUID: curOutBTUID,
                        wantBluetoothInput: wantBT
                    )
                    let changed = o.summary != lastBluetoothSummary
                    lastBluetoothSummary = o.summary
                    return (o, changed)
                }
                if btOutcome.notice != .none {
                    let noticeAction = btOutcome.notice
                    Task { @MainActor in CCAudioSessionPolicy.shared.handleMicOnlyNotice(noticeAction) }
                }
                switch btOutcome.action {
                case let .setPreferred(target, _):
                    if let wantPort = hfpPorts.first(where: { $0.uid == target.uid }) {
                        do {
                            try session.setPreferredInput(wantPort)
                            CCPTTTrace.mark("输入选择（\(mode)，\(why)）：出=\(outName) \(btOutcome.summary) → 已设首选入「\(wantPort.portName)」")
                        } catch {
                            inputLock.withLock {
                                let curMicOnly = curHFP.flatMap {
                                    CCInputPickRules.BluetoothHFP.isMicOnlyName($0.name) ? $0.uid : nil
                                }
                                bluetoothGuard.recordFailure(now: now, currentMicOnlyUID: curMicOnly)
                            }
                            CCPTTTrace.mark("⚠️ 输入选择设不上（\(why)）：\(btOutcome.summary) 错误=\(error.localizedDescription)")
                        }
                    }
                    return
                case .keep:
                    if summaryChanged {
                        CCPTTTrace.mark("输入选择（\(mode)，\(why)）：出=\(outName) \(btOutcome.summary)")
                    }
                    // 若外层本来想切 `.bluetooth`（例如刚进独占），此处由蓝牙规则决定不动（去抖/达上限/已有结论），
                    // 不再落下去盲选 `inputs.first`（避免盲选到大疆无喇叭麦）。
                    if wantBT { return }
                }
            }
        } else {
            let noticeAction: CCInputPickRules.BluetoothHFP.NoticeAction = inputLock.withLock {
                lastBluetoothSummary = nil
                return bluetoothGuard.resetForNonHFP()
            }
            if noticeAction != .none {
                Task { @MainActor in CCAudioSessionPolicy.shared.handleMicOnlyNotice(noticeAction) }
            }
        }

        switch decision {
        case let .keep(reason):
            if keepChanged, let reason { CCPTTTrace.mark("输入选择（\(mode)，\(why)）：不动 —— \(reason)") }
        case let .set(k):
            guard let want = inputs.first(where: { kind($0.portType) == k }) else { return }
            do {
                try session.setPreferredInput(want)
                CCPTTTrace.mark("输入选择（\(mode)，\(why)）：出=\(outName) → 首选入设为 \(want.portType.rawValue)「\(want.portName)」")
            } catch {
                CCPTTTrace.mark("⚠️ 输入选择设不上（\(why)）：\(error.localizedDescription)")
            }
        case let .retract(reason):
            do {
                try session.setPreferredInput(nil)
                CCPTTTrace.mark("⚠️ 输入选择（\(mode)，\(why)）：撤回首选入（\(reason)）。插着外接麦期间这副耳机上不再推外接麦，以用户选的输出为准")
            } catch {
                CCPTTTrace.mark("⚠️ 输入选择撤回失败（\(why)）：\(error.localizedDescription)")
            }
        }
    }


    /// 开始录一段之前调：把会话切到能录的配置。返回会话此刻是不是 `.playAndRecord`。
    ///
    /// **接管了会话时不自己 setCategory**，而是告诉观察者「现在要录」—— 否则引擎下一次
    /// 报状态（比如 bot 开始说话）时观察者会按「只放音」把类别切回 `.playback`，
    /// 录音当场哑掉。让唯一管类别的那个人知道这件事，比两个人抢着设可靠。
    /// **主线程同步做**（Chris 12-07 20:11：真变了需要重设时，没设好就该等；挪到后台反而状态不确定）。
    /// fbd043d 曾把这些挪到后台串行队列，那是为了绕开「独占音频」关时按下要 setCategory 4 秒；
    /// 现在两种模式都常驻，按下本来就不切会话（观察者判断「已按这套激活着」直接返回），
    /// 只有切开关那一下会重设。
    ///
    /// 开始录一段之前调。返回会话此刻是不是 `.playAndRecord`。（签名还是 async，调用方不用改。）
    ///
    /// **接管了会话时不自己 setCategory**，而是告诉观察者「现在要录」—— 让唯一管类别的那个人
    /// 知道这件事，比两个人抢着设可靠。
    func beginVoiceNote() async -> Bool {
        if isYielded {
            reclaimIfYielded(source: "按住说话")
        }
        let session = AVAudioSession.sharedInstance()
        CCPTTTrace.mark("会话：开始确认可录（当前 \(session.category.rawValue)/\(session.mode.rawValue)）")
        if installed {
            observer.setVoiceNote(true)
        } else {
            let c = CCAudioSessionPolicy.voiceNoteTransient
            do {
                try session.setCategory(c.category, mode: c.mode, options: c.categoryOptions)
                try session.setActive(true)
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            } catch {
                CCPTTTrace.mark("⚠️ 按住说话：配会话失败 \(error.localizedDescription)")
            }
        }
        let ok = session.category == .playAndRecord
        CCPTTTrace.mark("会话：确认完（\(ok ? "可录" : "⚠️ 不可录 \(session.category.rawValue)")）")
        return ok
    }

    /// 录完（或放弃）之后调。接管时由观察者按引擎当下的状态重算一遍（两种模式都常驻，
    /// 一般什么都不用做）；没接管时退回 SDK 那份只放音配置。
    func endVoiceNote() {
        if installed {
            observer.setVoiceNote(false)
        } else {
            let c = AudioSessionConfiguration.playback
            try? AVAudioSession.sharedInstance().setCategory(c.category, mode: c.mode, options: c.categoryOptions)
        }
        CCPTTTrace.mark("会话：交还")
    }

    /// 闲置休眠中（`CCIdleSleep`）。为真时引擎闲着就**交还会话**（`setActive(false)`），不再常驻 ——
    /// 没有活跃的音频会话，iOS 才会按常规把 App 挂起。自愈（打断结束 / 回前台自检）在这期间也不抢回来。
    private(set) var idleSuspended = false

    /// 进 / 出闲置休眠。进：引擎此刻要是已经停了（房间都断了）就立刻交还；还在跑的话等它停下
    /// （`engineDidDisable` 会再走一遍 `apply`）。出：清去重键，按引擎最近一次的状态重算 ——
    /// 闲着就是把常驻会话重新激活（按住说话零等待、耳机按键要靠它）。
    func setIdleSuspended(_ on: Bool) {
        guard on != idleSuspended else { return }
        idleSuspended = on
        if on {
            cancelRecoveryRetry(clearBanner: true)
            resetYieldState()
        }
        log("闲置休眠 → \(on ? "进（交还音频会话）" : "出（恢复常驻会话）")")
        #if os(iOS)
            CCHeadsetMute.shared.evaluate(on ? "闲置休眠进" : "闲置休眠出")
        #endif
        guard installed else {
            if isSessionSuspended { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
            return
        }
        observer.setSessionSuspended(isSessionSuspended, label: disconnected ? "挂断全部" : "闲置休眠", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
    }

    /// 休眠中再试一次交还（第一次可能因为房间还没断干净、I/O 还在跑被拒）。不在休眠就什么都不做。
    func retryIdleRelease() {
        guard idleSuspended, installed else { return }
        observer.setSessionSuspended(true, label: "闲置休眠", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
    }

    /// 「挂断全部」第一步（断房间之前调）：撤掉独占音频 / 无手模式一的实际占用，但**保留用户开关设置**，
    /// 重新连接（`resumeFromDisconnect`）时自动按原开关恢复。
    func prepareDisconnect() {
        disconnectReleaseTask?.cancel()
        disconnectReleaseTask = nil
        cancelTransitionTasks()
        transitionState.cancel()
        Self.writeLatestSwitchToken(transitionState.token)
        transitionPhase = .idle
        cancelRecoveryRetry(clearBanner: true)
        resetYieldState()
        disconnected = true
        log("挂断全部 → 暂停语音常开与头部控制效果（保留配置：模式=\(voiceMode.label) 手势(\(gestureTogglesSummary))）")
        #if os(iOS)
            // 先退耳机静音手势模式（取消系统静音、停后台挂麦的耳机模式）
            CCHeadsetMute.shared.evaluate("挂断全部")
            // 停后台挂麦引擎（含外接麦/场景挂麦及重试）
            CCBackgroundMic.shared.suspendForDisconnect()
            // 撤 NowPlaying 卡片并禁用全部远程命令
            CCNowPlaying.shared.setSystemControls(false)
        #endif
    }

    /// 「挂断全部」第二步（全部房间 `session.end()` 之后调）：停掉引擎后调
    /// `setActive(false, options: .notifyOthersOnDeactivation)` 把音频会话还给别的 App，并带兜底重试。
    func releaseForDisconnect() {
        guard disconnected else { return }
        if installed {
            observer.setHeadsetControl(false)
            observer.setSessionSuspended(true, label: "挂断全部", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
        } else {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                isReleased = true
                log("挂断全部 → 交还音频会话（setActive false）")
            } catch {
                log("⚠️ 挂断全部：交还音频会话失败 \(error.localizedDescription)")
            }
        }
        // 兜底：断房后 WebRTC 引擎停 I/O 可能有异步尾巴，按固定间隔补交还。
        disconnectReleaseTask?.cancel()
        disconnectReleaseTask = Task { @MainActor [weak self] in
            var prev: TimeInterval = 0
            for delay in CCAudioRecoveryRules.disconnectReleaseFallbackDelays {
                let step = max(0, delay - prev)
                prev = delay
                try? await Task.sleep(for: .seconds(step))
                guard let self, !Task.isCancelled, self.disconnected else { return }
                self.retryDisconnectRelease()
            }
            self?.disconnectReleaseTask = nil
        }
    }

    /// 挂断全部后补试一次交还音频会话（若仍挂断且上次被运行中的 I/O 挡住）。
    func retryDisconnectRelease() {
        guard disconnected, installed else { return }
        observer.setSessionSuspended(true, label: "挂断全部", forceIfEngineStopped: !AudioManager.shared.isEngineRunning)
    }

    /// 重新连接（`CCRooms.startAll()`）时调：取消挂断释放态，按用户保存的开关状态恢复音频会话、NowPlaying、耳机模式与后台挂麦。
    func resumeFromDisconnect() {
        guard disconnected else { return }
        disconnectReleaseTask?.cancel()
        disconnectReleaseTask = nil
        disconnected = false
        log("重新连接 → 按原模式恢复音频会话（模式=\(voiceMode.label) 生效常开=\(isExclusiveActive ? "开" : "关") 生效头控=\(isHeadControlActive ? "开" : "关") 手势(\(gestureTogglesSummary))）")
        if installed {
            observer.setSessionSuspended(isSessionSuspended, label: "闲置休眠")
        }
        syncExclusiveAudio(reason: "重新连接")
        #if os(iOS)
            CCExternalMic.shared.routeChanged()
            CCBackgroundMic.shared.retryIfNeeded(reason: "重新连接")
        #endif
    }

    /// App 进前台 / 后台。**只记日志**（会话 / 路由在那一刻是什么样），会话本身只跟「独占音频」开关绑定。
    func setForeground(_ on: Bool) {
        guard installed else { return }
        observer.setForeground(on)
    }

    private init() {}

    /// 把静音模式**重新按回 `.restart`**。
    ///
    /// ## ⭐ 这是「加第二个房间就抢麦」的真因
    ///
    /// SDK 的 `LocalMedia.observeDevices()` 里有这么一句（2.17.0 第 114 行）：
    ///
    /// ```swift
    /// try? AudioManager.shared.set(microphoneMuteMode: .inputMixer) // don't play mute sound effect
    /// ```
    ///
    /// 而 `.inputMixer` 是什么，SDK 自己的文档注释写得清清楚楚：
    ///
    /// > Simply mutes the output of the input mixer.
    /// > **The mic indicator remains on**, and the internal `AVAudioEngine`
    /// > continues running without reconfiguration.
    ///
    /// ⇒ **「闭麦」在这个模式下只是把输入调成静音 —— 麦克风一直开着，灯一直亮。**
    ///
    /// ## 为什么是「第二个房间」
    ///
    /// `AudioManager` 是**全进程单例**，而 `LocalMedia` 是**每个房间一份**。
    /// 每建一个房间槽位就 `LocalMedia(session:)` 一次，
    /// 每一次都把这个全局模式**覆盖成 `.inputMixer`**。
    ///
    /// 我们在 `install()` 里设的 `.restart` 只设一次、在 App 启动时。
    /// 第一个房间的 `LocalMedia` 建在它之前（所以一个房间时是好的），
    /// **而第二个房间建在它之后 —— 一建就把我们那句覆盖掉。**
    /// 退出那个房间也不会恢复，因为没有任何人再设回来。
    ///
    /// ⇒ 三个现象一次全中：
    ///   一个房间不亮 ／ 加第二个就亮 ／ 退出也不灭。
    ///
    /// ⚠️ 「为什么第一个房间不受影响」是**推断**（取决于构造顺序）；
    /// 「每个 `LocalMedia` 都会覆盖成 `.inputMixer`、而那个模式让灯常亮」
    /// 是**SDK 源码和它自己的文档注释**，不是推断。
    ///
    /// ⚠️ 所以这个函数**必须在每次建 `LocalMedia` 之后调**，不能只在启动时调。
    ///
    /// 完整来龙去脉（含三档模式对照、两步接力、已知未解）见
    /// `docs/ios-mic-indicator.md`。
    func reassertMuteMode() {
        do {
            try AudioManager.shared.set(microphoneMuteMode: .restart)
            muteMode = "restart（闭麦真的停录音）"
        } catch {
            muteMode = "⚠️ 设置失败，闭麦仍占麦: \(error.localizedDescription)"
        }
        // ⚠️ **成功路径也要打。** 上一版只在 `catch` 里 print ——
        //    于是我写了一条「加房间时该再打出这行」的验收判据，
        //    而那行在成功时**根本不会出现**。
        //    按那条判据，一次成功的修复会被判成「位置不对」而回退。
        //
        // ⇒ **判据里引用「某行日志会出现」时，必须当场确认那行真的会打。**
        //    我当时没核，是 tommy 在回报前查了实现才没走成那一步。
        CCDiagLog.log("CCAudioSessionPolicy", "静音模式：\(muteMode)")
    }

    /// 关掉 SDK 的「录音一直预热」（`AudioManager.setRecordingAlwaysPreparedMode`）。
    ///
    /// SDK 的 `LocalMedia.observeDevices()`（2.17.0 第 117 行）每建一个 `LocalMedia`
    /// 就开一次它。它的文档原话：「the audio engine is started configured for mic input
    /// in a muted state」—— **闭着麦也让引擎按录音配置跑起来**，图的是开口时快。
    ///
    /// 跟我们「不说话时让出麦克风」正面冲突：它把引擎拉成录音态（麦克风灯亮），
    /// 我们的观察者看到在录又不该录，把会话切回只放音、引擎停掉重来 ——
    /// Chris 2026-10-05 说的「启动时麦克风先绿后关、声音滋溜一小节」，
    /// 那一小节就是放着声的引擎被这么来回拆了一次。
    ///
    /// 跟 `reassertMuteMode` 同一个道理：每建一个房间都会被 SDK 改回去，所以每次都要关。
    func dropAlwaysPrepared(reason: String) async {
        guard AudioManager.shared.isRecordingAlwaysPreparedMode else { return }
        do {
            try await AudioManager.shared.setRecordingAlwaysPreparedMode(false)
            log("关掉录音预热（\(reason)）")
        } catch {
            log("⚠️ 关录音预热失败（\(reason)）：\(error.localizedDescription)")
        }
    }

    /// **在 App 启动时调一次，连房间之前。**
    ///
    /// SDK 的文档明确说 `isAutomaticConfigurationEnabled` 要在连接前设。
    func install() {
        guard !installed else { return }
        installed = true

        let manager = AudioManager.shared
        manager.audioSession.isAutomaticConfigurationEnabled = false
        manager.customConfigureAudioSessionFunc = nil

        // 链的顺序 = 调用顺序。我们排第一个，随后仍然把 SDK 原来那两个接上：
        //   audioSession —— 自动配置已关，它退化成透传，但仍在维护
        //                   `acquireSessionRequirement` 那套记账（SoundPlayer 用）
        //   mixer        —— 干实活的，**绝对不能漏**，漏了就没有混音输出
        manager.set(engineObservers: [observer, manager.audioSession, manager.mixer])

        // 默认的 .voiceProcessing 静音法「引擎照录只是把输入静音」，
        // 那样麦克风还是被占着。.restart 才是真的停录音。
        do {
            try manager.set(microphoneMuteMode: .restart)
            muteMode = "restart（闭麦真的停录音）"
            // ⚠️ **诊断页显示一份，日志也要打一份。**
            //
            // 这一行是 2026-09-22 补的，起因很具体：tommy（跑在 Mac 上、
            // 看不到屏幕）拿不到这个量 —— 它只在诊断页显示。
            // 于是我给它定的失败判据「静音模式 restart 而灯还亮」
            // **它结构上执行不了**，只能拿一个能看到的代理去顶替，然后判错。
            //
            // ⇒ 判据分配是**可以设计的**，不是「这个量恰好在不在日志里」。
            //   一行 print 的成本，换掉一整轮「让人去截图」的往返。
            CCDiagLog.log("CCAudioSessionPolicy", "静音模式：\(muteMode)")
        } catch {
            // 不致命：只是静音时麦克风仍被占着，退回今天的行为。
            // **但一定要让人看得见** —— 见 `muteMode` 上面那段。
            muteMode = "⚠️ 设置失败，闭麦仍占麦: \(error.localizedDescription)"
            CCDiagLog.log("CCAudioSessionPolicy", "静音模式：\(muteMode)")
        }

        if CCPowerTest.current.noVP {
            do {
                try manager.setPlatformVoiceProcessingAllowed(false)
                CCDiagLog.log("CCAudioSessionPolicy", "测试参数：已关平台语音处理（-ccPowerNoVP）")
            } catch {
                CCDiagLog.log("CCAudioSessionPolicy", "⚠️ 测试参数关语音处理失败: \(error.localizedDescription)")
            }
        }

        observer.setHeadsetControl(isExclusiveActive)
        observer.onApply = { [weak self] text, capturing, released, config in
            Task { @MainActor in
                self?.log("引擎 → \(text)")
                self?.lastApplied = text
                self?.isCapturing = capturing
                self?.isReleased = released
                if let config {
                    self?.lastConfig = config
                    if self?.recoveryState.isFailing == true {
                        self?.cancelRecoveryRetry(clearBanner: true)
                    }
                }
                self?.transitionSignalChanged()
            }
        }
        observer.onApplyFailure = { [weak self] errText in
            Task { @MainActor in
                guard let self else { return }
                // 切档过程中单次配置失败（如 '!pri'）绝不立刻弹「切换失败」：
                // 由切档状态机自己走 1s/2s/4s 退避重试，直到 8s 总超时仍失败才提示；
                // 非切档场景才交给通用自愈退避队列，避免两边同时重配打架。
                if !self.transitionState.phase.isSwitching {
                    self.handleApplyFailure(errorText: errText)
                }
            }
        }
        lastApplied = "已接管，等引擎第一次启动"
    }

    // MARK: - 被打断之后自己爬起来

    /// **跟「让出麦克风」那个开关无关，永远装。**
    ///
    /// 这两件事是两个毛病，不该绑在一个开关上：让出麦克风是想让别的 App
    /// 能用麦；这一段是防「App 还活着但彻底哑了」。
    ///
    /// ## 症状
    ///
    /// Chris 2026-09-20：「后台放久了以后就没声了。下一次 bot 说话它不出声，
    /// 我去点，应用也没退出，就是单纯的不出声。」
    ///
    /// ## 为什么会哑
    ///
    /// iOS 会在来电话、Siri、闹钟、别的 App 抢独占音频、以及音频服务自己
    /// 重启的时候**把我们的 session 停掉**，然后发一条通知。
    ///
    /// ⚠️ **中断结束时 iOS 不会替你重新激活** —— 这是最容易漏的一条：
    /// `.ended` 只是告诉你「可以了」，`setActive(true)` 得自己调。
    /// 不调的话 session 就一直停着：WebRTC 照收音频帧，一个字也出不了喇叭。
    /// **App 活着、连接正常、界面一切如常，就是没声音** —— 正是 Chris 描述的样子。
    ///
    /// 扒过了：app 里一处中断处理都没有，`client-sdk-swift` 2.17.0 的 Swift 层
    /// 也没有（WebRTC 那个 xcframework 里有没有我看不到源码，**不下结论**；
    /// 但这个毛病现在就在发生，说明现有的那些不够）。
    func installRecovery() {
        guard !recoveryInstalled else { return }
        recoveryInstalled = true

        let nc = NotificationCenter.default

        #if os(iOS)
            let co = CXCallObserver()
            let relay = CallObserverRelay { [weak self] hasActive, total, justEnded in
                Task { @MainActor in
                    self?.handleCallStateChanged(hasActiveCall: hasActive, totalCalls: total, callJustEnded: justEnded)
                }
            }
            co.setDelegate(relay, queue: .main)
            callObserver = co
            callObserverRelay = relay
        #endif

        nc.addObserver(forName: AVAudioSession.interruptionNotification,
                       object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            // 打断原因（iOS 14.5+）与「结束后该不该接着放」。
            var why = ""
            var rawReason: UInt = 0
            if let r = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt {
                rawReason = r
                why = " reason=\(r)"
            }
            let shouldResume: Bool
            if let o = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt {
                shouldResume = AVAudioSession.InterruptionOptions(rawValue: o).contains(.shouldResume)
                if shouldResume { why += " shouldResume" }
            } else {
                shouldResume = false
            }
            let detail = why   // 不能把 var 捕获进并发闭包（Swift 6 报错）
            let reasonCode = rawReason
            Task { @MainActor in
                self?.log("打断\(type == .began ? "开始" : "结束")\(detail)")
                switch type {
                case .began:
                    // 进入「已让出」态：电话类打断由 CallKit 全部通话结束直接驱动恢复；非电话类保留每 2s 兜底探测。
                    let activeCall = self?.hasActivePhoneCall ?? false
                    self?.enterYielded(
                        reason: "音频被打断(reason=\(reasonCode))",
                        startPassiveProbe: true,
                        hasActiveCall: activeCall
                    )
                case .ended:
                    self?.handleInterruptionEnded(shouldResume: shouldResume)
                @unknown default:
                    self?.handleInterruptionEnded(shouldResume: false)
                }
            }
        }

        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                       object: nil, queue: .main) { [weak self] _ in
            // 音频服务整个重启了，所有音频对象都作废。重设一遍是必须的第一步；
            // 光这一步够不够我不确定，所以**要在诊断页看得见它发生过** ——
            // 「偶尔哑一次」和「音频服务崩过」必须能分开。
            Task { @MainActor in self?.recover(reason: "⚠️ 音频服务重启过") }
        }

        nc.addObserver(forName: AVAudioSession.routeChangeNotification,
                       object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return }
            let reasonEnum = AVAudioSession.RouteChangeReason(rawValue: raw)
            let unplugged = reasonEnum == .oldDeviceUnavailable
            let newlyAvailable = reasonEnum == .newDeviceAvailable
            let eventUptime = ProcessInfo.processInfo.systemUptime
            #if os(iOS)
                // 0ms 通知外接麦监测器进入路由稳定期，防止摘戴 AirPods 引起的抖动/假零在跳主线程前就误触发开麦。
                CCExternalMic.monitor.noteRouteChange(at: eventUptime)
            #endif
            let cat = AVAudioSession.sharedInstance().category.rawValue
                .replacingOccurrences(of: "AVAudioSessionCategory", with: "")
            Task { @MainActor in
                self?.lastRouteChangeAt = Date()
                self?.lastRouteChangeUptime = eventUptime
                let routeNow = AVAudioSession.sharedInstance().currentRoute
                let hasBTNow = (routeNow.outputs + routeNow.inputs).contains {
                    $0.portType == .bluetoothHFP || $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE
                }
                if newlyAvailable && hasBTNow {
                    self?.lastBTNewDeviceUptime = eventUptime
                }
                if unplugged {
                    self?.lastBTOldDeviceUptime = eventUptime
                }
                // 每次路由变化都记（类别变了也走这条），只有拔设备才自愈 ——
                // 耳机拔了 / 蓝牙断了时 iOS 会暂停，我们要接着放。
                let outs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
                let ins = AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType.rawValue).joined(separator: ",")
                let pref = AVAudioSession.sharedInstance().preferredInput.map { "\($0.portType.rawValue)「\($0.portName)」" } ?? "无"
                let opts = AVAudioSession.sharedInstance().categoryOptions
                let bt = opts.contains(.allowBluetoothHFP) ? "HFP+A2DP" : opts.contains(.allowBluetoothA2DP) ? "A2DP" : "无蓝牙"
                self?.log("路由变化 reason=\(raw) 类别=\(cat)(\(bt)) 出=\(outs) 入=\(ins) 首选入=\(pref)")
                if self?.isYielded == true {
                    // 已让给其他 App（如微信输入法刚切 HFP）：不抢回会话、不设首选输入、不进耳机静音模式。
                    #if os(iOS)
                        CCHeadsetMute.shared.evaluate("路由变化(已让出)")
                    #endif
                    return
                }
                if unplugged { self?.recover(reason: "设备拔掉了") }
                // 戴上 / 摘下耳机、别的 App（比如输入法）用完把路由还回来时：输入跟着输出重新对齐。
                // 不会跟用户抢输出：推外接麦把耳机拽走过就撤回、不再推（`CCInputPickRules.Guard`）。
                CCAudioSessionPolicy.followOutputForInput(why: "路由变化 reason=\(raw)")
                #if os(iOS)
                    // 外接麦插 / 拔 → 外接麦模式进 / 出（静音键 ＝ 按住说话，见 CCExternalMic）。
                    CCExternalMic.shared.routeChanged()
                    CCHeadsetMute.shared.evaluate("路由变化 reason=\(raw)")
                #endif
                self?.transitionSignalChanged()
            }
        }

        #if os(iOS)
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification,
                       object: nil, queue: .main) { [weak self] _ in
            // **兜底。** 上面三条哪条漏了，回前台这一下也能救回来 ——
            // 而「我去点开」正是 Chris 发现哑掉的那个时刻。
            CCPTTTrace.mark("didBecomeActive")
            Task { @MainActor in
                guard let self else { return }
                if self.isYielded {
                    self.lastRecovery = "回前台自检 → 跳过（已让给其他 App：\(self.yieldReason ?? "被打断")）"
                    self.log("自愈：\(self.lastRecovery)")
                    return
                }
                self.recover(reason: "回前台自检")
                #if os(iOS)
                    CCHeadsetMute.shared.evaluate("回前台")
                #endif
            }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification,
                       object: nil, queue: .main) { _ in
            CCPTTTrace.mark("willEnterForeground")
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                       object: nil, queue: .main) { _ in
            CCPTTTrace.mark("didEnterBackground")
        }
        #endif
    }

    /// ⚠️ **不做「只在哑了的时候才修」的聪明判断。**
    ///
    /// 系统**没有公开 API 能查 session 还是不是激活的**（`isOtherAudioPlaying`
    /// 问的是别人，不是自己）。想省这一下就只能靠一个猜出来的判据 ——
    /// 而这个 bug 本身就难复现，一个猜错的判据会让它继续难复现。
    ///
    /// 直接无条件 `setActive(true)`：对已经激活的 session 它基本是空操作，
    /// 一次前台切换一次，代价可以忽略。
    /// 界面顶部「音频通道恢复失败」提示条的手动重试入口。
    func retryNow() {
        retryTask?.cancel()
        retryTask = nil
        if isYielded {
            reclaimIfYielded(source: "手动重试")
            return
        }
        recover(reason: "手动重试")
    }

    // MARK: - 「已让出」状态管理（不跟微信输入法 / 来电 / 其他 App 抢焦点）

    /// 进入「已让出」态：暂停正在播的房间（发 cc.playback.pause reason=interrupt）、静音全部远端音轨、停后台挂麦引擎、退耳机静音模式、取消退避重试与错误条。
    private func enterYielded(reason: String, startPassiveProbe: Bool, hasActiveCall: Bool = false) {
        let now = Date()
        let activeCallNow = hasActiveCall || hasActivePhoneCall
        let newly = yieldState.beginYield(
            reason: reason,
            startPassiveProbe: startPassiveProbe,
            hasActiveCall: activeCallNow,
            now: now
        )
        isYielded = true
        yieldReason = reason
        cancelRecoveryRetry(clearBanner: true)
        observer.setYielded(true)
        lastRecovery = "已让出（\(reason)）"

        // 先检查所有正在播的房间并发送 cc.playback.pause {reason:"interrupt"}，记下 fid 与位置以便来电结束或 .shouldResume 续播
        let pausedNow = CCPlaySyncDriver.shared.pausePlayingRoomsForYield()
        // 立刻静音所有房间的远端音轨（track.volume = 0），并刷新对外呈现态确保让出期间绝不显示 playing
        CCPlaySyncDriver.shared.setYieldSilenced(true)
        if !pausedNow.isEmpty {
            yieldState.recordPausedRooms(pausedNow)
            let desc = pausedNow.map { "\($0.room) fid=\($0.fid) 位置=\(String(format: "%.2f", $0.pos))s" }.joined(separator: "; ")
            log("让出暂停播放：\(desc)（已发 cc.playback.pause reason=interrupt，全部远端音轨已静音）")
        } else if newly {
            log("让出检查播放：当前无房间在播（全部远端音轨已静音）")
        }

        #if os(iOS)
            CCLocalReplyPlayer.shared.pauseLocal()
            CCCardAudio.shared.pauseAll()
            CCHeadsetMute.shared.evaluate("已让出(\(reason))")
            CCBackgroundMic.shared.suspendForYield()
            CCNowPlaying.shared.setSystemControls(false)
        #endif

        let runNonCallProbe = startPassiveProbe && !yieldState.sawCallDuringYield && !yieldState.callActive
        let probeNote: String
        if yieldState.callActive || yieldState.sawCallDuringYield {
            probeNote = "，检测到活跃通话(CallKit)，等所有通话结束即恢复"
        } else if runNonCallProbe {
            probeNote = "，启动非电话打断兜底探测(每2s)"
        } else {
            probeNote = "，等中断结束或用户操作"
        }
        if newly {
            log("已让出音频：原因=\(reason) 模式=\(voiceMode.label)\(probeNote)")
        } else {
            log("保持已让出：原因=\(reason)\(probeNote)")
        }
        if runNonCallProbe {
            startPassiveProbeLoop()
        } else {
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
        }
    }

    private func handleCallStateChanged(hasActiveCall: Bool, totalCalls: Int, callJustEnded: Bool) {
        if isYielded || callJustEnded {
            log("CallKit 通话状态变化：活跃通话=\(hasActiveCall ? "有" : "无")（总计=\(totalCalls) 本次hasEnded=\(callJustEnded ? "是" : "否") 让出中=\(isYielded ? "是" : "否")）")
        }
        let decision = yieldState.updateCallState(hasActiveCall: hasActiveCall, now: Date())
        switch decision {
        case let .stayYielded(cancelPendingRestore):
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
            if cancelPendingRestore {
                callEndRestoreTask?.cancel()
                callEndRestoreTask = nil
                log("CallKit 检测到新活跃通话：已取消待执行的挂断恢复缓冲")
            }
        case let .scheduleCallEndRestore(delaySec):
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
            callEndRestoreTask?.cancel()
            let bufferMs = Int((delaySec * 1000).rounded())
            log("CallKit 报告所有通话已结束 → 等待 \(bufferMs)ms 音频路由切回缓冲后立刻恢复")
            callEndRestoreTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(bufferMs))
                guard let self, !Task.isCancelled else { return }
                self.callEndRestoreTask = nil
                self.executeCallEndRestore()
            }
        case .ignore:
            break
        }
    }

    private func executeCallEndRestore() {
        guard isYielded, !isSessionSuspended else { return }
        let savedPaused = yieldState.pausedEntries
        let decision = yieldState.completeCallEndRestore(now: Date())
        guard case let .restoreNow(durationMs) = decision else { return }
        passiveProbeTask?.cancel()
        passiveProbeTask = nil
        callEndRestoreTask?.cancel()
        callEndRestoreTask = nil
        isYielded = false
        yieldReason = nil
        observer.setYielded(false)
        CCPlaySyncDriver.shared.setYieldSilenced(false)
        log("结束让出并恢复：触发来源=通话全部结束(CallKit) 让出时长=\(durationMs)ms 模式=\(voiceMode.label)")
        let ok = recover(reason: "通话全部结束(CallKit)", forceSyncPeripherals: true, forceActivate: true, suppressYieldOnFailure: true)
        if ok {
            resumeAfterCallEnd(savedPaused)
        } else {
            log("通话全部结束(CallKit) 首次激活未成，500ms 后补试一次以等系统电话通道彻底释放")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !self.isYielded, !self.isSessionSuspended else { return }
                let ok2 = self.recover(reason: "通话全部结束(CallKit重试)", forceSyncPeripherals: true, forceActivate: true)
                if ok2 {
                    self.resumeAfterCallEnd(savedPaused)
                }
            }
        }
    }

    private func resumeAfterCallEnd(_ savedPaused: [CCAudioRecoveryRules.AudioYield.PausedEntry]) {
        let willResume = CCAudioRecoveryRules.AudioYield.shouldAutoResumePlayback(trigger: .callKitAllCallsEnded) && !savedPaused.isEmpty
        if willResume {
            let desc = savedPaused.map { "\($0.room) fid=\($0.fid) 位置=\(String(format: "%.2f", $0.pos))s" }.joined(separator: "; ")
            log("恢复后自动续播=是（来源=通话全部结束(CallKit)，\(desc)）")
            CCPlaySyncDriver.shared.resumeRoomsAfterInterrupt(savedPaused)
        } else {
            log("恢复后自动续播=否（来源=通话全部结束(CallKit)，来电前无在播房间）")
        }
    }

    private func handleInterruptionEnded(shouldResume: Bool) {
        let now = Date()
        let savedPaused = yieldState.pausedEntries
        let decision = yieldState.interruptionEnded(shouldResume: shouldResume, now: now)
        switch decision {
        case let .restoreNow(durationMs):
            passiveProbeTask?.cancel()
            passiveProbeTask = nil
            callEndRestoreTask?.cancel()
            callEndRestoreTask = nil
            isYielded = false
            yieldReason = nil
            observer.setYielded(false)
            CCPlaySyncDriver.shared.setYieldSilenced(false)
            log("结束让出并恢复：触发来源=中断结束(shouldResume) 让出时长=\(durationMs)ms 模式=\(voiceMode.label)")
            recover(reason: "中断结束(shouldResume)", forceSyncPeripherals: true, forceActivate: true)
            let willResume = CCAudioRecoveryRules.AudioYield.shouldAutoResumePlayback(trigger: .interruptionEndedShouldResume) && !savedPaused.isEmpty
            if willResume {
                let desc = savedPaused.map { "\($0.room) fid=\($0.fid) 位置=\(String(format: "%.2f", $0.pos))s" }.joined(separator: "; ")
                log("恢复后自动续播=是（来源=中断结束(shouldResume)，\(desc)）")
                CCPlaySyncDriver.shared.resumeRoomsAfterInterrupt(savedPaused)
            } else {
                log("恢复后自动续播=否（来源=中断结束(shouldResume)，让出前无在播房间）")
            }
        case .stayYieldedStartProbe:
            isYielded = true
            if yieldState.callActive || yieldState.sawCallDuringYield {
                log("中断结束未带 shouldResume（电话主导中）：保持已让出，等待 CallKit 通话全部结束")
            } else {
                log("中断结束未带 shouldResume：保持已让出，启动非电话兜底探测（每 2s 检查，双 false 持续 ≥2s 安静恢复）")
                startPassiveProbeLoop()
            }
        case .notYielded:
            // 极少数未收到 began 直接收到 ended 的情况：只有带 shouldResume 且无其他 App 占音才恢复。
            let s = AVAudioSession.sharedInstance()
            if shouldResume && !s.isOtherAudioPlaying && !s.secondaryAudioShouldBeSilencedHint {
                recover(reason: "中断结束(shouldResume)", forceSyncPeripherals: true)
            } else {
                log("中断结束（非让出态，shouldResume=\(shouldResume ? "是" : "否") otherAudio=\(s.isOtherAudioPlaying ? "是" : "否")）→ 不主动抢焦")
            }
        }
    }

    private func startPassiveProbeLoop() {
        passiveProbeTask?.cancel()
        let interval = CCAudioRecoveryRules.AudioYield.passiveProbeIntervalSec
        passiveProbeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard let self, !Task.isCancelled else { return }
                guard self.isYielded, !self.isSessionSuspended else {
                    self.passiveProbeTask = nil
                    return
                }
                let s = AVAudioSession.sharedInstance()
                let other = s.isOtherAudioPlaying
                let silenced = s.secondaryAudioShouldBeSilencedHint
                let savedPaused = self.yieldState.pausedEntries
                let res = self.yieldState.pollPassive(
                    isOtherAudioPlaying: other,
                    secondarySilenced: silenced,
                    now: Date()
                )
                switch res {
                case .keepWaiting:
                    continue
                case let .quietRestore(durationMs):
                    self.passiveProbeTask = nil
                    self.callEndRestoreTask?.cancel()
                    self.callEndRestoreTask = nil
                    self.isYielded = false
                    self.yieldReason = nil
                    self.observer.setYielded(false)
                    CCPlaySyncDriver.shared.setYieldSilenced(false)
                    self.log("结束让出并恢复：触发来源=非电话兜底探测(双false持续≥2s) 让出时长=\(durationMs)ms 模式=\(self.voiceMode.label)")
                    self.recover(reason: "非电话兜底探测恢复", forceSyncPeripherals: true, forceActivate: true)
                    // 被动探测恢复绝不自动续播，保留暂停态并更新卡片为「已暂停，可继续」由用户决定
                    let willResume = CCAudioRecoveryRules.AudioYield.shouldAutoResumePlayback(trigger: .passiveProbe)
                    if !willResume, !savedPaused.isEmpty {
                        let desc = savedPaused.map { "\($0.room) fid=\($0.fid)" }.joined(separator: "; ")
                        self.log("恢复后自动续播=否（来源=非电话兜底探测，保持暂停由用户决定，已刷卡片为「已暂停，可继续」：\(desc)）")
                        CCPlaySyncDriver.shared.publishPausedCardsForRooms(savedPaused)
                    } else {
                        self.log("恢复后自动续播=否（来源=非电话兜底探测）")
                    }
                    return
                }
            }
        }
    }

    /// 仅清掉让出状态（供 `setVoiceMode` 随后直接走切档激活流用，避免重复 setActive）。
    private func clearYieldStateForUserAction(source: String) {
        passiveProbeTask?.cancel()
        passiveProbeTask = nil
        callEndRestoreTask?.cancel()
        callEndRestoreTask = nil
        let savedPaused = yieldState.pausedEntries
        let ms = yieldState.reclaimByUser(now: Date()) ?? 0
        isYielded = false
        yieldReason = nil
        observer.setYielded(false)
        CCPlaySyncDriver.shared.setYieldSilenced(false)
        log("结束让出并恢复：触发来源=\(source) 让出时长=\(ms)ms 模式=\(voiceMode.label)")
        if !savedPaused.isEmpty {
            log("恢复后自动续播=否（来源=用户主动(\(source))，按现有交互逻辑处理）")
        }
    }

    /// 用户主动操作（按住说话 / 点头说话 / 外接麦开麦 / 显式播放控制）时主动把音频焦点接回。
    func reclaimIfYielded(source: String) {
        guard isYielded else { return }
        clearYieldStateForUserAction(source: source)
        guard !isSessionSuspended else { return }
        recover(reason: "用户主动(\(source))", forceSyncPeripherals: true, forceActivate: true)
    }

    private func resetYieldState() {
        passiveProbeTask?.cancel()
        passiveProbeTask = nil
        callEndRestoreTask?.cancel()
        callEndRestoreTask = nil
        yieldState.reset()
        isYielded = false
        yieldReason = nil
        observer.setYielded(false)
        CCPlaySyncDriver.shared.setYieldSilenced(false)
    }

    private func handleApplyFailure(errorText: String) {
        let s = AVAudioSession.sharedInstance()
        if CCAudioRecoveryRules.AudioYield.shouldYieldInsteadOfRetry(
            errorText: errorText,
            isOtherAudioPlaying: s.isOtherAudioPlaying,
            secondarySilenced: s.secondaryAudioShouldBeSilencedHint
        ) {
            enterYielded(reason: "引擎配置被占(\(CCAudioRecoveryRules.Backoff.shortError(errorText)))", startPassiveProbe: true)
            return
        }
        guard sessionGate.allowsRecovery else { return }
        // 若已经排着下一次退避重试（比如刚由 recover 触发），不重复叠加。
        guard retryTask == nil else { return }
        scheduleRecoveryRetry(reason: "引擎配置失败", errorText: errorText)
    }

    private func scheduleRecoveryRetry(reason: String, errorText: String, errorCode: Int? = nil) {
        let s = AVAudioSession.sharedInstance()
        if CCAudioRecoveryRules.AudioYield.shouldYieldInsteadOfRetry(
            errorText: errorText,
            errorCode: errorCode,
            isOtherAudioPlaying: s.isOtherAudioPlaying,
            secondarySilenced: s.secondaryAudioShouldBeSilencedHint
        ) {
            enterYielded(reason: "\(reason)(\(CCAudioRecoveryRules.Backoff.shortError(errorText)))", startPassiveProbe: true)
            return
        }
        guard sessionGate.allowsRecovery else {
            cancelRecoveryRetry(clearBanner: true)
            return
        }
        let wait = recoveryState.recordFailure(reason: reason, error: errorText, now: Date())
        recoveryFailures = recoveryState.failures
        recoveryBannerTitle = recoveryState.bannerTitle
        recoveryBannerDetail = recoveryState.bannerDetail
        lastRecovery = "\(reason) → 重新激活失败（第 \(recoveryState.failures) 次，\(Int(wait))s 后重试）: \(errorText)"
        print("[CCAudioSessionPolicy] \(lastRecovery)")
        log("自愈：\(lastRecovery)")

        retryTask?.cancel()
        let nextAttempt = recoveryState.failures
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.retryTask = nil
            self.recover(reason: "自动重试#\(nextAttempt)")
        }
    }

    private func cancelRecoveryRetry(clearBanner: Bool) {
        retryTask?.cancel()
        retryTask = nil
        if clearBanner {
            recoveryState.cancel()
            recoveryFailures = 0
            recoveryBannerTitle = nil
            recoveryBannerDetail = nil
        }
    }

    @discardableResult
    private func recover(
        reason: String,
        forceSyncPeripherals: Bool = false,
        forceActivate: Bool = false,
        suppressYieldOnFailure: Bool = false
    ) -> Bool {
        // 挂断全部 / 闲置休眠 / 已让出中：绝不自动抢回音频会话。
        guard sessionGate.allowsRecovery else {
            cancelRecoveryRetry(clearBanner: true)
            let stateLabel = disconnected ? "已挂断全部" : idleSuspended ? "闲置休眠中" : "已让给其他 App"
            lastRecovery = "\(reason) → 跳过（\(stateLabel)）"
            if isYielded {
                log("让出期间拦截激活尝试：来源=自愈(\(reason)) → 已拦下")
            } else {
                log("自愈：\(lastRecovery)")
            }
            return false
        }
        // **让出状态下什么都不做**（除非正处于激活失败退避重试中，或刚结束打断让出需要强制重新激活）。
        guard !isReleased || recoveryState.isFailing || forceActivate else {
            lastRecovery = "\(reason) → 跳过（当前是让出状态，没有东西要恢复）"
            print("[CCAudioSessionPolicy] \(lastRecovery)")
            log("自愈：\(lastRecovery)")
            return true
        }

        // 回前台 / 手动触发时先掐掉还在睡的退避定时器，避免重复触发。
        retryTask?.cancel()
        retryTask = nil

        // 主线程同步做（Chris 12-07 20:11：真要重设时没设好就该等，挪到后台反而状态不确定）。
        // 切档进行中或切档失败后自愈：一律按「当前目标档位」配，不用切档前残余的旧 `lastConfig`。
        let session = AVAudioSession.sharedInstance()
        let desiredConfig = Self.residentConfig(exclusive: isExclusiveActive, externalMic: externalMic)
        let targetConfig = (transitionState.phase.isSwitching || transitionState.phase.isFailed(for: voiceMode))
            ? desiredConfig
            : (lastConfig ?? desiredConfig)
        do {
            let needCategory = session.category != targetConfig.category
                || session.mode != targetConfig.mode
                || recoveryState.isFailing
                || transitionState.phase.isSwitching
                || transitionState.phase.isFailed(for: voiceMode)
            if needCategory {
                CCPTTTrace.mark("自愈（\(reason)）：setCategory 开始（当前 \(session.category.rawValue)/\(session.mode.rawValue)）")
                try session.setCategory(targetConfig.category, mode: targetConfig.mode, options: targetConfig.categoryOptions)
                CCPTTTrace.mark("自愈：setCategory 返回")
            }
            try? session.setPreferredIOBufferDuration(0.02)
            CCPTTTrace.mark("自愈（\(reason)）：setActive(true) 开始")
            try session.setActive(true)
            CCPTTTrace.mark("自愈：setActive(true) 返回")
            if targetConfig.category == .playAndRecord {
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            }
            observer.markActive(targetConfig)
            lastConfig = targetConfig
            isReleased = false
            let prevFailures = recoveryState.recordSuccess()
            recoveryFailures = 0
            recoveryBannerTitle = nil
            recoveryBannerDetail = nil
            let retryNote = prevFailures > 0 ? "（经 \(prevFailures) 次失败后恢复）" : ""
            lastRecovery = "\(reason) → 已重新激活\(retryNote)（引擎在跑：\(AudioManager.shared.isEngineRunning)）"
            print("[CCAudioSessionPolicy] \(lastRecovery)")
            log("自愈：\(lastRecovery)")
            // 激活恢复后同步外围音频状态（路由首选入、NowPlaying、耳机模式、后台挂麦）
            Self.followOutputForInput(session, why: "自愈(\(reason))")
            #if os(iOS)
                if forceSyncPeripherals || prevFailures > 0 || transitionState.phase.isSwitching || transitionState.phase.isFailed(for: voiceMode) {
                    CCNowPlaying.shared.setSystemControls(isExclusiveActive)
                    CCBackgroundMic.shared.exclusiveChanged(isExclusiveActive)
                    CCExternalMic.shared.routeChanged()
                    CCHeadsetMute.shared.evaluate("音频自愈恢复(\(reason))")
                    if isExclusiveActive {
                        CCBackgroundMic.shared.retryIfNeeded(reason: "音频自愈恢复(\(reason))")
                    }
                }
            #endif
            // 接通切档状态机：若正处于切档中或此前超时标了失败，立刻标记会话已应用并核对推进为「已完成 ✓」。
            if transitionState.phase.isSwitching || transitionState.phase.isFailed(for: voiceMode) {
                transitionAppliedToken = transitionState.token
                if transitionState.phase.isSwitching {
                    evaluateTransitionReadiness()
                } else {
                    evaluateTransitionRecovery(reason: "音频自愈(\(reason))")
                }
            }
            return true
        } catch {
            observer.invalidateActive()
            let nsErr = error as NSError
            if suppressYieldOnFailure {
                log("自愈（\(reason)）激活失败（暂不退回让出，等待重试）：\(error)")
                return false
            }
            scheduleRecoveryRetry(reason: reason, errorText: "\(error)", errorCode: nsErr.code)
            return false
        }
    }

    #if os(iOS)
        private final class CallObserverRelay: NSObject, CXCallObserverDelegate, @unchecked Sendable {
            private let onChange: @Sendable (Bool, Int, Bool) -> Void

            init(onChange: @escaping @Sendable (Bool, Int, Bool) -> Void) {
                self.onChange = onChange
                super.init()
            }

            nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
                let calls = callObserver.calls
                let hasActive = calls.contains { !$0.hasEnded }
                onChange(hasActive, calls.count, call.hasEnded)
            }
        }
    #endif

    // MARK: - 观察者

    /// 引擎每次开/关都会带着「现在在不在放音、在不在录音」调进来。
    ///
    /// ⚠️ **每个方法都必须把调用传给 `next`**，否则后面的 mixer 收不到，
    /// 音频直接没了。协议默认实现会转发，我们重写的这两个要自己转。
    private final class Observer: AudioEngineObserver, @unchecked Sendable {
        var next: (any AudioEngineObserver)?
        /// `(文案, 在不在录音, 是不是让出状态, 这次算出来的配置)`
        ///
        /// ⚠️ **`released` 必须是独立的一位，不能用「config 是 nil」去推** ——
        /// 配置失败那条路 config 也是 nil，但那不是让出状态，
        /// 那种时候恰恰需要自愈去救。两件事挤在一个信号里迟早混。
        var onApply: ((String, Bool, Bool, AudioSessionConfiguration?) -> Void)?
        /// 配置 / `setActive(true)` 失败时通知外层安排退避重试。
        var onApplyFailure: ((String) -> Void)?

        func engineWillEnable(_ engine: AVAudioEngine,
                              isPlayoutEnabled: Bool,
                              isRecordingEnabled: Bool) -> Int
        {
            apply(isPlayoutEnabled: isPlayoutEnabled, isRecordingEnabled: isRecordingEnabled)
            return next?.engineWillEnable(engine,
                                          isPlayoutEnabled: isPlayoutEnabled,
                                          isRecordingEnabled: isRecordingEnabled) ?? 0
        }

        func engineWillStart(_ engine: AVAudioEngine,
                             isPlayoutEnabled: Bool,
                             isRecordingEnabled: Bool) -> Int
        {
            // 静音模式 .restart 下，开/关麦是「引擎重启」而不是「引擎开关」，
            // 有些路径只走到 willStart。两处都配一次，`apply` 自己会去重。
            apply(isPlayoutEnabled: isPlayoutEnabled, isRecordingEnabled: isRecordingEnabled)
            return next?.engineWillStart(engine,
                                         isPlayoutEnabled: isPlayoutEnabled,
                                         isRecordingEnabled: isRecordingEnabled) ?? 0
        }

        func engineDidDisable(_ engine: AVAudioEngine,
                              isPlayoutEnabled: Bool,
                              isRecordingEnabled: Bool) -> Int
        {
            // 先让下游收拾完自己的东西，再去停 session —— 反过来的话
            // mixer 还在往一个已经失效的 session 上写。
            let result = next?.engineDidDisable(engine,
                                                isPlayoutEnabled: isPlayoutEnabled,
                                                isRecordingEnabled: isRecordingEnabled) ?? 0
            apply(isPlayoutEnabled: isPlayoutEnabled, isRecordingEnabled: isRecordingEnabled)
            return result
        }

        // MARK: -

        private var lastKey: String?
        /// 引擎最近一次报上来的放音 / 录音状态。切耳机模式时要按它原样重算一遍。
        private var last: (playout: Bool, recording: Bool)?
        /// 耳机控制模式。从主线程写、从音频线程读 —— 跟 `apply` 共用一把锁。
        private var headsetControl = true
        /// 正在录一段按住说话（`CCVoiceNote`）。为真时就算引擎没在录，也要能录的类别。
        private var voiceNote = false
        /// App 在前台（只用于日志；会话不跟前后台变）。
        private var foreground = false
        /// 最近一次 setActive(true) 用的配置。同一套已经激活着就不再碰会话。释放时清空。
        private var activeKey: String?
        /// 会话挂起态（闲置休眠 或 挂断全部）：引擎闲着时交还会话，不常驻。
        private var sessionSuspended = false
        private var suspendLabel = "闲置休眠"
        /// 已让给其他 App（如微信输入法 / 来电）：为真时引擎回调绝不触发 setCategory / setActive(true)。
        private var yielded = false
        /// 插着外接麦（`CCExternalMic`）：独占时用 `voiceNoteExternalMic`（不带 HFP）。
        private var externalMic = false

        private let lock = NSLock()

        func engineFlags() -> (playout: Bool, recording: Bool)? {
            lock.lock()
            defer { lock.unlock() }
            return last
        }

        /// 切模式：记下新值，并且**如果正在放音就立刻重设类别**（清掉去重键再算一遍）。
        /// 按住说话开始 / 结束。跟 `setHeadsetControl` 同一个做法：记下、清去重键、按引擎
        /// 最近一次的状态立刻重算。引擎还没报过状态时按「两边都不要」算 ——
        /// 开始时于是会激活一个能录的会话，结束时把它释放掉。
        func setVoiceNote(_ on: Bool) {
            lock.lock()
            voiceNote = on
            lastKey = nil
            let state = last ?? (playout: false, recording: false)
            lock.unlock()
            apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        /// 只记日志：前后台切换时会话 / 路由是什么样（会话本身不跟前后台变）。
        func setForeground(_ on: Bool) {
            lock.lock()
            foreground = on
            lock.unlock()
            let s = AVAudioSession.sharedInstance()
            let outs = s.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
            let ins = s.currentRoute.inputs.map(\.portType.rawValue).joined(separator: ",")
            CCPTTTrace.mark("\(on ? "回前台" : "进后台")：会话 \(s.category.rawValue)/\(s.mode.rawValue) 出=\(outs) 入=\(ins) 采样率=\(Int(s.sampleRate))")
        }

        /// 自愈刚按这套配置激活过：记下来，引擎下一次报状态时不用再重设。
        func markActive(_ config: AudioSessionConfiguration?) {
            guard let config else { return }
            lock.lock()
            activeKey = "\(config.category.rawValue)|\(config.mode.rawValue)|\(config.categoryOptions.rawValue)"
            lock.unlock()
        }

        /// 会话被系统停掉（打断）之后调：忘掉「已经按某套配置激活着」，下次 apply 重新激活。
        func invalidateActive() {
            lock.lock()
            activeKey = nil
            lastKey = nil
            lock.unlock()
        }

        /// 进 / 出「已让出」态：让出期间屏蔽引擎回调的自动 setActive(true)，防止抢回其他 App 焦点。
        func setYielded(_ on: Bool) {
            lock.lock()
            yielded = on
            activeKey = nil
            lastKey = nil
            lock.unlock()
        }

        /// 进 / 出挂起态（闲置休眠 或 挂断全部）。
        /// `forceIfEngineStopped`：挂断全部后若引擎已停但 `last` 还留着旧的 `playout=true`，按 `(false, false)` 立刻交还。
        func setSessionSuspended(_ on: Bool, label: String, forceIfEngineStopped: Bool = false) {
            lock.lock()
            sessionSuspended = on
            suspendLabel = label
            lastKey = nil
            if !on { activeKey = nil }    // 交还过了：醒来必须重新 setActive(true)，别被「已激活」挡住
            let state: (playout: Bool, recording: Bool) = (on && forceIfEngineStopped)
                ? (playout: false, recording: false)
                : (last ?? (playout: false, recording: false))
            lock.unlock()
            apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        /// 外接麦插 / 拔（见外层 `setExternalMic`）。做法同 `setHeadsetControl`。
        func setExternalMic(_ on: Bool) {
            lock.lock()
            guard externalMic != on else { lock.unlock(); return }
            externalMic = on
            lastKey = nil
            let state = last ?? (playout: false, recording: false)
            lock.unlock()
            apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        @discardableResult
        func setHeadsetControl(_ on: Bool) -> (ok: Bool, errorText: String?) {
            lock.lock()
            headsetControl = on
            lastKey = nil
            // 引擎还没报过状态也要立刻算一遍：开着时会话要常驻（按住说话零切换），
            // 不能等到 bot 第一次开口。关着且引擎闲着，这一遍就是释放。
            let state = last ?? (playout: false, recording: false)
            lock.unlock()
            return apply(isPlayoutEnabled: state.playout, isRecordingEnabled: state.recording)
        }

        @discardableResult
        private func apply(isPlayoutEnabled: Bool, isRecordingEnabled: Bool) -> (ok: Bool, errorText: String?) {
            lock.lock()
            defer { lock.unlock() }
            last = (isPlayoutEnabled, isRecordingEnabled)
            // 去重键带上模式：同一个放音状态、模式变了，也要重设。
            // 前后台**不进**去重键：会话只跟「耳机控制」开关绑定，不跟前后台绑定（Chris 12-07 18:40）。
            let key = "\(isPlayoutEnabled)-\(isRecordingEnabled)-\(headsetControl)-\(voiceNote)-\(sessionSuspended)-\(yielded)-\(externalMic)"
            guard key != lastKey else { return (true, nil) }   // 同一个状态别反复 setCategory
            lastKey = key

            // 已让给其他 App：除非用户主动按住说话（voiceNote），否则绝不自动 setCategory / setActive 抢焦点。
            if yielded, !voiceNote {
                report("让出期间拦截激活尝试：来源=LiveKit引擎回调(playout=\(isPlayoutEnabled) rec=\(isRecordingEnabled)) → 已拦下", capturing: false, released: true)
                return (true, nil)
            }

            let session = AVAudioSession.sharedInstance()

            // 挂断全部 / 闲置休眠：引擎闲着就交还会话（`.notifyOthersOnDeactivation`），把音频还给别的 App。
            // 引擎还在放 / 录（房间还没断干净）就等 `engineDidDisable` 带着「都不要」再进来，或由兜底重试触发。
            if sessionSuspended, !isPlayoutEnabled, !isRecordingEnabled, !voiceNote {
                do {
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                    activeKey = nil
                    report("\(suspendLabel) → 交还音频会话（setActive false）", capturing: false, released: true)
                    return (true, nil)
                } catch {
                    // 多半是还有 I/O 在跑（别的播放器或 WebRTC 还没停净）。清去重键以便下一次回调或兜底重试再交还。
                    lastKey = nil
                    report("⚠️ \(suspendLabel)：交还音频会话失败 \(error.localizedDescription)", capturing: false, released: true)
                    return (false, "\(error)")
                }
            }

            // 2026-12-07 19:06 Chris 拍板：两种模式**都常驻**一个可录的 playAndRecord 会话，引擎闲着也不释放；
            // 进后台 / 锁屏 / 回前台都不碰会话，只在「独占音频」开关切换那一刻换一次配置。
            // 麦克风平时不采集（类别是 playAndRecord 不等于输入在跑，橙点只在 record() 后亮）。
            //   开（独占）：voiceNoteResident —— 不混音，占 Now Playing / 耳机按键
            //   关（共享）：voiceNoteTransient —— 带 mixWithOthers，不抢别的 App 的音频、不占 Now Playing
            // 按住说话按下两种模式都只剩 record()。（原来「关」时放掉会话、按下才切，setCategory 要 4 秒。）
            // 麦克风常开（连语音助手）时用 SDK 的通话配置；其余情况按「独占音频」开关二选一。
            let config: AudioSessionConfiguration = isRecordingEnabled
                ? (AudioManager.shared.audioSession.isSpeakerOutputPreferred
                    ? .playAndRecordSpeaker : .playAndRecordReceiver)
                : (CCPowerTest.current.noVP && !voiceNote) ? AudioSessionConfiguration.playback
                : CCAudioSessionPolicy.residentConfig(exclusive: headsetControl, externalMic: externalMic)

            do {
                // 类别 / 模式 / 选项都没变就不再 setCategory —— 运行中的引擎被重设一次类别
                // 就要重配路由（按住说话「按下 3 秒才变绿」的嫌疑之一）。
                // ⚠️ 只比类别和模式，**不比选项**：系统读回来的 categoryOptions 会被规整
                // （比如当前路由不支持时去掉 bluetoothHighQualityRecording），跟我们设的对不上，
                // 原来每次都判成「变了」而重设一遍类别 —— 回前台那次没人按也跑起来、
                // 耗时 2.85 s 的 setCategory 很可能就是这个。我们设过什么记在 activeKey 里。
                let same = session.category == config.category && session.mode == config.mode
                // 已经按这套配置激活过了（预热常驻时按下 / 松手都走到这里）：什么都不碰。
                // Chris 16:30：「按下时不要切换任何东西」。
                let cfgKey = "\(config.category.rawValue)|\(config.mode.rawValue)|\(config.categoryOptions.rawValue)"
                if same, activeKey == cfgKey {
                    report("\(isRecordingEnabled ? "录音中" : voiceNote ? "按住说话录一段" : "只放音")（会话已就绪，不切）",
                           capturing: isRecordingEnabled, released: false, config: config)
                    return (true, nil)
                }
                // 我们这次要的跟上次设的不一样（比如切「独占音频」只差一个混音选项），或者类别 / 模式被
                // 别人改了，才 setCategory。
                if !same || activeKey != cfgKey {
                    CCPTTTrace.mark("setCategory 开始 → \(config.category.rawValue)/\(config.mode.rawValue)（当前 \(session.category.rawValue)/\(session.mode.rawValue)，\(Thread.isMainThread ? "⚠️ 主线程" : "后台线程")，放音=\(isPlayoutEnabled) 录音=\(isRecordingEnabled)）")
                    try session.setCategory(config.category,
                                            mode: config.mode,
                                            options: config.categoryOptions)
                    CCPTTTrace.mark("setCategory 返回")
                }
                // WebRTC 想要 20 ms 的 IO 缓冲。SDK 自己管类别时也会设这一句，
                // 我们接管了就得跟着设 —— 不设的话某些机器会协商出更大的缓冲，
                // 报 kAudioUnitErr_TooManyFramesToProcess (-10874)。
                try session.setPreferredIOBufferDuration(0.02)
                CCPTTTrace.mark("setActive(true) 开始")
                try session.setActive(true)
                CCPTTTrace.mark("setActive(true) 返回")
                activeKey = cfgKey
                if config.category == .playAndRecord {
                    // 录音期间 iOS 默认压掉触感和系统声音 —— 按住说话变绿那一下就会不震。
                    try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
                }
                if config === CCAudioSessionPolicy.voiceNoteResident || config === CCAudioSessionPolicy.voiceNoteTransient
                    || config === CCAudioSessionPolicy.voiceNoteExternalMic
                {
                    CCAudioSessionPolicy.followOutputForInput(session, why: "会话配好")
                }
                report("\(isRecordingEnabled ? "录音中" : voiceNote ? "按住说话录一段" : "只放音") → \(config.category.rawValue)",
                       capturing: isRecordingEnabled, released: false, config: config)
                return (true, nil)
            } catch {
                // 配置失败：必须清去重键与激活态，否则后续同状态 apply 会被静默吞掉；并通知外层走指数退避重试。
                lastKey = nil
                activeKey = nil
                report("配置失败: \(error)", capturing: false)
                onApplyFailure?("\(error)")
                return (false, "\(error)")
            }
        }

        private func report(_ text: String, capturing: Bool,
                            released: Bool = false,
                            config: AudioSessionConfiguration? = nil) {
            print("[CCAudioSessionPolicy] \(text)")
            onApply?(text, capturing, released, config)
        }
    }
}
#endif
