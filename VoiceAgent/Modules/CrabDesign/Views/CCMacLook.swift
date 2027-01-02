import SwiftUI

#if os(macOS) || os(iOS)

enum CCMacLook {
    #if os(macOS)
        static let railWidth: CGFloat = 60
    #else
        /// iPad 加宽到 72：iPadOS 26 系统红黄绿那颗胶囊从窗口左沿算到右端约 64pt，60 的栏会露出一截在会话列表上
        /// （Chris 2026-12-11 实机照片）。
        static let railWidth: CGFloat = 72
    #endif
    static let listWidth: CGFloat = 250
    /// 标题栏 / 搜索那一行的高度：两边对齐成一条线（截图里搜索框和 bot 名同一条中线）。
    static let headerHeight: CGFloat = 52
    #if os(macOS)
        /// 红黄绿三颗窗口按钮占掉的高度（图标栏顶上空出来给它们）。
        /// 52：微信头像顶边在红黄绿圆心下方约 36–38pt（两张截图量的），原来 40 只有 24pt，头像挤着红黄绿；
        /// 改成跟 `headerHeight` 一样，头像顶边正好对齐会话列表第一行的顶边（微信也是这样）。
        static let trafficLights: CGFloat = 52
    #else
        /// iPad 没有红黄绿：顶上的状态栏由安全区让开（iPad 版不 `ignoresSafeArea`），这里只留一点呼吸，
        /// 不然头像贴着状态栏底边。
        static let trafficLights: CGFloat = 10
    #endif

    private static func gray(_ v: Double) -> Color { Color(red: v / 255, green: v / 255, blue: v / 255) }

    static let rail = Color.ccAdaptive(light: gray(227), dark: Color(white: 0.11))
    static let list = Color.ccAdaptive(light: Color(red: 238 / 255, green: 238 / 255, blue: 240 / 255),
                                       dark: Color(white: 0.14))
    static let search = Color.ccAdaptive(light: gray(250), dark: Color(white: 0.21))
    /// 选中行：截图取色 #16AB71（微信绿 #07C160 那一族，略暗）。
    static let selected = Color(red: 22 / 255, green: 171 / 255, blue: 113 / 255)
    static let separator = Color.ccAdaptive(light: gray(226), dark: Color(white: 0.2))
    static let chat = Color.ccAdaptive(light: gray(250), dark: Color(white: 0.09))
    static let theirs = Color.ccAdaptive(light: Color(red: 238 / 255, green: 238 / 255, blue: 240 / 255),
                                         dark: Color(white: 0.19))
    static let composer = Color.ccAdaptive(light: gray(253), dark: Color(white: 0.12))
    static let composerBorder = Color.ccAdaptive(light: gray(219), dark: Color(white: 0.24))
    /// 聊天页标题栏下沿那根线（`ChatTopEdge` 宽屏时用）：微信是 1pt 的 #F2F2F2，几乎看不出来；
    /// 原来用手机那根 #D9D9D9，在近白底上是一道明显的灰线。
    static let headerLine = Color.ccAdaptive(light: gray(242), dark: Color(white: 0.18))
    /// 正文 / 名字 / 标题的字色：微信量出来是中性的 #1A1A1A。原来 #141414 偏黑，
    /// bot 回复用的 `.fg0` 更是带紫调的 #14152B —— 并排看「我们的字更黑」主要是这个。
    /// 2026-12-15 改照飞书：#1A1A1A → #1F2329（官方「一级正文」，截图取色 #202224）。见 `CCChatType`。
    static let primary = Color.ccAdaptive(light: CCChatType.inkLight, dark: Color(white: 0.9))
    /// 次要字（列表时间 / 预览 / 时间行）：#9B9B9D → #8F959E（飞书官方「次要信息」，截图时间取色 #939498）。
    static let secondary = Color.ccAdaptive(light: CCChatType.mutedLight, dark: Color(white: 0.5))
    /// 图标栏 / 标题栏 / 输入框下面那排图标的灰。微信图标栏取色约 #676767（原来 #606060，略黑一档）。
    static let icon = Color.ccAdaptive(light: gray(103), dark: Color(white: 0.72))
    /// 自己的气泡：微信 Mac 版两张截图取色都是 #9DF29F（偏冷的薄荷绿）。
    /// 原来用的 #95EC69 是微信手机版的绿，并排一看偏黄。深色沿用手机那档暗绿。
    static let mine = Color.ccAdaptive(light: Color(red: 157 / 255, green: 242 / 255, blue: 159 / 255),
                                       dark: Color(red: 0.24, green: 0.71, blue: 0.41))
    /// 预览里「等你回话：」「在忙 · 」那段前缀的橙。微信列表里「@某某」那种标记取色约 #E69D50（抗锯齿后），
    /// 跟 WeUI 色板的橙 #FA9D3B 对得上；原来是系统橙 #FF9500，又整行都染，在列表里最跳。
    static let notice = Color(red: 250 / 255, green: 157 / 255, blue: 59 / 255)
    static let sendIdle = Color.ccAdaptive(light: gray(233), dark: Color(white: 0.2))
}

/// 拖动窗口：标题栏藏起来以后（`.windowStyle(.hiddenTitleBar)`），顶上那条空白要自己接住拖动。
/// iPad 没有可拖的窗口（`WindowDragGesture` 也只有 macOS 有），给个透明占位，调用处不用分平台。
struct CCWindowDragArea: View {
    var body: some View {
        #if os(macOS)
            Color.clear
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
        #else
            Color.clear
        #endif
    }
}

#endif
