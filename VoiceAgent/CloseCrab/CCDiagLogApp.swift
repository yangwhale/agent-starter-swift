import LiveKit
import SwiftUI
#if os(iOS) || os(visionOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// 诊断日志的 App 这一半：启动打一行、进后台 / 被杀前落盘、诊断页的「导出日志」「拷贝最近 N 行」。
/// 写盘本身在 `CCDiagLog`（纯 Foundation，离线测过），规则在 `CCDiagLogRules`。
@MainActor
enum CCDiagBoot {
    private static var started = false
    /// 观察者令牌：留着引用，免得被回收（block 版观察者返回的令牌不留，观察就没了）。
    private static var tokens: [NSObjectProtocol] = []

    /// `VoiceAgentApp.init` 里最先调。幂等。
    static func start() {
        guard !started else { return }
        started = true
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        CCDiagLog.shared.write("app", "━━━━ 启动 v\(ver)(\(build)) \(model) \(os) pid=\(ProcessInfo.processInfo.processIdentifier)"
            + " 日志目录=\(CCDiagLog.shared.directory?.path ?? "（拿不到，不落盘）")")

        let nc = NotificationCenter.default
        func on(_ name: Notification.Name, _ what: String, flush: Bool) {
            tokens.append(nc.addObserver(forName: name, object: nil, queue: nil) { _ in
                CCDiagLog.shared.write("app", what)
                if flush { CCDiagLog.shared.flush() }
            })
        }
        #if os(iOS) || os(visionOS)
            on(UIApplication.didEnterBackgroundNotification, "进后台", flush: true)
            on(UIApplication.willEnterForegroundNotification, "回前台", flush: false)
            on(UIApplication.willTerminateNotification, "被系统结束（willTerminate）", flush: true)
            on(UIApplication.didReceiveMemoryWarningNotification, "⚠️ 内存警告", flush: true)
            on(UIApplication.protectedDataWillBecomeUnavailableNotification, "锁屏（受保护数据将不可用）", flush: true)
            on(UIApplication.protectedDataDidBecomeAvailableNotification, "解锁（受保护数据可用）", flush: false)
        #elseif os(macOS)
            on(NSApplication.willTerminateNotification, "退出（willTerminate）", flush: true)
            on(NSApplication.didResignActiveNotification, "失去焦点", flush: true)
            on(NSApplication.didBecomeActiveNotification, "回到前台", flush: false)
            on(NSWorkspace.willSleepNotification, "Mac 将睡眠", flush: true)
            on(NSWorkspace.didWakeNotification, "Mac 醒来", flush: false)
        #endif
    }

    /// 机型（`iPhone17,1` / `Mac16,10` 这种）。系统设置里的设备名 iOS 16 起拿不到真名，机型更有用。
    static var model: String {
        var u = utsname()
        uname(&u)
        let m = withUnsafeBytes(of: &u.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        #if os(macOS)
            // Mac 上 uname 的 machine 是 arm64，机型要问 sysctl
            var size = 0
            sysctlbyname("hw.model", nil, &size, nil, 0)
            if size > 0 {
                var buf = [CChar](repeating: 0, count: size)
                sysctlbyname("hw.model", &buf, &size, nil, 0)
                return String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        #endif
        return m
    }

    /// 导出文件名里的设备段：iPhone / iPad / Mac ＋ 机型。
    static var deviceLabel: String {
        #if os(iOS) || os(visionOS)
            "\(UIDevice.current.model)-\(model)"
        #elseif os(macOS)
            "Mac-\(model)"   // 不用 Host.current().localizedName：它可能去查 DNS，卡住主线程
        #else
            model
        #endif
    }

    static var exportHeader: String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return """
        # CloseCrab 诊断日志导出
        # 设备 \(deviceLabel)  机型 \(model)  系统 \(ProcessInfo.processInfo.operatingSystemVersionString)
        # App v\(ver)(\(build))  bundle \(Bundle.main.bundleIdentifier ?? "?")
        # 导出于 \(CCDiagLogRules.stamp(Date(), timeZone: .current))  时区 \(TimeZone.current.identifier)
        # 日志目录 \(CCDiagLog.shared.directory?.path ?? "?")

        """
    }
}

extension CCDiagLog {
    /// 错误写进日志的样子：LiveKit 的 RPC 错误带上错误码（1501 连接断了 / 1502 响应超时 / 1505 没送到 / 1400 方法不认识……），
    /// 别的就是系统描述。凭据由 `CCDiagLogRules.redact` 兜底抹。
    nonisolated static func describe(_ error: Error) -> String {
        if let e = error as? RpcError { return "RpcError \(e.code) \(e.message)" }
        return "\(type(of: error)) \(error.localizedDescription)"
    }

