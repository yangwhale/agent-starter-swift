import SwiftUI

/// 设置页。结构照 `docs/settings-cleanup-design.md`（Chris 2026-12-16 拍板）：
///
/// - 首页像目录：外观 / 声音与触感 / 连接（服务器与密钥 ›）/ 高级，没有段落说明
/// - 装一次就不碰的（服务器、密钥、信令、房间名单）进「连接」二级页
/// - 高级一直在最底下（不做连点版本号）：回声消除、打开诊断盘。手写体、网络读数、
///   「不说话时让出麦克风」三个开关 Chris 2026-12-16 18:17 说从来没用过，删了
/// - Mac 不用二级页，改成系统惯用的顶部 pane：外观 / 连接 / 高级
///
/// 各页的实现在 `CCSettingsPages.swift`。
struct CloseCrabSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ccDone) private var ccDone
    @Environment(\.ccSubpage) private var ccSubpage
    #if !os(macOS)
        /// 推进了哪几层。用值导航而不是 `NavigationLink { 目标 }`，就是为了知道「现在在不在二级页」。
        @State private var path: [CCSettingsRoute] = []
        /// 诊断盘弹窗状态提在 NavigationStack 层（不能挂在 Form 的 Section 上：懒加载行重建会把 sheet 收掉）。
        @State private var diagPresented = false
    #endif

    var body: some View {
        #if os(macOS)
            // Mac 上设置是**独立窗口**（⌘,），不是从底下弹出来的一张纸。
            //
            // Apple HIG：Mac 设置窗口顶部一排不可自定义的工具栏按钮切 pane，
            // 窗口跟着当前 pane 的大小走。`Settings {}` 里放 `TabView` ＋ `.tabItem`
            // 就是这个样子，系统自己画那排按钮。
            //
            // 每个 pane 自己给死尺寸（见 `CCMacPane`）：切 pane 时窗口跳到那一页的大小，
            // 同一页每次打开都一样大。
            TabView {
                CCMacPane(height: 300) { CCAppearanceForm() }
                    .tabItem { Label { Text(verbatim: "外观") } icon: { Image(systemName: "paintbrush") } }
                CCMacPane(height: 740) { CCConnectionForm() }
                    .tabItem { Label { Text(verbatim: "连接") } icon: { Image(systemName: "network") } }
                CCMacPane(height: 360) { CCAdvancedForm() }
                    .tabItem { Label { Text(verbatim: "高级") } icon: { Image(systemName: "gearshape.2") } }
            }
        #else
            NavigationStack(path: $path) {
                CCSettingsHome(onOpenDiagnostics: { diagPresented = true })
                    .navigationTitle(Text(verbatim: "设置"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { if let ccDone { ccDone() } else { dismiss() } } label: { Text(verbatim: "完成") }
                        }
                    }
                    .navigationDestination(for: CCSettingsRoute.self) { route in
                        route.page
                    }
            }
            .sheet(isPresented: $diagPresented) {
                CCDiagnosticsView()
            }
            // 在二级页里就让手机底部标签栏让开（见 `ccSubpage`）。离开设置那一格时复位，
            // 不然下次回来首页也没有底栏。
            .onChange(of: path.isEmpty, initial: true) { _, home in ccSubpage?(!home) }
            .onDisappear { ccSubpage?(false) }
        #endif
    }
}

#if os(macOS)
    /// Mac 设置窗口里的一个 pane。
    ///
    /// ⭐ `.formStyle(.grouped)` **是成败所在**，不是装饰：macOS 上 `Form` 默认是
    /// `.columns`，分段标题会退化成一行普通文字，看起来像上一段的续行
    /// （Chris 2026-09-21：「这个界面糊了」）。iOS 默认就是 grouped，所以只有 Mac 会露馅。
    ///
    /// ⛔ 别对整个 Form 加 `.fixedSize(horizontal: false, vertical: true)`：它让 Form 取
    /// 「全部摊开的理想高度」，外面的 `.frame(height:)` 一裁，下半页就永远滚不到
    /// （2026-09-21 撞过）。要换行只对那几段文字用 fixedSize。
    private struct CCMacPane<Content: View>: View {
        let height: CGFloat
        @ViewBuilder let content: Content

        var body: some View {
            content
                .formStyle(.grouped)
                .lineLimit(nil)
                .frame(width: 560, height: height)
        }
    }
#endif

#Preview {
    CloseCrabSettingsView()
}
