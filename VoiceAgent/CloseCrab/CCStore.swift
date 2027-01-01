import Foundation
import Security

/// 配置的真身：普通设置进 UserDefaults，共享密钥进 Keychain。
///
/// 故意**不是** ObservableObject。token source 在后台任务里读它，
/// 而 ObservableObject 天然想待在主 actor 上 —— 在 Swift 6 的严格并发下
/// 把它塞进跨 actor 的闭包只会换来一串告警。这里退成一个无状态的静态门面，
/// 读写都直接落磁盘；UI 那层由 `CloseCrabConfig` 包一层做通知，
/// 两边看到的是同一份东西，不存在「界面改了但连接还用老值」。
///
/// `nonisolated` 是必须的：工程开了 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`，
/// 不标注的类型会被隐式推成 `@MainActor`，上面那段「退成静态门面」的打算就落空了 ——
/// `CloseCrabTokenSource.fetch` 是协议要求的 nonisolated async，从那里读会直接编译失败。
/// 这里没有共享可变状态（读写都直接落 UserDefaults / Keychain，两者本身线程安全），
/// 所以脱离 actor 是安全的。
nonisolated enum CCStore {
    /// 原生入口。**不是**网页版那个地址 —— 网页版走 `https://live.higcp.com`，
    /// 整站在 IAP 后面，靠浏览器的登录 cookie 过关，原生 app 没有那张 cookie。
    /// `/native/*` 在负载均衡上挂到不走 IAP 的后端，鉴权换成 HMAC 签名
    /// （见 `CCEndpoint.signedHeaders`），所以这条路必须配共享密钥才能用。
    static let defaultBaseURL = "https://live.higcp.com/native"

    /// 冷启动、还没拉到服务端名单时先垫着的一份。真理在后端的 `ALLOWED_ROOMS`，
    /// 每次 `/api/rooms` 拉成功都会整份覆盖掉这里（见 `CCRoomDirectory`）。
    static let defaultRooms = "bunny,jarvis,hulk,tommy,xiaoaitongxue,tianmaojingling"

    private enum Key {
        static let baseURL = "cc.baseURL"
        static let signalURL = "cc.signalURL"
        static let rooms = "cc.rooms"
        static let room = "cc.room"
        static let onlineRooms = "cc.onlineRooms"
        static let mutedRooms = "cc.mutedRooms"
        static let headsetControl = "cc.audio.headsetControl"
        static let handsFreeMode1 = "cc.audio.handsFreeMode1"
        static let voiceMode = "cc.audio.voiceMode"
        static let headGestureNod = "cc.headGesture.nod"
        static let headGestureShake = "cc.headGesture.shake"
        static let headGestureWobble = "cc.headGesture.wobble"
        static let headGestureCircle = "cc.headGesture.circle"
        static let externalMicPriorExclusive = "cc.audio.externalMicPriorExclusive"
        static let voiceProcessing = "cc.voiceProcessing"
        static let backdrop = "cc.backdrop"
        static let appearance = "cc.appearance"
        /// **存的是「关掉了吗」，不是「开着吗」** —— 见 `CCStore.haptics` 的注释。
        static let hapticsOff = "cc.haptics.off"
        /// 活脸皮肤，每个房间一条：`cc.face.skin.<房间名>`。没有这条＝这个房间不用活脸。
        static let faceSkinPrefix = "cc.face.skin."
        static func faceSkin(room: String) -> String { faceSkinPrefix + room }
        /// **存的是「关掉了吗」** —— 跟 `hapticsOff` 同一个理由（默认开）。
        static let faceChimeOff = "cc.face.chimeOff"
        /// 后台闲置多少分钟休眠（`CCIdleSleepPolicy.Choice` 的 rawValue，0 ＝ 永不）。没存过 ＝ 默认 30。
        static let idleSleepMinutes = "cc.idleSleep.minutes"
        /// 头部手势是否切到单次模式（**存的是「关掉双次了吗」**，默认开双次模式）。
        static let headGestureSingleMode = "cc.headGesture.singleMode"
        /// 是否关闭聊天窗口里的头部动作本地 DEBUG 气泡（**存的是「关掉了吗」**，默认开）。
        static let headGestureDebugBubbleOff = "cc.headGesture.debugBubble.off"
        /// 运动采集模式开关（默认关，50Hz 原始运动数据采集）。
        static let motionCaptureMode = "cc.motionCapture.enabled"
        /// 强制走 TURN 中继（默认关，设为 true 时连 LiveKit 传 `iceTransportPolicy = .relay`）。
        static let forceRelay = "cc.rtc.forceRelay"
        /// 讲课画板布局（默认 `"media"` 仅图，`"split"` 分屏图加文字）。
        static let stageLayout = "cc.stage.layout"
        /// 按设备签发取票的设备 ID（非密钥，见 `docs/livekit-cross-end-contract.md` §5i）。
        static let deviceID = "cc.deviceID"
    }

    private static let keychainService = "com.higcp.closecrab.voice"
    private static let keychainAccount = "sharedSecret"
    private static let deviceSecretAccount = "deviceSecret"

    // MARK: - 普通设置

    /// 取 token 的服务端根地址，例如 `https://live.higcp.com`。
    static var baseURL: String {
        get { nonEmpty(UserDefaults.standard.string(forKey: Key.baseURL)) ?? defaultBaseURL }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.baseURL) }
    }

    /// 信令地址覆盖（可空）。
    ///
    /// 为什么要有这一项：服务端返回的 `serverUrl` 是给浏览器用的，它和页面同源、
    /// 一起躲在 IAP 后面。手机上进不去那个门，就需要换一个入口 —— 但这属于部署形态，
    /// 不该为了换个地址重新编译一次 app。留空＝听服务端的。
    static var signalURL: String {
        get { nonEmpty(UserDefaults.standard.string(forKey: Key.signalURL)) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: Key.signalURL) }
    }

    /// 逗号分隔的房间名。只是 `/api/rooms` 上次结果的本地缓存，不给人手编。
    static var roomsCSV: String {
        get { nonEmpty(UserDefaults.standard.string(forKey: Key.rooms)) ?? defaultRooms }
        set { UserDefaults.standard.set(newValue, forKey: Key.rooms) }
    }

    static var rooms: [String] {
        roomsCSV
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// 当前选中的房间。永远返回一个在列表里的值 —— 房间列表被改过之后，
    /// 上次选的那个可能已经不在了，这时候退回第一个，而不是让选择器空着。
    static var room: String {
        get {
            let saved = nonEmpty(UserDefaults.standard.string(forKey: Key.room))
            let base = saved.flatMap { rooms.contains($0) ? $0 : nil } ?? rooms.first ?? ""
            // 耗电对照测试（Debug 构建 + `-ccPowerTest YES`）：按 `-ccPowerRooms` 算，见 `CCPowerTest`
            if let spec = CCPowerTest.current.rooms {
                return CCPowerTest.resolve(spec: spec, all: rooms, savedActive: base).active
            }
            return base
        }
        set {
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue, forKey: Key.room)
        }
    }

    /// 勾选为「在线」的房间 —— 连着、听得见声音的那几个。
    ///
    /// **这跟 `room` 是两个轴，别合成一个。** `room` 是「话筒现在对着谁」，
    /// 同一时刻只有一个；`onlineRooms` 是「哪几个连着」，可以有好几个。
    /// Chris 09-14 的原话：通常就选俩，多了脑子受不了。
    ///
    /// 两条不变量，读写都强制一遍，**不靠调用方自觉**：
    /// 1. 只保留仍在服务端名单里的 —— bot 下架之后勾选还留着的话，
    ///    界面会显示一个连不上的房间，而错误要到连接那一刻才冒出来。
    /// 2. **当前说话的那个永远在线。** 对着一个没连上的 bot 说话是无意义状态，
    ///    与其在界面上防，不如让它在数据层就不可能出现。
    ///
    /// 输出顺序跟随 `rooms`（服务端名单顺序），不跟随勾选先后 ——
    /// 否则头像方块的位置会随着你勾来勾去乱跳，肌肉记忆全废。
    static var onlineRoomsCSV: String {
        get { nonEmpty(UserDefaults.standard.string(forKey: Key.onlineRooms)) ?? "" }
        set {
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue, forKey: Key.onlineRooms)
        }
    }

    /// 规则本身在 `CCRoomSelection` 里，这儿只负责存取。
    /// 分开是为了能测 —— 那个文件只依赖 Foundation，Linux 上 swiftc 能直接编译运行，
    /// 而这个文件碰 UserDefaults / Keychain，离开真机就跑不了。
    static var onlineRooms: [String] {
        get {
            let picked: [String]
            if let spec = CCPowerTest.current.rooms {
                // 耗电对照测试：勾选按 `-ccPowerRooms` 算，不读也不写持久化的那份；`none` 返回空（0 房间对照）
                if spec.trimmingCharacters(in: .whitespaces).lowercased() == "none" { return [] }
                picked = CCPowerTest.resolve(spec: spec, all: rooms, savedActive: room).online
            } else {
                picked = onlineRoomsCSV.split(separator: ",").map { String($0) }
            }
            return CCRoomSelection.normalize(all: rooms, picked: picked, active: room)
        }
        set {
            onlineRoomsCSV = CCRoomSelection
                .normalize(all: rooms, picked: newValue, active: room)
                .joined(separator: ",")
        }
    }

    /// 哪几个房间被我静音了（听不见它说话）。逗号分隔，跟 `onlineRooms` 同款。
    ///
    /// **只存不校验**：静音一个当前没在线的房间是合法的 —— 你可能先静音、
    /// 再取消勾选、过几天又勾回来，那时候它该还是静音的。
    static var mutedRooms: Set<String> {
        get {
            if let spec = CCPowerTest.current.mute {
                return CCPowerTest.resolveMute(spec: spec, all: rooms)
            }
            return Set((nonEmpty(UserDefaults.standard.string(forKey: Key.mutedRooms)) ?? "")
                .split(separator: ",").map(String.init))
        }
        set {
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue.sorted().joined(separator: ","),
                                      forKey: Key.mutedRooms)
        }
    }

    static func setMuted(_ muted: Bool, room name: String) {
        var set = mutedRooms
        if muted { set.insert(name) } else { set.remove(name) }
        mutedRooms = set
    }

    /// 勾 / 取消勾。当前房间取消不掉的规则也在 `CCRoomSelection` 里。
    /// 返回 false ＝ 勾掉的是最后一个在线房间，名单没改，调用方当「全部挂断」。
    @discardableResult
    static func toggleOnline(_ name: String) -> Bool {
        guard let r = CCRoomSelection.toggleFree(name, in: onlineRooms, all: rooms, active: room) else {
            return false
        }
        if r.active != room { room = r.active }   // 先挪话筒，再写名单（名单按新的当前房间校）
        onlineRooms = r.picked
        return true
    }

    // MARK: - 语音处理

    /// 麦克风的回声消除 / 降噪 / 自动增益由谁来做。
    ///
    /// **默认 `.software`（WebRTC 自己那套），不是 SDK 默认的 `.automatic`。**
    /// `.automatic` 会优先用 Apple 的系统语音处理，而我们这个场景里
    /// bot 的声音从扬声器出来又被麦克风收回去，实测软件这套消得更干净。
    ///
    /// 这是**全局**设置，不跟房间走 —— 它描述的是「这台设备的麦克风怎么处理声音」，
    /// 跟你在跟谁说话没关系。所以入口在设置页的齿轮里，不在通话界面上。
    static var voiceProcessing: VoiceProcessingMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Key.voiceProcessing),
                  let mode = VoiceProcessingMode(rawValue: raw)
            else { return .software }
            return mode
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.voiceProcessing) }
    }

    /// 一次性迁移（2026-12-27 17:08）：旧「独占音频」/「无手模式一」→ 三档「默认模式 / 语音常开 / 头部控制」+ 四个独立手势勾选。
    /// 在首次读取三档或手势勾选前自动执行且只执行一次。
    private static let voiceModeMigrationOnce: Void = {
        let defaults = UserDefaults.standard
        let res = CCAudioRecoveryRules.VoiceModeMigration.migrate(
            savedModeRaw: defaults.string(forKey: Key.voiceMode),
            legacyExclusive: defaults.object(forKey: Key.headsetControl) as? Bool,
            legacyHandsFree1: defaults.object(forKey: Key.handsFreeMode1) as? Bool,
            savedNod: defaults.object(forKey: Key.headGestureNod) as? Bool,
            savedShake: defaults.object(forKey: Key.headGestureShake) as? Bool,
            savedWobble: defaults.object(forKey: Key.headGestureWobble) as? Bool,
            savedCircle: defaults.object(forKey: Key.headGestureCircle) as? Bool
        )
        if res.didMigrate, !CCPowerTest.current.freezesSettings {
            defaults.set(res.mode.rawValue, forKey: Key.voiceMode)
            defaults.set(res.nodEnabled, forKey: Key.headGestureNod)
            defaults.set(res.shakeEnabled, forKey: Key.headGestureShake)
            defaults.set(res.wobbleEnabled, forKey: Key.headGestureWobble)
            defaults.set(res.circleEnabled, forKey: Key.headGestureCircle)
            defaults.set(res.mode.keepsVoiceAlwaysOn, forKey: Key.headsetControl)
            defaults.set(res.mode.enablesHeadControl, forKey: Key.handsFreeMode1)
        }
    }()

    /// 三档语音模式：默认模式 / 语音常开 / 头部控制（默认 `.defaultMode`，老用户按原开关一次性迁移）。
    static var voiceMode: CCVoiceMode {
        get {
            _ = voiceModeMigrationOnce
            if let ov = CCPowerTest.current.headsetControl {
                return ov ? .voiceAlwaysOn : .defaultMode
            }
            if let raw = UserDefaults.standard.string(forKey: Key.voiceMode),
               let mode = CCVoiceMode(rawValue: raw) {
                return mode
            }
            return CCAudioRecoveryRules.VoiceModeMigration.defaultMode
        }
        set {
            _ = voiceModeMigrationOnce
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.voiceMode)
            UserDefaults.standard.set(newValue.keepsVoiceAlwaysOn, forKey: Key.headsetControl)
            UserDefaults.standard.set(newValue.enablesHeadControl, forKey: Key.handsFreeMode1)
        }
    }

    /// 兼容访问：当前档位是否启用了语音常开（`语音常开` 或 `头部控制`）。
    static var headsetControl: Bool {
        get { voiceMode.keepsVoiceAlwaysOn }
        set {
            voiceMode = CCAudioRecoveryRules.VoiceModeMigration.applyExternalMicAuto(
                current: voiceMode,
                setExclusive: newValue
            )
        }
    }

    /// 「头部控制」档下的四个独立手势勾选（全部默认开，各自单独持久化）。
    static var headGestureNod: Bool {
        get {
            _ = voiceModeMigrationOnce
            return UserDefaults.standard.object(forKey: Key.headGestureNod) as? Bool
                ?? CCAudioRecoveryRules.VoiceModeMigration.defaultGestureEnabled
        }
        set {
            _ = voiceModeMigrationOnce
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue, forKey: Key.headGestureNod)
        }
    }

    static var headGestureShake: Bool {
        get {
            _ = voiceModeMigrationOnce
            return UserDefaults.standard.object(forKey: Key.headGestureShake) as? Bool
                ?? CCAudioRecoveryRules.VoiceModeMigration.defaultGestureEnabled
        }
        set {
            _ = voiceModeMigrationOnce
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue, forKey: Key.headGestureShake)
        }
    }

    static var headGestureWobble: Bool {
        get {
            _ = voiceModeMigrationOnce
            return UserDefaults.standard.object(forKey: Key.headGestureWobble) as? Bool
                ?? CCAudioRecoveryRules.VoiceModeMigration.defaultGestureEnabled
        }
        set {
            _ = voiceModeMigrationOnce
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue, forKey: Key.headGestureWobble)
        }
    }

    static var headGestureCircle: Bool {
        get {
            _ = voiceModeMigrationOnce
            return UserDefaults.standard.object(forKey: Key.headGestureCircle) as? Bool
                ?? CCAudioRecoveryRules.VoiceModeMigration.defaultGestureEnabled
        }
        set {
            _ = voiceModeMigrationOnce
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue, forKey: Key.headGestureCircle)
        }
    }

    /// 外接麦模式进之前「独占音频」是开是关（`CCExternalMicRules.Mode.priorExclusive`），拔掉时恢复成它。
    /// nil ＝ 不用恢复。存下来是为了插着外接麦时 App 被杀、下次启动（不管还插不插着）照样知道该回到哪。
    static var externalMicPriorExclusive: Bool? {
        get { UserDefaults.standard.object(forKey: Key.externalMicPriorExclusive) as? Bool }
        set {
            if let v = newValue { UserDefaults.standard.set(v, forKey: Key.externalMicPriorExclusive) }
            else { UserDefaults.standard.removeObject(forKey: Key.externalMicPriorExclusive) }
        }
    }

    // MARK: - 外观

    /// 背景用哪张图。默认 `.auto`（跟着时钟走四段天色）。
    ///
    /// 存 rawValue 字符串而不是下标：加一张图、调一次顺序都不会让老用户
    /// 存的值指到别的地方去。读不出来就退回默认，不崩。
    static var backdrop: CCBackdropChoice {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Key.backdrop),
                  let value = CCBackdropChoice(rawValue: raw)
            else { return .auto }
            return value
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.backdrop) }
    }

    /// 深浅色。默认跟随系统。
    static var appearance: CCAppearance {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Key.appearance),
                  let value = CCAppearance(rawValue: raw)
            else { return .system }
            return value
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.appearance) }
    }

    /// 手势要不要震动。**默认开。**
    ///
    /// `UserDefaults.bool` 在没存过时返回 `false`，所以不能直接读 ——
    /// 那样默认值就成了「关」。存一个反过来的键（"关掉了吗"）是最省事的写法：
    /// 没存过 ＝ 没关过 ＝ 开着。
    static var haptics: Bool {
        get { !UserDefaults.standard.bool(forKey: Key.hapticsOff) }
        set { UserDefaults.standard.set(!newValue, forKey: Key.hapticsOff) }
    }

    // MARK: - 活脸

    /// 这个房间选了哪套活脸皮肤。nil ＝ 没选（方块还是 emoji / 照片 / 首字母）。
    ///
    /// **默认不开**：Chris 2026-10-05 的决定是「做成图标的一个选项，默认不改现有图标」。
    /// 按房间各存一份 —— 每个 bot 可以穿不同的皮肤。
    static func faceSkin(room: String) -> CCFaceSkin? {
        CCFaceSkin.parse(UserDefaults.standard.string(forKey: Key.faceSkin(room: room)))
    }

    /// 传 nil ＝ 关掉活脸。**关掉要删键，不能存空串** —— 空串读回来也是 nil，
    /// 但留着一堆空键，`allFaceSkins()` 每次启动都要白扫它们。
    static func setFaceSkin(_ skin: CCFaceSkin?, room: String) {
        if let skin {
            UserDefaults.standard.set(skin.rawValue, forKey: Key.faceSkin(room: room))
        } else {
            UserDefaults.standard.removeObject(forKey: Key.faceSkin(room: room))
        }
    }

    /// 全部房间的皮肤，启动时 `CCRoomIcons` 读一次。
    ///
    /// 按前缀扫 UserDefaults，**不按当前房间名单逐个读** —— 名单是服务端下发的，
    /// 冷启动时还是上次的缓存；一个这次没在名单里、下次又回来的房间，皮肤不该丢。
    static func allFaceSkins() -> [String: CCFaceSkin] {
        var out: [String: CCFaceSkin] = [:]
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where k.hasPrefix(Key.faceSkinPrefix) {
            if let skin = CCFaceSkin.parse(v as? String) {
                out[String(k.dropFirst(Key.faceSkinPrefix.count))] = skin
            }
        }
        return out
    }

    /// bot「等你回话」「刚干完」时叮一声。**默认开**，没有设置页入口（Chris：开关有就行）。
    /// 后台闲置休眠时长（Chris 12-19，iOS 生效）。没存过 / 认不出 ⇒ 30 分钟。
    static var idleSleep: CCIdleSleepPolicy.Choice {
        get {
            if let m = CCPowerTest.current.idleMinutes { return CCIdleSleepPolicy.Choice.parse(m) }
            return CCIdleSleepPolicy.Choice.parse(UserDefaults.standard.object(forKey: Key.idleSleepMinutes) as? Int)
        }
        set {
            guard !CCPowerTest.current.freezesSettings else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.idleSleepMinutes)
        }
    }

    static var faceChime: Bool {
        get { !UserDefaults.standard.bool(forKey: Key.faceChimeOff) }
        set { UserDefaults.standard.set(!newValue, forKey: Key.faceChimeOff) }
    }

    /// AirPods 头部手势是否需连做两次才触发（默认开）。
    static var headGestureRequireDouble: Bool {
        get { !UserDefaults.standard.bool(forKey: Key.headGestureSingleMode) }
        set { UserDefaults.standard.set(!newValue, forKey: Key.headGestureSingleMode) }
    }

    /// 是否在聊天窗口显示头部动作本地 DEBUG 气泡（默认开；关闭不影响 `[CCHeadGesture]` 诊断日志）。
    static var headGestureDebugBubble: Bool {
        get { !UserDefaults.standard.bool(forKey: Key.headGestureDebugBubbleOff) }
        set { UserDefaults.standard.set(!newValue, forKey: Key.headGestureDebugBubbleOff) }
    }

    /// 运动采集模式开关（默认关；开启后 50Hz 采集原始传感器数据，关掉即停止省电）。
    static var motionCaptureMode: Bool {
        get { UserDefaults.standard.bool(forKey: Key.motionCaptureMode) }
        set { UserDefaults.standard.set(newValue, forKey: Key.motionCaptureMode) }
    }

    /// 调试开关：连 LiveKit 时是否强制 `iceTransportPolicy = .relay`（默认关，切换后重连生效）。
    static var forceRelay: Bool {
        get { UserDefaults.standard.bool(forKey: Key.forceRelay) }
        set { UserDefaults.standard.set(newValue, forKey: Key.forceRelay) }
    }

    /// 讲课画板布局（默认 `.media` 仅图；`.split` 分屏显示图与正文，无图段落始终整屏文字页）。
    static var stageLayout: CCStageLayout {
        get { CCStageLayout(rawValue: UserDefaults.standard.string(forKey: Key.stageLayout) ?? "") ?? .media }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Key.stageLayout) }
    }

    /// 耗电对照测试的 `cc.power` 探针（`-ccPowerReport YES`）：**持久化**的那几项原值，测前测后各读一次比对。
    /// 只读持久域 —— 参数域里的临时覆盖不算（`UserDefaults.standard` 读的是合并后的值，这里要的是磁盘上那份）。
    static func persistedSnapshot() -> String {
        let d = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        func v(_ k: String) -> String { d[k].map { "\($0)" } ?? "-" }
        return "online=\(v(Key.onlineRooms));room=\(v(Key.room));idle=\(v(Key.idleSleepMinutes));muted=\(v(Key.mutedRooms));voiceMode=\(v(Key.voiceMode));gestures=\(v(Key.headGestureNod)),\(v(Key.headGestureShake)),\(v(Key.headGestureWobble)),\(v(Key.headGestureCircle))"
    }

    // MARK: - 按设备密钥（Keychain，ThisDeviceOnly，不同步）

    private static let deviceSecretLock = NSLock()
    private nonisolated(unsafe) static var deviceSecretCache: String?
    private nonisolated(unsafe) static var deviceSecretSaveErrorStorage: String?

    static var deviceSecretSaveError: String? {
        deviceSecretLock.withLock { deviceSecretSaveErrorStorage }
    }

    /// 当前已配对的设备 ID（空串表示未配对，走旧共享密钥过渡路径）。
    static var deviceID: String {
        nonEmpty(UserDefaults.standard.string(forKey: Key.deviceID)) ?? ""
    }

    /// 只有 `deviceID` 非空时才读 Keychain，避免未配对设备触发额外钥匙串弹窗。
    static var deviceSecret: String {
        guard !deviceID.isEmpty else { return "" }
        return deviceSecretLock.withLock {
            if let cached = deviceSecretCache { return cached }
            let value = newestSecretAccount(base: deviceSecretAccount, nonSynchronizable: true)
                .flatMap { readSecret(account: $0, nonSynchronizable: true) } ?? ""
            deviceSecretCache = value
            return value
        }
    }

    static var deviceCredentials: (deviceID: String, secret: String)? {
        let id = deviceID
        guard !id.isEmpty else { return nil }
        let secret = deviceSecret
        guard !secret.isEmpty else { return nil }
        return (id, secret)
    }

    static var isDevicePaired: Bool {
        deviceCredentials != nil
    }

    /// 校验并保存设备配对信息。密钥落盘失败时不更新 `deviceID`，返回错误文案；成功返回 `nil`。
    @discardableResult
    static func saveDevicePairing(deviceID rawID: String, secret rawSecret: String) -> String? {
        switch CCDeviceAuthRules.validateManual(deviceID: rawID, secret: rawSecret) {
        case let .failure(err):
            return err.localizedDescription
        case let .success(pairing):
            return deviceSecretLock.withLock {
                deviceSecretSaveErrorStorage = nil
                let data = Data(pairing.secret.utf8)

                if let account = newestSecretAccount(base: deviceSecretAccount, nonSynchronizable: true) {
                    let status = SecItemUpdate(
                        secretQuery(account: account, nonSynchronizable: true) as CFDictionary,
                        [
                            kSecValueData as String: data,
                            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                        ] as CFDictionary
                    )
                    if status == errSecSuccess {
                        deviceSecretCache = pairing.secret
                        UserDefaults.standard.set(pairing.deviceID, forKey: Key.deviceID)
                        return nil
                    }
                }

                var account = deviceSecretAccount
                if !secretAccounts(base: deviceSecretAccount, nonSynchronizable: true).isEmpty {
                    SecItemDelete(secretQuery(account: deviceSecretAccount, nonSynchronizable: true) as CFDictionary)
                    if readSecret(account: deviceSecretAccount, nonSynchronizable: true) != nil {
                        account = "\(deviceSecretAccount).\(Int(Date().timeIntervalSince1970))"
                    }
                }
                var add = secretQuery(account: account, nonSynchronizable: true)
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                let status = SecItemAdd(add as CFDictionary, nil)
                if status != errSecSuccess {
                    let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
                    let msg = "设备密钥没存进 Keychain（\(reason)）。"
                    deviceSecretSaveErrorStorage = msg
                    return msg
                }
                deviceSecretCache = pairing.secret
                UserDefaults.standard.set(pairing.deviceID, forKey: Key.deviceID)
                return nil
            }
        }
    }

    static func clearDevicePairing() {
        deviceSecretLock.withLock {
            deviceSecretCache = ""
            deviceSecretSaveErrorStorage = nil
            UserDefaults.standard.removeObject(forKey: Key.deviceID)
            for account in secretAccounts(base: deviceSecretAccount, nonSynchronizable: true) {
                SecItemDelete(secretQuery(account: account, nonSynchronizable: true) as CFDictionary)
            }
        }
    }

    // MARK: - 共享密钥（Keychain）

    /// 这把密钥能换到任意白名单房间的 token，等于一把进所有助理房间的钥匙，
    /// 所以不放 UserDefaults（那是明文 plist，iTunes 备份里能直接看到）。
    /// `AfterFirstUnlock` 而不是 `WhenUnlocked`：锁屏状态下后台要能续 token。
    /// 读到之后**在内存里留一份**。
    ///
    /// ## 为什么非缓存不可
    ///
    /// `CCEndpoint.signedHeaders` 每发一个请求就读一次 —— 拉房间列表一次、
    /// 每个房间换 token 各一次。于是**每装一次新版本，macOS 要弹四次
    /// 「Always Allow」**（Chris 2026-09-21 实测四次）。
    ///
    /// 为什么重装就会重弹：Keychain 条目的授权是**绑在代码签名上**的，
    /// 而 Mac 版是 ad-hoc 签名（不能用企业证书签，签了 Santa 直接杀，
    /// 见那条记忆）。每次重编签名都不一样 → 系统认为是**另一个 app**
    /// 在读同一条密钥 → 重新问一遍。
    ///
    /// **缓存不解决「重装要点一次」，但把四次变成一次。**
    /// 这是纯赚的那一半：读一次和读四次没有任何安全差别。
    ///
    /// ⚠️ 缓存必须在 `set` 里同步更新 —— 不然用户在设置页改了密钥，
    /// 后续请求还在用旧的，表现是「改了密钥还是 401」。
    private nonisolated(unsafe) static var secretCache: String?

    /// 最近一次保存密钥的结果。nil＝成功或还没存过；非 nil 是给设置页显示的出错原因。
    ///
    /// 以前 `SecItemDelete` / `SecItemAdd` 的返回值一律不看：存失败了，新密钥只活在
    /// 内存缓存里，本次能用，重启后读回 Keychain 里的旧值 —— Chris 2026-12-12 在 Mac 上
    /// 撞到的就是这个（「新填的密钥只本次能用，一重启就换回原来那个」）。
    nonisolated(unsafe) static var sharedSecretSaveError: String?

    static var sharedSecret: String {
        get {
            if let secretCache { return secretCache }
            // 取最近改过的那条。正常只有一条；Mac 上旧条目删不掉时会多出带后缀的新条目（见 set）。
            guard let account = newestSecretAccount(),
                  let value = readSecret(account: account)
            else {
                // ⚠️ **取不到也要缓存空串。** 不缓存的话「没设过密钥」
                //    这种情况每次请求都会再去敲一次 Keychain ——
                //    而那正是最容易触发弹窗的路径（没有条目时系统也要查一遍）。
                secretCache = ""
                return ""
            }
            secretCache = value
            return value
        }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // 先更新缓存再落盘：这两步之间要是有人读，读到的必须是新值。
            secretCache = value
            sharedSecretSaveError = nil

            guard !value.isEmpty else {
                for account in secretAccounts() { SecItemDelete(secretQuery(account: account) as CFDictionary) }
                return
            }

            // 1) 先原地改最新那条。改不动再新加。
            //
            //    为什么 Mac 上会改不动：条目的访问控制绑在**写入它的那个 app 的代码签名**上，
            //    而 Mac 版是 ad-hoc 签名、每次重编都不一样。旧版写的条目，新版删不掉也改不了，
            //    原来的「先删再加」于是删失败、加的时候又撞上同名条目（errSecDuplicateItem），
            //    两步都静默失败。
            let data = Data(value.utf8)
            if let account = newestSecretAccount() {
                let status = SecItemUpdate(secretQuery(account: account) as CFDictionary,
                                           [kSecValueData as String: data] as CFDictionary)
                if status == errSecSuccess { return }
            }
            // 2) 新加一条。基础名被旧条目占着、删不掉时，换一个带时间戳后缀的账户名，
            //    读的时候按修改时间取最新的那条，旧条目就自然作废。
            var account = keychainAccount
            if !secretAccounts().isEmpty {
                SecItemDelete(secretQuery(account: keychainAccount) as CFDictionary)
                if readSecret(account: keychainAccount) != nil {
                    account = "\(keychainAccount).\(Int(Date().timeIntervalSince1970))"
                }
            }
            var add = secretQuery(account: account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let status = SecItemAdd(add as CFDictionary, nil)
            if status != errSecSuccess {
                let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
                sharedSecretSaveError = "密钥没存进 Keychain（\(reason)），重启 App 后会丢。"
            }
        }
    }

    private static func secretQuery(account: String, nonSynchronizable: Bool = false) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        if nonSynchronizable {
            q[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        }
        return q
    }

    private static func readSecret(account: String, nonSynchronizable: Bool = false) -> String? {
        var query = secretQuery(account: account, nonSynchronizable: nonSynchronizable)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 本服务下所有密钥条目（基础名和带后缀的）及修改时间。
    /// 只取属性不取数据 —— macOS 的文件钥匙串不支持一次取多条的数据。
    #if os(macOS)
        private static let localSecretFlagKey = "cc.localSecret.set"
        private static let localSecretAccount = "localSharedSecret"
        private nonisolated(unsafe) static var localSecretCache: String?
        nonisolated(unsafe) static var localSecretSaveError: String?

        /// 仅在用户主动粘贴过本机兜底密钥时为 true，避免正常读密钥文件时额外触发 Keychain 查询弹窗。
        static var hasLocalSecret: Bool {
            UserDefaults.standard.bool(forKey: localSecretFlagKey)
        }

        static var localSecret: String {
            get {
                if let localSecretCache { return localSecretCache }
                guard hasLocalSecret else {
                    localSecretCache = ""
                    return ""
                }
                let value = newestSecretAccount(base: localSecretAccount).flatMap { readSecret(account: $0) } ?? ""
                localSecretCache = value
                return value
            }
            set {
                let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                localSecretCache = value
                localSecretSaveError = nil
                guard !value.isEmpty else {
                    for account in secretAccounts(base: localSecretAccount) {
                        SecItemDelete(secretQuery(account: account) as CFDictionary)
                    }
                    UserDefaults.standard.removeObject(forKey: localSecretFlagKey)
                    return
                }
                UserDefaults.standard.set(true, forKey: localSecretFlagKey)
                let data = Data(value.utf8)
                if let account = newestSecretAccount(base: localSecretAccount),
                   SecItemUpdate(secretQuery(account: account) as CFDictionary,
                                 [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
                    return
                }
                var account = localSecretAccount
                if !secretAccounts(base: localSecretAccount).isEmpty {
                    SecItemDelete(secretQuery(account: localSecretAccount) as CFDictionary)
                    if readSecret(account: localSecretAccount) != nil {
                        account = "\(localSecretAccount).\(Int(Date().timeIntervalSince1970))"
                    }
                }
                var add = secretQuery(account: account)
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                let status = SecItemAdd(add as CFDictionary, nil)
                if status != errSecSuccess {
                    let reason = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
                    localSecretSaveError = "本机密钥没存进 Keychain（\(reason)），重启 App 后会丢。"
                }
            }
        }
    #endif

    private static func secretEntries(base: String = keychainAccount, nonSynchronizable: Bool = false) -> [(account: String, modified: Date)] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        if nonSynchronizable {
            query[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        }
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]]
        else { return [] }
        return list.compactMap { attrs in
            guard let account = attrs[kSecAttrAccount as String] as? String,
                  account == base || account.hasPrefix(base + ".")
            else { return nil }
            return (account, attrs[kSecAttrModificationDate as String] as? Date ?? .distantPast)
        }
    }

    private static func secretAccounts(base: String = keychainAccount, nonSynchronizable: Bool = false) -> [String] {
        secretEntries(base: base, nonSynchronizable: nonSynchronizable).map(\.account)
    }

    private static func newestSecretAccount(base: String = keychainAccount, nonSynchronizable: Bool = false) -> String? {
        secretEntries(base: base, nonSynchronizable: nonSynchronizable).max { $0.modified < $1.modified }?.account
    }

    // MARK: -

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}
