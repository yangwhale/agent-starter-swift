import Observation
import SwiftUI

/// `CCStore` 的界面外衣：只负责让 SwiftUI 知道「值变了」。
/// 真正的持久化全在 `CCStore`，这里一个字段都不自己攒着 ——
/// 否则设置页改完、后台的 token source 还读着旧值，那种不一致最难看出来。
@MainActor
@Observable
final class CloseCrabConfig {
    static let shared = CloseCrabConfig()

    struct PairFeedback: Equatable {
        let message: String
        let isError: Bool
    }

    var baseURL: String { didSet { CCStore.baseURL = baseURL } }
    var signalURL: String { didSet { CCStore.signalURL = signalURL } }
    var sharedSecret: String {
        didSet {
            guard !isLoadingSharedSecret else { return }
            CCStore.sharedSecret = sharedSecret
        }
    }
    @ObservationIgnored private var sharedSecretLoaded = false
    @ObservationIgnored private var isLoadingSharedSecret = false

    private(set) var deviceID: String
    private(set) var isDevicePaired: Bool
    var pendingPairFeedback: PairFeedback?
    /// 设备配对或解绑后通知 `CCRooms` 重置鉴权阻塞并重连线上房间（单订阅者，同 `onSelectionChanged`）。
    var onAuthChanged: (() -> Void)?
    /// 「勾了哪几个」或者「当前是谁」变了就叫一声。
    ///
    /// ⚠️ **这是替掉 `CCRooms` 原来那条 `config.objectWillChange` 订阅的。**
    /// 那条订阅有两个毛病：
    /// 1. 范围太大 —— 改个背景图、拨个震动开关，都会去跑一遍 `sync()`
    /// 2. `objectWillChange` 是在值**改变之前**发的，所以 sink 里读到的是旧值，
    ///    当年不得不 `Task` 跳一拍绕开（那段注释里写着「勾了没反应，
    ///    再随便点一下它才出现」）。
    ///
    /// 改成 `didSet` 回调，两个毛病一起没了：**只有真正相关的两个字段会叫，
    /// 而且叫的时候值已经是新的**，不用再跳那一拍。
    var onSelectionChanged: (() -> Void)?

    /// 话筒现在对着谁。改它会顺带把它拉进在线名单（见 `CCStore.onlineRooms` 的不变量 2）。
    var room: String { didSet { CCStore.room = room; syncOnline(); onSelectionChanged?() } }

    /// 哪几个房间连着、听得见。**跟 `room` 是两个轴**，说明见 `CCStore.onlineRooms`。
    ///
    /// 写进去的值会被 store 规范化（丢掉已下架的、补上当前房间），所以赋值之后
    /// 立刻回读对齐一次 —— 不然界面上的勾会跟真正生效的名单对不上，
    /// 而这种不一致**看不出来**：勾是亮的，房间却没连。
    var onlineRooms: [String] { didSet { CCStore.onlineRooms = onlineRooms; syncOnline(); onSelectionChanged?() } }

    /// 变了要通知谁 —— 由 `CCRooms` 认领，它再扇给全部槽位。
    ///
    /// ⚠️ **单个闭包 = 单个订阅者**，后注册的会覆盖先注册的。这里够用是因为
    /// 只有 CCRooms 一家认领；**别让第二处也来注册**，那会静默丢掉一个。
    var onVoiceProcessingChanged: ((VoiceProcessingMode) -> Void)?

    /// 麦克风语音处理的实现。**全局一份**，改了要应用到每个房间自己那条麦克风轨上。
    var voiceProcessing: VoiceProcessingMode {
        didSet {
            CCStore.voiceProcessing = voiceProcessing
            onVoiceProcessingChanged?(voiceProcessing)
        }
    }

    // MARK: - 外观
    //
    // 这几个都是纯显示偏好，跟连接无关，所以不像 `room` 那样要回读对齐 ——
    // 没有任何后台任务会去改它们。