    /// 房间此刻的连接状态，一个短串：`connected bot=在 q=good`。
    @MainActor static func roomState(_ room: Room, bot: String) -> String {
        let present = room.remoteParticipants[Participant.Identity(from: bot)] != nil
        return "\(room.connectionState) bot=\(present ? "在" : "不在") q=\(room.localParticipant.connectionQuality)"
    }
}

// MARK: - 诊断页那一节

/// 诊断页里的「诊断日志」一节：导出全部 / 拷贝最近 N 行。
struct CCDiagExportSection: View {
    static let copyLines = 300

    @State private var busy = false
    @State private var note: String?
    #if os(iOS) || os(visionOS)
        @State private var share: ShareItem?
        struct ShareItem: Identifiable {
            let id = UUID()
            let url: URL
        }
    #endif

    var body: some View {
        Section {
            Button {
                export()
            } label: {
                Label { Text(verbatim: busy ? "正在整理…" : "导出日志") } icon: { Image(systemName: "square.and.arrow.up") }
            }
            .disabled(busy)
            Button {
                copyTail()
            } label: {
                Label { Text(verbatim: "拷贝最近 \(Self.copyLines) 行") } icon: { Image(systemName: "doc.on.doc") }
            }
            .disabled(busy)
            if let note {
                Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text(verbatim: "诊断日志")
        } footer: {
            Text(verbatim: "连接 / 探活 / 重连 / 发送 / 音频事件都记在本机，滚动保留最近约 9 MB，重启不丢。不含消息正文和密钥。目录：\(CCDiagLog.shared.directory?.path ?? "—")")
        }
        #if os(iOS) || os(visionOS)
        .sheet(item: $share) { item in
            CCDiagShareSheet(url: item.url)
        }
        #endif
    }

    private func export() {
        busy = true
        note = nil
        let device = CCDiagBoot.deviceLabel
        let header = CCDiagBoot.exportHeader
        CCDiagLog.shared.write("app", "导出日志")
        Task {
            // 拼几 MB 文件放后台，别卡主线程
            let url = await Task.detached(priority: .userInitiated) {
                CCDiagLog.shared.exportMerged(device: device, header: header)
            }.value
            busy = false
            guard let url else {
                note = "导出失败：日志目录读不到"
                return
            }
            #if os(iOS) || os(visionOS)
                share = ShareItem(url: url)
            #elseif os(macOS)
                CCAttachMac.saveAs(url, name: url.lastPathComponent)
            #endif
        }
    }

    private func copyTail() {
        busy = true
        Task {
            let n = Self.copyLines
            let text = await Task.detached(priority: .userInitiated) { CCDiagLog.shared.tail(n) }.value
            busy = false
            #if os(iOS) || os(visionOS)
                UIPasteboard.general.string = text
            #elseif os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            #endif
            let lines = text.isEmpty ? 0 : text.split(separator: "\n").count
            note = "已拷贝 \(lines) 行"
        }
    }
}

#if os(iOS) || os(visionOS)
    /// 系统分享面板（存到「文件」、AirDrop 到 Mac、发微信……）。
    struct CCDiagShareSheet: UIViewControllerRepresentable {
        let url: URL
        func makeUIViewController(context: Context) -> UIActivityViewController {
            UIActivityViewController(activityItems: [url], applicationActivities: nil)
        }

        func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
    }
#endif
