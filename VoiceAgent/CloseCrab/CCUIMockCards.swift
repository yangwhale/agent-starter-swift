import Foundation

/// 直接取自服务端 `docs/a2ui-app-handoff.md` §8 的真实模板产出（六份：多选 open + 多选 answered + 单选带补充 + 滑杆 + 日期时间 + 确认卡）。
/// 全部严格使用官方 A2UI v1.0 Basic Catalog 组件，无自定义组件。
enum CCUIMockCards {
    struct Entry {
        let lineID: String
        let surfaceID: String
        let kind: String
        let state: String
        let place: String
        let fallbackText: String
        let payload: String
    }

    static let multiSurfaceID = "ccui_demo_multi"
    static let singleNoteSurfaceID = "ccui_demo_single_note"
    static let sliderSurfaceID = "ccui_demo_slider"
    static let datetimeSurfaceID = "ccui_demo_datetime"
    static let confirmSurfaceID = "ccui_demo_confirm"

    /// 供截图对照使用的两张核心卡（与早期常量名保持一致）
    static let choiceSurfaceID = multiSurfaceID

    static var entries: [Entry] {
        [
            Entry(lineID: "cck-demo-multi", surfaceID: multiSurfaceID, kind: "ask_form", state: "open", place: "inline",
                  fallbackText: "[A2UI 多选] 这周先做哪几个？", payload: multiOpenJSON),
            Entry(lineID: "cck-demo-single-note", surfaceID: singleNoteSurfaceID, kind: "ask_form", state: "open", place: "inline",
                  fallbackText: "[A2UI 单选+补充] 先修哪个？", payload: singleNoteJSON),
            Entry(lineID: "cck-demo-slider", surfaceID: sliderSurfaceID, kind: "ask_form", state: "open", place: "inline",
                  fallbackText: "[A2UI 滑杆] 压到多高？", payload: sliderJSON),
            Entry(lineID: "cck-demo-datetime", surfaceID: datetimeSurfaceID, kind: "ask_form", state: "open", place: "inline",
                  fallbackText: "[A2UI 日期时间] 什么时候提醒你？", payload: datetimeJSON),
            Entry(lineID: "cck-demo-confirm", surfaceID: confirmSurfaceID, kind: "confirm", state: "pending", place: "sheet",
                  fallbackText: "[A2UI 确认卡] 重启 bot（jarvis）", payload: confirmJSON),
        ]
    }

