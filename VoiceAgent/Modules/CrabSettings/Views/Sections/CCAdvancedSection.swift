import SwiftUI

// MARK: - 高级

/// 首页最底下的「高级」组。原设计是「高级 › 开发者选项」二级页，Chris 2026-12-16 18:17
/// 删掉网络读数和「不说话时让出麦克风」两个开关之后，那页只剩回声消除一项，就直接并进这一组了。
/// Mac 上它是「高级」pane 的内容（`CCAdvancedForm`）。
struct CCAdvancedSection: View {
    @Bindable private var config = CloseCrabConfig.shared
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #else
        var onOpenDiagnostics: () -> Void = {}
    #endif

    var body: some View {
        Section {
            Toggle(isOn: $config.forceRelay) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "强制走中继（TURN）")
                    Text(verbatim: "不试 UDP 直连，媒体经 TURN 中继（默认关）。切换后需重连房间生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // 「回声消除」三档开关 12-21 10:26 从设置页拿掉（Chris）：它只作用于 LiveKit 实时麦克风轨，
            // 只有已归档的「语音常开」用得到；按住说话走 AVAudioRecorder 不受它管，且按下即暂停播放、没有回声可消。
            // 配置值 `CloseCrabConfig.voiceProcessing` 保留（沿用已存的选择 / 默认值），哪天捡回语音常开再把开关放出来。

            // 诊断盘的主入口仍在房间页工具栏（iPhone / iPad）和 ⌘⌥D（Mac）：
            // 「它不是设置，是仪表」，真出问题时要一点就到。这里只是多一个入口。
            // ⚠️ `.sheet` 绝不能挂在 Form 内的 Section 上（懒加载/复用会导致首次弹出立刻被收起），
            //    已统一提到外层 `CloseCrabSettingsView` 的 `NavigationStack`，这里只负责回调置位。
            Button {
                #if os(macOS)
                    openWindow(id: CCWindowID.diagnostics)
                #else
                    onOpenDiagnostics()
                #endif
            } label: {
                Text(verbatim: "打开诊断盘")
            }
        } header: {
            Text(verbatim: "高级")
        } footer: {
            #if !os(macOS)
                Text(verbatim: CCAppVersion.text)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            #endif
        }
    }
}

#if os(macOS)
    struct CCAdvancedForm: View {
        var body: some View {
            Form {
                CCAdvancedSection()
                Section {
                    LabeledContent {
                        Text(verbatim: CCAppVersion.text)
                    } label: {
                        Text(verbatim: "版本")
                    }
                }
            }
        }
    }

    struct CCLocalStackSection: View {
        @Bindable private var local = CCLocalStack.shared

        var body: some View {
            Section {
                LabeledContent {
                    if let info = local.info {
                        Text(verbatim: local.nameCollision
                             ? "与线上同名冲突（\(info.room)）"
                             : "\(info.displayName)（\(info.tokenBaseUrl)）")
                            .foregroundStyle(local.nameCollision ? Color.orange : Color.primary)
                    } else {
                        Text(verbatim: "未检测到")
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    Text(verbatim: "状态")
                }

                LabeledContent {
                    switch local.secretSource {
                    case .file:
                        Text(verbatim: "已从文件读取")
                            .foregroundStyle(.secondary)
                    case .manual:
                        Text(verbatim: "使用手动粘贴")
                            .foregroundStyle(.secondary)
                    case let .missing(reason):
                        Text(verbatim: reason == nil ? "未读取" : "读取失败")
                            .foregroundStyle(local.info == nil ? Color.secondary : Color.orange)
                    }
                } label: {
                    Text(verbatim: "密钥来源")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        SecureField(text: $local.manualSecret, prompt: Text(verbatim: "留空优先读文件")) {
                            Text(verbatim: "兜底密钥")
                        }
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        if !local.manualSecret.isEmpty {
                            Button {
                                local.manualSecret = ""
                            } label: {
                                Text(verbatim: "清除")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                } label: {
                    Text(verbatim: "兜底密钥")
                }

                Button {
                    Task {
                        await local.probe()
                        local.onSecretChanged?()
                    }
                } label: {
                    HStack {
                        Text(verbatim: "重新探测")
                        Spacer()
                        if local.isProbing {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(local.isProbing)
            } header: {
                Text(verbatim: "本机服务")
            } footer: {
                if let saveErr = CCStore.localSecretSaveError, !local.manualSecret.isEmpty {
                    Text(verbatim: saveErr).foregroundStyle(.red)
                } else if let err = local.lastError {
                    Text(verbatim: err).foregroundStyle(.orange)
                } else {
                    Text(verbatim: "探测 http://127.0.0.1:17880/api/local/info。默认自动读取 secretFile；若沙箱无法读取，可粘贴 scripts/local-stack.sh secret 的输出。")
                }
            }
        }
    }
#endif