    /// 背景图。见 `CCBackdrop`。
    var backdrop: CCBackdropChoice { didSet { CCStore.backdrop = backdrop } }

    /// 深浅色三档。见 `CCAppearance`。
    var appearance: CCAppearance { didSet { CCStore.appearance = appearance } }
    /// 手势震动。见 `CCHaptics`。
    var haptics: Bool { didSet { CCStore.haptics = haptics } }
    /// bot「等你回话」「刚干完」时叮一声。见 `CCFaceChime`。存储位早就有，2026-12-16 才上设置页。
    var faceChime: Bool { didSet { CCStore.faceChime = faceChime } }
    /// AirPods 头部手势低灵敏度（开=一去一回完整触发 minRev=2，默认开；关=高灵敏度 minRev=1，改后实时生效）。
    var headGestureRequireDouble: Bool {
        didSet {
            CCStore.headGestureRequireDouble = headGestureRequireDouble
            #if os(iOS)
                HeadGestureDetector.shared.setRequireDoubleGesture(headGestureRequireDouble)
            #endif
        }
    }
    /// 是否在聊天框写入头部动作本地 DEBUG 气泡（默认开，改后立即生效，不影响诊断日志）。
    var headGestureDebugBubble: Bool {
        didSet {
            CCStore.headGestureDebugBubble = headGestureDebugBubble
        }
    }
    /// 运动采集模式开关（默认关，仅 iOS；改后实时启停采集与上传）。
    var motionCaptureMode: Bool {
        didSet {
            CCStore.motionCaptureMode = motionCaptureMode
            #if os(iOS)
                CCMotionCapture.shared.setEnabled(motionCaptureMode)
            #endif
        }
    }
    /// 后台闲置多久休眠（`CCIdleSleep`，只在 iPhone / iPad 生效）。改了立刻按新时长重算。
    var idleSleep: CCIdleSleepPolicy.Choice {
        didSet {
            CCStore.idleSleep = idleSleep
            #if os(iOS)
                CCIdleSleep.shared.settingChanged()
            #endif
        }
    }
    /// 调试开关：强制走 TURN 中继（默认关，切换后需重连房间生效）。
    var forceRelay: Bool { didSet { CCStore.forceRelay = forceRelay } }

    private init() {
        baseURL = CCStore.baseURL
        signalURL = CCStore.signalURL
        let savedDeviceID = CCStore.deviceID
        let paired = !savedDeviceID.isEmpty && CCStore.isDevicePaired
        deviceID = savedDeviceID
        isDevicePaired = paired
        if paired {
            // 已配对时不在启动阶段读取旧共享密钥，避免 macOS ad-hoc 构建额外触发一次钥匙串授权。
            sharedSecret = ""
            sharedSecretLoaded = false
        } else {
            sharedSecret = CCStore.sharedSecret
            sharedSecretLoaded = true
        }
        room = CCStore.room
        onlineRooms = CCStore.onlineRooms
        voiceProcessing = CCStore.voiceProcessing
        backdrop = CCStore.backdrop
        appearance = CCStore.appearance
        haptics = CCStore.haptics
        faceChime = CCStore.faceChime
        headGestureRequireDouble = CCStore.headGestureRequireDouble
        headGestureDebugBubble = CCStore.headGestureDebugBubble
        motionCaptureMode = CCStore.motionCaptureMode
        idleSleep = CCStore.idleSleep
        forceRelay = CCStore.forceRelay
    }

    /// 把内存里的勾选拉回跟磁盘一致。递归只会发生一次：
    /// 第二趟 `normalized == onlineRooms`，不再赋值。
    private func syncOnline() {
        let normalized = CCStore.onlineRooms
        if normalized != onlineRooms { onlineRooms = normalized }
    }