    // 1. 多选 ＋ 补充 ＋ 跳过（open）
    static let multiOpenJSON: String = #"""
    [{"version": "1.0", "deleteSurface": {"surfaceId": "ccui_demo_multi"}}, {"version": "1.0", "createSurface": {"surfaceId": "ccui_demo_multi", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json", "components": [{"component": "Text", "id": "q", "text": "这周先做哪几个？"}, {"component": "ChoicePicker", "id": "pick", "variant": "multipleSelection", "options": [{"label": "选项卡 — 先做升级版选项卡", "value": "o1"}, {"label": "确认卡 — 先做操作确认卡", "value": "o2"}, {"label": "看板 — 先做后台助手看板", "value": "o3"}], "value": {"@path": "/choice"}}, {"component": "TextField", "id": "note", "label": "补充（可不填）", "value": {"@path": "/note"}}, {"component": "Text", "id": "submit_t", "text": "提交"}, {"component": "Button", "id": "submit", "child": "submit_t", "variant": "primary", "action": {"event": {"name": "ask_submit", "context": {"choice": {"@path": "/choice"}, "note": {"@path": "/note"}}}}, "@checks": [{"condition": {"@call": "length", "args": {"value": {"@path": "/choice"}, "min": 1, "max": 2}}, "message": "选 1–2 个"}]}, {"component": "Text", "id": "skip_t", "text": "都先不做"}, {"component": "Button", "id": "skip", "child": "skip_t", "variant": "borderless", "action": {"event": {"name": "ask_skip"}}}, {"component": "Row", "id": "btns", "children": ["submit", "skip"], "justify": "end"}, {"component": "Column", "id": "col", "children": ["q", "pick", "note", "btns"]}, {"component": "Card", "id": "root", "child": "col"}], "dataModel": {"choice": ["o1"], "note": ""}}}]
    """#

    // 2. 多选答完之后的只读快照（answered）
    static let multiAnsweredJSON: String = #"""
    [{"version": "1.0", "deleteSurface": {"surfaceId": "ccui_demo_multi"}}, {"version": "1.0", "createSurface": {"surfaceId": "ccui_demo_multi", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json", "components": [{"component": "Text", "id": "q", "text": "这周先做哪几个？", "variant": "caption"}, {"component": "Text", "id": "done", "text": "✅ 已选：先做升级版选项卡；先做后台助手看板；补充：先别动锁屏那块"}, {"component": "Column", "id": "col", "children": ["q", "done"]}, {"component": "Card", "id": "root", "child": "col"}], "dataModel": {}}}]
    """#

    // 3. 单选 ＋ 补充
    static let singleNoteJSON: String = #"""
    [{"version": "1.0", "deleteSurface": {"surfaceId": "ccui_demo_single_note"}}, {"version": "1.0", "createSurface": {"surfaceId": "ccui_demo_single_note", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json", "components": [{"component": "Text", "id": "q", "text": "先修哪个？"}, {"component": "ChoicePicker", "id": "pick", "variant": "mutuallyExclusive", "options": [{"label": "麦克风", "value": "o1"}, {"label": "锁屏", "value": "o2"}, {"label": "通知", "value": "o3"}], "value": {"@path": "/choice"}}, {"component": "TextField", "id": "note", "label": "补充（可不填）", "value": {"@path": "/note"}}, {"component": "Text", "id": "submit_t", "text": "提交"}, {"component": "Button", "id": "submit", "child": "submit_t", "variant": "primary", "action": {"event": {"name": "ask_submit", "context": {"choice": {"@path": "/choice"}, "note": {"@path": "/note"}}}}, "@checks": [{"condition": {"@call": "length", "args": {"value": {"@path": "/choice"}, "min": 1}}, "message": "选一个"}]}, {"component": "Row", "id": "btns", "children": ["submit"], "justify": "end"}, {"component": "Column", "id": "col", "children": ["q", "pick", "note", "btns"]}, {"component": "Card", "id": "root", "child": "col"}], "dataModel": {"choice": [], "note": ""}}}]
    """#

    // 4. 滑杆
    static let sliderJSON: String = #"""
    [{"version": "1.0", "deleteSurface": {"surfaceId": "ccui_demo_slider"}}, {"version": "1.0", "createSurface": {"surfaceId": "ccui_demo_slider", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json", "components": [{"component": "Text", "id": "q", "text": "压到多高？"}, {"component": "Slider", "id": "slider", "min": 0.0, "max": 100.0, "value": {"@path": "/value"}, "steps": 20}, {"component": "Text", "id": "slider_val", "text": {"@call": "formatString", "args": {"value": "当前：${/value}%"}}, "variant": "caption"}, {"component": "Text", "id": "submit_t", "text": "提交"}, {"component": "Button", "id": "submit", "child": "submit_t", "variant": "primary", "action": {"event": {"name": "ask_submit", "context": {"value": {"@path": "/value"}}}}}, {"component": "Row", "id": "btns", "children": ["submit"], "justify": "end"}, {"component": "Column", "id": "col", "children": ["q", "slider", "slider_val", "btns"]}, {"component": "Card", "id": "root", "child": "col"}], "dataModel": {"value": 45.0}}}]
    """#

    // 5. 日期时间
    static let datetimeJSON: String = #"""
    [{"version": "1.0", "deleteSurface": {"surfaceId": "ccui_demo_datetime"}}, {"version": "1.0", "createSurface": {"surfaceId": "ccui_demo_datetime", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json", "components": [{"component": "Text", "id": "q", "text": "什么时候提醒你？"}, {"component": "DateTimeInput", "id": "dt", "value": {"@path": "/value"}, "enableDate": true, "enableTime": true}, {"component": "Text", "id": "submit_t", "text": "提交"}, {"component": "Button", "id": "submit", "child": "submit_t", "variant": "primary", "action": {"event": {"name": "ask_submit", "context": {"value": {"@path": "/value"}}}}, "@checks": [{"condition": {"@call": "required", "args": {"value": {"@path": "/value"}}}, "message": "先选时间"}]}, {"component": "Row", "id": "btns", "children": ["submit"], "justify": "end"}, {"component": "Column", "id": "col", "children": ["q", "dt", "btns"]}, {"component": "Card", "id": "root", "child": "col"}], "dataModel": {"value": "2026-12-30T09:00"}}}]
    """#

    // 6. 确认卡（kind=confirm, place=sheet, state=pending）
    static let confirmJSON: String = #"""
    [{"version": "1.0", "deleteSurface": {"surfaceId": "ccui_demo_confirm"}}, {"version": "1.0", "createSurface": {"surfaceId": "ccui_demo_confirm", "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json", "components": [{"component": "Icon", "id": "lock", "name": "lock"}, {"component": "Text", "id": "brand", "text": "需要你确认 · CloseCrab", "variant": "caption"}, {"component": "Row", "id": "head", "children": ["lock", "brand"], "align": "center"}, {"component": "Text", "id": "title", "text": "**重启 bot（jarvis）**"}, {"component": "Text", "id": "what", "text": "做什么：重启 bot 进程以加载新代码"}, {"component": "Text", "id": "impact", "text": "影响：后台 2 个助手会被打断"}, {"component": "Text", "id": "rev", "text": "能撤回吗：不能"}, {"component": "Text", "id": "ttl", "text": "有效期 5 分钟（到 17:25）", "variant": "caption"}, {"component": "Text", "id": "cancel_t", "text": "取消"}, {"component": "Button", "id": "cancel", "child": "cancel_t", "action": {"event": {"name": "confirm_cancel", "context": {"ticket": "t_DEMO-not-a-real-ticket"}}}}, {"component": "Text", "id": "approve_t", "text": "确认"}, {"component": "Button", "id": "approve", "child": "approve_t", "variant": "primary", "action": {"event": {"name": "confirm_approve", "context": {"ticket": "t_DEMO-not-a-real-ticket"}}}}, {"component": "Row", "id": "btns", "children": ["cancel", "approve"], "justify": "end"}, {"component": "Column", "id": "col", "children": ["head", "title", "what", "impact", "rev", "ttl", "btns"]}, {"component": "Card", "id": "root", "child": "col"}], "dataModel": {}}}]
    """#
}
