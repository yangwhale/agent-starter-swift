import SwiftUI

// MARK: - 首页（iPhone / iPad / visionOS）

#if !os(macOS)
    struct CCSettingsHome: View {
        var onOpenDiagnostics: () -> Void = {}

        var body: some View {
            Form {
                CCAppearanceSection()
                CCSoundSection()
                #if os(iOS)
                    CCIdleSleepSection()
                #endif

                Section {
                    NavigationLink(value: CCSettingsRoute.connection) {
                        LabeledContent {
                            CCConnectionStatus()
                        } label: {
                            Text(verbatim: "服务器与密钥")
                        }
                    }
                } header: {
                    Text(verbatim: "连接")
                }

                CCAdvancedSection(onOpenDiagnostics: onOpenDiagnostics)
            }
        }
    }
#endif

#if !os(macOS)
    /// 设置的二级页。值导航，好让 `CloseCrabSettingsView` 知道现在在不在二级页（见 `ccSubpage`）。
    enum CCSettingsRoute: Hashable {
        case connection
        case backdrop

        @ViewBuilder
        var page: some View {
            switch self {
            case .connection:
                CCConnectionForm()
                    .navigationTitle(Text(verbatim: "服务器与密钥"))
                    .navigationBarTitleDisplayMode(.inline)
            case .backdrop:
                CCBackdropPicker()
                    .navigationTitle(Text(verbatim: "背景"))
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
#endif

// MARK: - 版本

enum CCAppVersion {
    /// 页脚那行灰字：「CloseCrab 1.0 (1)」。
    static var text: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "CloseCrab \(short) (\(build))"
    }
}