    /// 勾 / 取消勾一个房间。
    ///
    /// 当前说话的那个**不许取消** —— 直接忽略，而不是弹个提示。
    /// 想让它下线，先把话筒切给别人，那才是用户真正的意图。
    /// 返回 false ＝ 勾掉的是最后一个（名单不变），调用方当「全部挂断」处理。
    @discardableResult
    func toggleOnline(_ name: String) -> Bool {
        let changed = CCStore.toggleOnline(name)
        // 勾掉当前那个时话筒会挪到别的房间：把 room 也对齐过来（它的 didSet 会顺带同步名单）。
        let r = CCStore.room
        if r != room { room = r }
        syncOnline()
        return changed
    }

    func loadSharedSecretIfNeeded() {
        guard !sharedSecretLoaded else { return }
        sharedSecretLoaded = true
        isLoadingSharedSecret = true
        sharedSecret = CCStore.sharedSecret
        isLoadingSharedSecret = false
    }

    /// 校验并落盘设备配对信息。成功返回 `nil` 并刷新名单与线上连接；失败返回错误文案。
    @discardableResult
    func pairDevice(deviceID rawID: String, secret rawSecret: String) -> String? {
        if let err = CCStore.saveDevicePairing(deviceID: rawID, secret: rawSecret) {
            return err
        }
        deviceID = CCStore.deviceID
        isDevicePaired = CCStore.isDevicePaired
        CCDiagLog.log("CCAuth", "已配对设备：device=\(deviceID)")
        onAuthChanged?()
        Task { await CCRoomDirectory.shared.refresh() }
        return nil
    }

    func applyPairLink(_ raw: String) -> PairFeedback {
        switch CCDeviceAuthRules.parsePairURL(raw) {
        case let .failure(err):
            return PairFeedback(message: err.localizedDescription, isError: true)
        case let .success(pairing):
            if let saveErr = pairDevice(deviceID: pairing.deviceID, secret: pairing.secret) {
                return PairFeedback(message: saveErr, isError: true)
            }
            return PairFeedback(message: "已配对设备 \(pairing.deviceID)", isError: false)
        }
    }

    func clearDevicePairing() {
        let prev = deviceID
        CCStore.clearDevicePairing()
        deviceID = ""
        isDevicePaired = false
        loadSharedSecretIfNeeded()
        CCDiagLog.log("CCAuth", "已取消设备配对（原 device=\(prev.isEmpty ? "-" : prev)）")
        onAuthChanged?()
        Task { await CCRoomDirectory.shared.refresh() }
    }

    /// 处理外部 `closecrab://pair?...` 链接。日志中绝不记录完整 URL 或密钥。
    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == CCDeviceAuthRules.urlScheme else { return false }
        switch CCDeviceAuthRules.parsePairURL(url) {
        case let .failure(err):
            CCDiagLog.log("CCAuth", "忽略无效配对链接：\(err.localizedDescription)")
            pendingPairFeedback = PairFeedback(message: err.localizedDescription, isError: true)
        case let .success(pairing):
            if let saveErr = pairDevice(deviceID: pairing.deviceID, secret: pairing.secret) {
                CCDiagLog.log("CCAuth", "配对链接落盘失败（device=\(pairing.deviceID)）：\(saveErr)")
                pendingPairFeedback = PairFeedback(message: saveErr, isError: true)
            } else {
                pendingPairFeedback = PairFeedback(message: "已配对设备 \(pairing.deviceID)", isError: false)
            }
        }
        return true
    }

    /// 拉到新名单之后更新本地缓存，顺带校一次当前选择。
    ///
    /// 名单本身由 `CCRoomDirectory` 持有并发布，这里只留一份逗号分隔的副本给冷启动垫底。
    /// 校准那一步不能省：上次选的 bot 可能已经从名单里去掉了，
    /// 不校的话选择器显示空白，要到点连接那一刻才拿到 400。
    func applyDirectory(names: [String]) {
        CCStore.roomsCSV = names.joined(separator: ",")
        let normalized = CCStore.room
        if normalized != room { room = normalized }
        // 勾选也要跟着校：名单里去掉的 bot，勾还留着的话界面会显示一个连不上的房间。
        syncOnline()
    }
}
