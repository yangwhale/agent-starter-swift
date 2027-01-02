# CrabChat（第 4 层）

- **放什么**：消息从服务端进入本地仓库的全过程、历史同步与影子行模型、Markdown 切块、排版测宽、引用、表情回应、步骤解析、快捷回复发送与生成数据表。
- **不放什么**：具体 SwiftUI 聊天页面（计划保持纯逻辑可离线测试）。
- **对应契约**：§1（`cc.line.*` / `cc.turn.stop`）、§3b（`lk.chat`）、§5（聊天影子）、§5d（引用）、§5e（表情回应）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 32 个）：
  - `Rules/`（25）：`CCActiveTurns.swift`、`CCAttachRules.swift`、`CCBubbleWidth.swift`、`CCChatHistory.swift`、`CCChatListRules.swift`、`CCChatStore.swift`、`CCChatSyncRules.swift`、`CCChatText.swift`、`CCCopyRules.swift`、`CCEmojiCatalog.swift`、`CCEmojiData.swift`、`CCMarkdownBlocks.swift`、`CCMessageMenuRules.swift`、`CCQuoteRules.swift`、`CCReactionRules.swift`、`CCSelectMenuRules.swift`、`CCStepDetail.swift`、`CCStepsTabs.swift`、`CCTermLines.swift`、`CCTextFitRules.swift`、`CCTurnSteps.swift`、`CCTurnTitle.swift`、`CCWittyTips.swift`、`CCWittyTipsRules.swift`、`CCWorkingCardRules.swift`
  - `Live/`（5）：`CCBotReactionBook.swift`、`CCQuickReplySender.swift`、`CCQuoteBook.swift`、`CCReactionSender.swift`、`CCSlashCommandStore.swift`
  - `Views/`（2）：`CCChatFeed.swift`、`CCChatSync.swift`
- **测试与检查**：相关离线测试：`Tests/CCActiveTurnsTests.swift`、`Tests/CCAttachRulesTests.swift`、`Tests/CCBubbleWidthTests.swift`、`Tests/CCChatGuardTests.swift`、`Tests/CCChatListRulesTests.swift`、`Tests/CCChatStoreTests.swift`、`Tests/CCChatSyncRulesTests.swift`、`Tests/CCChatTextTests.swift`、`Tests/CCCopyRulesTests.swift`、`Tests/CCEmojiCatalogTests.swift`、`Tests/CCMarkdownBlocksTests.swift`、`Tests/CCMessageMenuRulesTests.swift`、`Tests/CCQuoteRulesTests.swift`、`Tests/CCReactionRulesTests.swift`、`Tests/CCSameTextTests.swift`、`Tests/CCSelectMenuRulesTests.swift`、`Tests/CCStepDetailTests.swift`、`Tests/CCStepsTabsTests.swift`、`Tests/CCTermLinesTests.swift`、`Tests/CCTextFitRulesTests.swift`、`Tests/CCTextMeasureBench.swift`、`Tests/CCTurnStepsTests.swift`、`Tests/CCTurnTitleTests.swift`、`Tests/CCVoiceSendMarkTests.swift`、`Tests/CCWittyTipsTests.swift`、`Tests/CCWorkingCardRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
