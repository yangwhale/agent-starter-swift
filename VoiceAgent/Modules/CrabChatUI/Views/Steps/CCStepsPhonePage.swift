import SwiftUI

// MARK: - 手机：同一个导航栈再推一层（原生右滑返回）

/// iPhone 推入的步骤页。谁来推：`CCPhonePageHost`（2026-12-14 sidebar 第一期起，原来的 `CCStepsPhoneHost` 扩成
/// 步骤 / 文件 / 浏览器三种页共用一个推入位置，一次只有一个，见 `CCSidebarContent.swift`）。
struct CCStepsPhonePage: View {
    let slot: CCRoomSlot
    let route: CCStepsRoute
    @State private var tab: String

    init(slot: CCRoomSlot, route: CCStepsRoute) {
        self.slot = slot
        self.route = route
        _tab = State(initialValue: route.sub)
    }

    var body: some View {
        let heading = CCTurnHeading(slot: slot, log: route.log)
        CCStepsPage(slot: slot, route: route, tab: $tab)
            // 返回按钮 / 长按返回菜单里用这个字；导航栏中间画的是下面 principal 那块（状态点 ＋ 标题 ／ 开始时刻）。
            .navigationTitle(Text(verbatim: heading.title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // 导航栏跟页底同一个浅灰（微信二级页那样），不透出、不模糊；原来是聊天页输入行那个底色。
            .toolbarBackground(CCStepsLook.page, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            #endif
            .toolbar {
                ToolbarItem(placement: .principal) {
                    CCTurnTitleLine(heading: heading, stacked: true)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { copyAll() } label: {
                        Label { Text(verbatim: "复制全部") } icon: { Image(systemName: "doc.on.doc") }
                    }
                }
            }
    }

    /// 复制选中那个 tab 的全部步骤。
    private func copyAll() {
        CCStepsLook.copy(slot.botStatus.records[route.log]?.copyText(sub: tab) ?? "")
    }
}
