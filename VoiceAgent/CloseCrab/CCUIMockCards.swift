import Foundation

/// Mac 端联调与演示用的本地 A2UI v1.0 假数据（严格只使用官方 Basic Catalog 组件，无自定义组件）。
/// 覆盖 Chris 12-29 11:17 定下的第一批两个场景：
/// 1) 升级版选项卡（多选 ChoicePicker + 单选 ChoicePicker + 补充输入 TextField + 滑杆 Slider + 日期时间 DateTimeInput）；
/// 2) 操作确认卡（锁形图标 + 操作/影响/可撤回说明 + 确认/取消按钮，回传带 ticket）。
enum CCUIMockCards {
    struct Entry {
        let surfaceID: String
        let fallbackText: String
        let payload: String
    }

    static let choiceSurfaceID = "demo-choice-1"
    static let confirmSurfaceID = "demo-confirm-1"

    static var entries: [Entry] {
        [
            Entry(surfaceID: choiceSurfaceID, fallbackText: "[A2UI 选项卡] 这周先做哪几个？", payload: choiceCardJSON),
            Entry(surfaceID: confirmSurfaceID, fallbackText: "[A2UI 确认卡] 需要你确认 · 重启 bot", payload: confirmCardJSON),
        ]
    }

    static var allPayloads: [String] {
        entries.map(\.payload)
    }

