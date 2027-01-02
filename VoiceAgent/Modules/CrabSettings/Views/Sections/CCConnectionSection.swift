import SwiftUI
#if os(iOS)
    import UIKit
#endif

// MARK: - 连接

/// 首页「服务器与密钥」那一行右侧的状态。出了问题首页就看得见，不用写说明。
struct CCConnectionStatus: View {
    private var config: CloseCrabConfig { .shared }
    private var directory: CCRoomDirectory { .shared }

    var body: some View {
        if !config.isDevicePaired, config.sharedSecret.isEmpty {
            Text(verbatim: "未配对").foregroundStyle(.red)
        } else if directory.lastErrorRequiresRepairing {
            Text(verbatim: "请重新配对").foregroundStyle(.red)
        } else if directory.lastError != nil {
            Text(verbatim: "用的缓存").foregroundStyle(.orange)
        } else if directory.rooms.isEmpty {
            Text(verbatim: "还没拉到名单")
        } else {
            Text(verbatim: "\(directory.rooms.count) 个房间")
        }
    }
}

/// 服务器、密钥、信令、房间名单。iPhone / iPad 是二级页，Mac 是「连接」pane。
struct CCConnectionForm: View {
    @Bindable private var config = CloseCrabConfig.shared
    private var directory: CCRoomDirectory { .shared }
    @State private var secretInfo = false
    @State private var confirmUnpair = false
    @State private var showLegacySecret = false
    @State private var manualDeviceID = ""
    @State private var manualDeviceSecret = ""
    @State private var showManualPairing = false
    @State private var pairFeedback: CloseCrabConfig.PairFeedback?
    #if os(iOS)
        @State private var scannerPresented = false
        @State private var pendingScanAlert: CloseCrabConfig.PairFeedback?
        @State private var scanAlert: CloseCrabConfig.PairFeedback?
    #endif

