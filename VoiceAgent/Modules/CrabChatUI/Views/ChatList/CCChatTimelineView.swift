#if os(iOS)
    import SwiftUI
    import UIKit

    /// 行视图和输入栏放进 UIKit 以后拿不到外面 SwiftUI 的环境，由这里显式注入（§4.3「格子里的 SwiftUI 功能」）。
    struct CCChatEnv {
        var wide = false
        var openSteps: ((CCStepsRoute) -> Void)?
        var openAttachment: ((CCAttachMeta) -> Bool)?
        var openLocalPage: ((URL) -> Void)?
        var rooms: CCRooms? = nil
        var stageHighlight: CCStageHighlight? = nil
        var stageSelectSlide: CCStageSlideSelector? = nil
    }

    struct CCChatEnvModifier: ViewModifier {
        let slot: CCRoomSlot
        let env: CCChatEnv
        func body(content: Content) -> some View {
            content
                .environment(slot)
                .environmentObject(slot.session)
                .environment(env.rooms)
                .environment(\.ccWide, env.wide)
                .environment(\.ccOpenSteps, env.openSteps)
                .environment(\.ccOpenAttachment, env.openAttachment)
                .environment(\.ccOpenLocalPage, env.openLocalPage)
                .environment(\.ccStageHighlight, env.stageHighlight)
                .environment(\.ccStageSelectSlide, env.stageSelectSlide)
        }
    }

    // MARK: - SwiftUI 包装

    /// 手机聊天页：列表铺满，输入栏（`composer`）叠在列表里、钉在键盘上。环境（宽屏、步骤页、附件）在这里读出来交给 UIKit 那层。
    struct CCChatTimelineView<Composer: View>: UIViewControllerRepresentable {
        let slot: CCRoomSlot
        /// 输入栏那块什么时候需要换（快捷回复条有没有）。别的变化输入栏自己观察，不换根视图。
        var composerKey: AnyHashable = 0
        var followPlayingLineID: String? = nil
        var embeddedInStage: Bool = false
        @ViewBuilder let composer: () -> Composer
        @Environment(\.ccWide) private var wide
        @Environment(\.ccOpenSteps) private var openSteps
        @Environment(\.ccOpenAttachment) private var openAttachment
        @Environment(\.ccOpenLocalPage) private var openLocalPage
        @Environment(CCRooms.self) private var rooms: CCRooms?
        @Environment(\.ccStageHighlight) private var stageHighlight
        @Environment(\.ccStageSelectSlide) private var stageSelectSlide

        func makeUIViewController(context: Context) -> CCChatListController {
            let env = CCChatEnv(wide: wide, openSteps: openSteps, openAttachment: openAttachment,
                                openLocalPage: openLocalPage, rooms: rooms, stageHighlight: stageHighlight,
                                stageSelectSlide: stageSelectSlide)
            let c = CCChatListController(slot: slot, env: env, composer: AnyView(composer()))
            c.embeddedInStage = embeddedInStage
            c.setInitialComposerKey(composerKey)
            c.setFollowPlayingLine(followPlayingLineID)
            CCChatListRegistry.push(c, for: slot.name)
            return c
        }

        func updateUIViewController(_ vc: CCChatListController, context: Context) {
            vc.env = CCChatEnv(wide: wide, openSteps: openSteps, openAttachment: openAttachment,
                               openLocalPage: openLocalPage, rooms: rooms, stageHighlight: stageHighlight,
                               stageSelectSlide: stageSelectSlide)
            vc.setComposer(AnyView(composer()), key: composerKey)
            vc.setFollowPlayingLine(followPlayingLineID)
        }

        static func dismantleUIViewController(_ vc: CCChatListController, coordinator: ()) {
            CCChatListRegistry.pop(vc, for: vc.slot.name)
            vc.cleanup()
        }
    }

    final class WeakController {
        weak var c: CCChatListController?
        init(_ c: CCChatListController) { self.c = c }
    }

    /// 发送、跳回原消息要找到这个房间正在显示的列表（栈式登记：画板分屏副实例关闭后自动退回主列表）。
    @MainActor
    enum CCChatListRegistry {
        private static var stacks: [String: [WeakController]] = [:]
        static var controllers: [String: WeakController] = [:]

        static func push(_ c: CCChatListController, for room: String) {
            var list = (stacks[room] ?? []).filter { $0.c != nil && $0.c !== c }
            list.append(WeakController(c))
            stacks[room] = list
            controllers[room] = WeakController(c)
        }

        static func pop(_ c: CCChatListController, for room: String) {
            let list = (stacks[room] ?? []).filter { $0.c != nil && $0.c !== c }
            stacks[room] = list
            controllers[room] = list.last
        }

        static func controller(_ room: String) -> CCChatListController? {
            if let last = stacks[room]?.reversed().first(where: { $0.c != nil })?.c { return last }
            return controllers[room]?.c
        }
    }
#endif