    static let choiceCardJSON: String = #"""
    [
      {
        "version": "1.0",
        "createSurface": {
          "surfaceId": "demo-choice-1",
          "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json",
          "sendDataModel": true
        }
      },
      {
        "version": "1.0",
        "updateComponents": {
          "surfaceId": "demo-choice-1",
          "components": [
            {
              "id": "root",
              "component": "Card",
              "child": "main_col"
            },
            {
              "id": "main_col",
              "component": "Column",
              "children": [
                "title",
                "subtitle",
                "multi_picker",
                "single_picker",
                "note_field",
                "effort_slider",
                "remind_dt",
                "sep",
                "actions"
              ],
              "align": "stretch"
            },
            {
              "id": "title",
              "component": "Text",
              "text": "### 这周先做哪几个？",
              "variant": "body"
            },
            {
              "id": "subtitle",
              "component": "Text",
              "text": "官方 Basic 组件：多选、单选、补充输入、滑杆、日期时间",
              "variant": "caption"
            },
            {
              "id": "multi_picker",
              "component": "ChoicePicker",
              "label": "第一批范围（多选）",
              "variant": "multipleSelection",
              "displayStyle": "checkbox",
              "options": [
                { "label": "升级版选项卡", "value": "choice" },
                { "label": "操作确认卡", "value": "confirm" },
                { "label": "后台助手看板", "value": "board" }
              ],
              "value": { "@path": "/selected" }
            },
            {
              "id": "single_picker",
              "component": "ChoicePicker",
              "label": "排期优先级（单选）",
              "variant": "mutuallyExclusive",
              "displayStyle": "chips",
              "options": [
                { "label": "本周优先", "value": "p0" },
                { "label": "常规排期", "value": "p1" },
                { "label": "下周再看", "value": "p2" }
              ],
              "value": { "@path": "/priority" }
            },
            {
              "id": "note_field",
              "component": "TextField",
              "label": "补充说明（可选）",
              "placeholder": "例如：先别动锁屏那块",
              "value": { "@path": "/note" }
            },
            {
              "id": "effort_slider",
              "component": "Slider",
              "label": "优先投入比例 (%)",
              "min": 0,
              "max": 100,
              "steps": 20,
              "value": { "@path": "/effort" }
            },
            {
              "id": "remind_dt",
              "component": "DateTimeInput",
              "label": "希望验收提醒时间",
              "enableDate": true,
              "enableTime": true,
              "value": { "@path": "/remindAt" }
            },
            {
              "id": "sep",
              "component": "Divider"
            },
            {
              "id": "actions",
              "component": "Row",
              "children": ["cancel_btn", "submit_btn"],
              "justify": "end"
            },
            {
              "id": "cancel_btn_text",
              "component": "Text",
              "text": "都先不做"
            },
            {
              "id": "cancel_btn",
              "component": "Button",
              "child": "cancel_btn_text",
              "variant": "borderless",
              "action": {
                "event": {
                  "name": "ask.cancel",
                  "context": {}
                }
              }
            },
            {
              "id": "submit_btn_text",
              "component": "Text",
              "text": "提交"
            },
            {
              "id": "submit_btn",
              "component": "Button",
              "child": "submit_btn_text",
              "variant": "primary",
              "action": {
                "event": {
                  "name": "ask.submit",
                  "context": {
                    "selected": { "@path": "/selected" },
                    "priority": { "@path": "/priority" },
                    "note": { "@path": "/note" },
                    "effort": { "@path": "/effort" },
                    "remindAt": { "@path": "/remindAt" }
                  }
                }
              }
            }
          ]
        }
      },
      {
        "version": "1.0",
        "updateDataModel": {
          "surfaceId": "demo-choice-1",
          "value": {
            "selected": ["choice", "confirm"],
            "priority": ["p0"],
            "note": "先在 Mac 上跑通，再移植 iPhone / iPad",
            "effort": 45,
            "remindAt": "2026-12-30T10:00:00+08:00"
          }
        }
      }
    ]
    """#

    static let confirmCardJSON: String = #"""
    [
      {
        "version": "1.0",
        "createSurface": {
          "surfaceId": "demo-confirm-1",
          "catalogId": "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json",
          "sendDataModel": true
        }
      },
      {
        "version": "1.0",
        "updateComponents": {
          "surfaceId": "demo-confirm-1",
          "components": [
            {
              "id": "root",
              "component": "Card",
              "child": "confirm_col"
            },
            {
              "id": "confirm_col",
              "component": "Column",
              "children": [
                "header_row",
                "sep_top",
                "what_text",
                "impact_text",
                "rev_text",
                "meta_text",
                "sep_bottom",
                "actions"
              ],
              "align": "stretch"
            },
            {
              "id": "header_row",
              "component": "Row",
              "children": ["lock_icon", "header_title"],
              "align": "center"
            },
            {
              "id": "lock_icon",
              "component": "Icon",
              "name": "lock"
            },
            {
              "id": "header_title",
              "component": "Text",
              "text": { "@path": "/title" },
              "variant": "body"
            },
            {
              "id": "sep_top",
              "component": "Divider"
            },
            {
              "id": "what_text",
              "component": "Text",
              "text": { "@path": "/what" },
              "variant": "body"
            },
            {
              "id": "impact_text",
              "component": "Text",
              "text": { "@path": "/impact" },
              "variant": "body"
            },
            {
              "id": "rev_text",
              "component": "Text",
              "text": { "@path": "/reversible" },
              "variant": "body"
            },
            {
              "id": "meta_text",
              "component": "Text",
              "text": { "@path": "/meta" },
              "variant": "caption"
            },
            {
              "id": "sep_bottom",
              "component": "Divider"
            },
            {
              "id": "actions",
              "component": "Row",
              "children": ["cancel_btn", "confirm_btn"],
              "justify": "end"
            },
            {
              "id": "cancel_text",
              "component": "Text",
              "text": "取消"
            },
            {
              "id": "cancel_btn",
              "component": "Button",
              "child": "cancel_text",
              "variant": "borderless",
              "action": {
                "event": {
                  "name": "confirm.cancel",
                  "context": {
                    "ticket": { "@path": "/ticket" },
                    "kind": { "@path": "/kind" }
                  }
                }
              }
            },
            {
              "id": "confirm_text",
              "component": "Text",
              "text": "确认重启"
            },
            {
              "id": "confirm_btn",
              "component": "Button",
              "child": "confirm_text",
              "variant": "primary",
              "action": {
                "event": {
                  "name": "confirm.approve",
                  "context": {
                    "ticket": { "@path": "/ticket" },
                    "kind": { "@path": "/kind" }
                  }
                }
              }
            }
          ]
        }
      },
      {
        "version": "1.0",
        "updateDataModel": {
          "surfaceId": "demo-confirm-1",
          "value": {
            "title": "### 需要你确认 · 重启 bot",
            "what": "做什么：重启 bot 进程以加载最新代码",
            "impact": "影响：Mac 上的 tommy；当前 2 个后台任务会被打断",
            "reversible": "能撤回吗：不能（打断的任务需要重新派）",
            "meta": "有效期：5 分钟 · 票据 tkt_demo_restart_001（服务端校验）",
            "ticket": "tkt_demo_restart_001",
            "kind": "restart_bot"
          }
        }
      }
    ]
    """#
}
