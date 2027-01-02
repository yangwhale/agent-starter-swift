# CrabChatUI（第 7 层）

- **放什么**：聊天主页面、消息列表与气泡正文、输入框、Mac 聊天栏、引用/长按菜单/加号面板、快捷回复条、步骤详情页、工作卡片与 A2UI 行视图。
- **不放什么**：其他同层界面模块（需联动时经环境值闭包注入）。
- **对应契约**：§5（聊天影子）、§5d（引用）、§5e（表情回应）、§5g（A2UI 卡片）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 25 个）：
  - `Views/`（25）：`CCActiveTurnsButton.swift`、`CCBotStatusStrip.swift`、`CCBubbleText.swift`、`CCChatList.swift`、`CCChatListStyle.swift`、`CCChatPage.swift`、`CCMacScrollGuard.swift`、`CCMessageMenu.swift`、`CCPhoneTextView.swift`、`CCPlusPanel.swift`、`CCQuickReplyBar.swift`、`CCQuoteViews.swift`、`CCSidebarEnv.swift`、`CCSlashCommandPopup.swift`、`CCStageCompactRow.swift`、`CCStageTranscriptView.swift`、`CCStatusFootnote.swift`、`CCStepsView.swift`、`CCUISurfaceRow.swift`、`CCWorkingCard.swift`、`ChatInputView.swift`、`ChatView.swift`、`macOS/CCMacChatHeader.swift`、`macOS/CCMacComposer.swift`、`macOS/CCMacTextView.swift`
- **测试与检查**：相关离线测试：`Tests/CCPhoneTextViewTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