    /// 哪个输入框在编辑。变了就把那一行滚到屏幕中间 —— 不靠 Form 自己躲键盘，
    /// 那条路被外面挂的东西一挡就失效（Chris 2026-12-16 18:28：信令地址被盖住只露半行）。
    private enum Field: Hashable { case deviceID, deviceSecret, address, secret, signal }
    @FocusState private var focus: Field?

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onChange(of: focus) { _, field in
                    guard let field else { return }
                    // 等键盘升起、可视区缩小之后再滚，不然滚的是键盘出来之前的位置。
                    Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        withAnimation { proxy.scrollTo(field, anchor: .center) }
                    }
                }
        }
        .onAppear {
            #if !os(iOS)
                if !config.isDevicePaired { showManualPairing = true }
            #endif
        }
        #if os(iOS)
            // 挂在 Form 外层，避免 Section 懒加载复用把弹层立刻收起；alert 等 dismiss 结束后再弹，避免撞 UIKit 转场。
            .fullScreenCover(isPresented: $scannerPresented, onDismiss: {
                if let pending = pendingScanAlert {
                    pendingScanAlert = nil
                    scanAlert = pending
                }
            }) {
                CCPairQRScannerSheet { feedback in
                    pairFeedback = feedback
                    pendingScanAlert = feedback
                }
            }
            .alert(
                Text(verbatim: scanAlert?.isError == true ? "配对失败" : "配对成功"),
                isPresented: Binding(
                    get: { scanAlert != nil },
                    set: { if !$0 { scanAlert = nil } }
                )
            ) {
                Button {} label: { Text(verbatim: "好") }
            } message: {
                Text(verbatim: scanAlert?.message ?? "")
            }
        #endif
    }

    private var form: some View {
        Form {
            pairingSection

            // 地址：会去请求 <地址>/api/token 和 /api/rooms。原生 app 没有浏览器的登录 cookie，
            // 所以必须是 /native 那条不走 IAP 的入口。
            //
            // 信令地址并进这一组（原来在页底单独一组「高级」，跟设置首页的「高级」重名，
            // 而且放在页底一编辑就被键盘挡）。服务端返回的 serverUrl 是给浏览器用的；
            // 手机连不上那个地址时在这里填 wss://… 直连 SFU，平时留空。
            Section {
                LabeledContent {
                    TextField(text: $config.baseURL, prompt: Text(verbatim: CCStore.defaultBaseURL)) {
                        Text(verbatim: "地址")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccURLField()
                    .focused($focus, equals: .address)
                } label: {
                    Text(verbatim: "地址")
                }
                .id(Field.address)

                if config.isDevicePaired {
                    DisclosureGroup(isExpanded: $showLegacySecret) {
                        legacySecretRow
                    } label: {
                        Text(verbatim: "旧共享密钥（过渡期）")
                    }
                    .onChange(of: showLegacySecret) { _, expanded in
                        if expanded { config.loadSharedSecretIfNeeded() }
                    }
                } else {
                    legacySecretRow
                }

                LabeledContent {
                    TextField(text: $config.signalURL, prompt: Text(verbatim: "一般不用填")) {
                        Text(verbatim: "信令地址")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccURLField()
                    .focused($focus, equals: .signal)
                } label: {
                    Text(verbatim: "信令地址")
                }
                .id(Field.signal)
            } header: {
                Text(verbatim: "服务器")
            } footer: {
                // 存失败要让人看见，不然只会在下次重启后变成莫名其妙的 401。
                if let error = CCStore.sharedSecretSaveError, !config.sharedSecret.isEmpty {
                    Text(verbatim: error).foregroundStyle(.red)
                } else {
                    Text(verbatim: "密钥只存在本机钥匙串。信令地址留空＝用服务端给的。")
                }
            }

            #if os(macOS)
                CCLocalStackSection()
            #endif

            // 名单**不给编辑**：由服务端的 ALLOWED_ROOMS 说了算，跟换 token 用的是同一份白名单，
            // 所以不会出现「这里列得出、那里连不上」。这一段只是让人确认 app 看到的是什么。
            Section {
                if directory.rooms.isEmpty {
                    Text(verbatim: "还没拉到名单")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(directory.rooms) { room in
                        LabeledContent {
                            if room.name == config.room {
                                Text(verbatim: "当前")
                            }
                        } label: {
                            Text(verbatim: CCBotName.display(room.name))
                        }
                    }
                }

                Button {
                    Task { await directory.refresh() }
                } label: {
                    HStack {
                        Text(verbatim: "重新拉取")
                        Spacer()
                        if directory.isRefreshing {
                            ProgressView()
                                #if !os(macOS)
                                    .controlSize(.small)
                                #endif
                        }
                    }
                }
                .disabled(directory.isRefreshing)
            } header: {
                Text(verbatim: directory.rooms.isEmpty ? "房间" : "房间（\(directory.rooms.count)）")
            } footer: {
                if let error = directory.lastError {
                    Text(verbatim: "上次拉取失败，显示的是缓存：\(error)")
                        .foregroundStyle(.orange)
                }
            }
        }
        #if !os(macOS)
        // 列表往下拖就收键盘，跟系统设置一样。
        .scrollDismissesKeyboard(.interactively)
        #endif
        .alert(Text(verbatim: "密钥"), isPresented: $secretInfo) {
            Button {} label: { Text(verbatim: "好") }
        } message: {
            Text(verbatim: "优先使用上方「配对设备」的按设备密钥。此处对应后端旧的 CC_NATIVE_SECRET，仅作过渡期保留；每次请求只发 HMAC 签名和时间戳（±300 秒内，请保持设备时钟准确）。")
        }
        .alert(Text(verbatim: "取消设备配对？"), isPresented: $confirmUnpair) {
            Button(role: .destructive) {
                config.clearDevicePairing()
                pairFeedback = CloseCrabConfig.PairFeedback(message: "已取消配对", isError: false)
            } label: {
                Text(verbatim: "取消配对")
            }
            Button(role: .cancel) {} label: { Text(verbatim: "保留") }
        } message: {
            Text(verbatim: "将从本机钥匙串移除设备密钥。过渡期内若保留了旧共享密钥会自动退回，否则无法取票。")
        }
    }

    private var legacySecretRow: some View {
        LabeledContent {
            HStack(spacing: 8) {
                SecureField(
                    text: $config.sharedSecret,
                    prompt: Text(verbatim: config.isDevicePaired ? "过渡期保留" : "必填")
                ) {
                    Text(verbatim: "共享密钥")
                }
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .focused($focus, equals: .secret)
                Button { secretInfo = true } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(verbatim: "密钥说明"))
            }
        } label: {
            Text(verbatim: config.isDevicePaired ? "共享密钥" : "共享密钥（旧）")
        }
        .id(Field.secret)
    }

    private var pairingSection: some View {
        Section {
            LabeledContent {
                if config.isDevicePaired {
                    Text(verbatim: config.deviceID)
                        .foregroundStyle(.green)
                } else {
                    Text(verbatim: "未配对")
                        .foregroundStyle(.secondary)
                }
            } label: {
                Text(verbatim: "当前设备")
            }

            #if os(iOS)
                Button {
                    scannerPresented = true
                } label: {
                    Label {
                        Text(verbatim: config.isDevicePaired ? "重新扫码配对" : "扫码配对")
                    } icon: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                }
            #endif

            DisclosureGroup(isExpanded: $showManualPairing) {
                LabeledContent {
                    TextField(text: $manualDeviceID, prompt: Text(verbatim: "1–64 位字母数字 _ -")) {
                        Text(verbatim: "设备 ID")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccCodeField()
                    .focused($focus, equals: .deviceID)
                } label: {
                    Text(verbatim: "设备 ID")
                }
                .id(Field.deviceID)

                LabeledContent {
                    SecureField(text: $manualDeviceSecret, prompt: Text(verbatim: "64 位小写 hex")) {
                        Text(verbatim: "设备密钥")
                    }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .ccCodeField()
                    .focused($focus, equals: .deviceSecret)
                } label: {
                    Text(verbatim: "设备密钥")
                }
                .id(Field.deviceSecret)

                Button {
                    if let err = config.pairDevice(deviceID: manualDeviceID, secret: manualDeviceSecret) {
                        pairFeedback = CloseCrabConfig.PairFeedback(message: err, isError: true)
                    } else {
                        pairFeedback = CloseCrabConfig.PairFeedback(message: "已配对设备 \(config.deviceID)", isError: false)
                        manualDeviceID = ""
                        manualDeviceSecret = ""
                        showManualPairing = false
                    }
                } label: {
                    Text(verbatim: "保存设备凭据")
                }
                .disabled(
                    manualDeviceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || manualDeviceSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            } label: {
                Text(verbatim: "手动填写设备 ID 与密钥")
            }

            if config.isDevicePaired {
                Button(role: .destructive) {
                    confirmUnpair = true
                } label: {
                    Text(verbatim: "取消配对")
                }
            }
        } header: {
            Text(verbatim: "配对设备")
        } footer: {
            if let feedback = pairFeedback {
                Text(verbatim: feedback.message)
                    .foregroundStyle(feedback.isError ? .red : .green)
            } else {
                #if os(iOS)
                    Text(verbatim: "密钥仅存本机钥匙串，不经 iCloud 同步。请使用「扫码配对」扫描终端二维码，或手动填写。")
                #else
                    Text(verbatim: "密钥仅存本机钥匙串，不经 iCloud 同步。请在本机运行 show-secret 后手动填写设备 ID 与密钥。")
                #endif
            }
        }
    }
}

private extension View {
    /// URL 输入框的键盘与自动更正。`textContentType(.URL)` 只在 iOS 上有 ——
    /// macOS 的 NSTextContentType 只有用户名 / 密码 / 验证码三种，写了过不了编译。
    func ccURLField() -> some View {
        #if os(iOS)
            self
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #else
            self.autocorrectionDisabled()
        #endif
    }

    func ccCodeField() -> some View {
        #if os(iOS)
            self
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        #else
            self.autocorrectionDisabled()
        #endif
    }
}
