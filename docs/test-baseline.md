# 离线测试基线

> 2027-01-02，第 0 批（`refactor/batch0-20270102`，App 代码同 `main` 的 `7481712`）。Linux，docker `swift:6.2-noble`。
> 2027-01-02 第 1 批在 Mac（Xcode 27.0 / Swift 6.4，arm64-apple-macosx27.3.0）补跑全部 74 个测试，包括原 2 个 `needs-mac`。
> 以后每批跑完和这里比：**通过数不许少，需要 Mac 的不许多**。测试增删时顺手更新这张表。

## 怎么跑

```bash
python3 tools/run-offline-tests.py          # 全部离线测试（约 15 秒，-j 默认 8）
tools/typecheck-rules.sh                    # 纯逻辑类型检查关卡
python3 tools/arch-deps.py check            # 分层违规不比基线多
```

## 结果

| 项 | 数 |
|---|---|
| 测试文件 | 75（74 个测试 ＋ 1 个基准程序 `CCTextMeasureBench`） |
| 通过 | **72**（Linux 批 0 实跑，含基准程序）；**75**（Mac 实跑，含基准程序、2 个 `needs-mac` 与新增纯 Foundation `CCA2UIRemoteImageRulesTests`） |
| 失败 / 编不过 | 0 / 0 |
| 需要 Mac | **2**（仅 Linux 跳过）：`CCDeviceAuthRulesTests`（Mac 通过，75 断言）、`CCFileShareRulesTests`（Mac 通过，23 断言；被测文件用 CryptoKit，后者还用 UniformTypeIdentifiers） |
| 运行时通过的断言次数 | 8,756（纯逻辑 73 个，含 `CCA2UIRemoteImageRulesTests` 59）＋ 98（Mac 2 个）＝ **8,854**（各测试最后一行自报的数相加） |
| 纯逻辑类型检查 | 75 个文件一起过，**0 个错误**（Mac 20,900 行；排除 `CCEndpoint`、`CCPTTPause`，原因见 `tools/typecheck-rules.sh`） |
| 分层违规（预演） | **74 对模块**（170 对文件），基线在 `docs/architecture-baseline.tsv` |

## 这次为了跑通改了什么（只动 `Tests/`，没动 App 代码）

- **74 个测试头统一**：删掉写死 `VoiceAgent/CloseCrab/…` 路径的 `mkdir / cp / docker` 跑法，换成机器可读的两行
  `// 跑法：python3 tools/run-offline-tests.py <名字>` ＋ `// deps: <文件名…>`（格式见 `Tests/README.md`）。
  原来没写跑法、或只写了 Mac 上 `cat … | xcrun swift -` 拼接跑法的，按文件名和源码推出依赖后实测补齐。
- **6 个测试的依赖早就过期了**：`CCChatSyncRules.swift` 后来用上了 `CCReactionRules`，而 `CCAttachRules`、`CCChatSyncRules`、
  `CCCopyRules`、`CCHistoryAudioRules`、`CCQuoteRules`、`CCReplyMeta` 六个测试头里没写它 —— 照原来的跑法根本编不过。
  补进 `deps` 后全过。这正是「跑法写在注释里、没人一键全跑」的后果。
- **`CCDiagUploadTests`**：原来用 `xcrun swift -` 解释运行（Swift 5 模式），`fputs(…, stderr)` 在 Swift 6 下报
  「stderr 不是并发安全的」。改成 `print`，断言不变。
- **`CCLocationTests`**：原来靠和源文件拼接共用 `import Foundation`，单独编时缺，补一行 `import Foundation`。
- **`CCMotionCaptureRules`（`import zlib`）和 `CCPhoneTextView`（`import CoreGraphics`）**：Linux 上没有这两个模块。
  加了 `tools/linux-shims/module.modulemap`：zlib 指向系统的 `zlib.h`，CoreGraphics 给空模块（`CGFloat` 等 Linux 的 Foundation 自带）。
  测试脚本在非 macOS 上自动 `-I` 这个目录。

## 逐个

| 测试 | 结果 | 断言 | 依赖（按文件名找） |
|---|---|---|---|
| `CCA2UIRemoteImageRulesTests` | 通过 | 59 | CCA2UIRemoteImageRules.swift |
| `CCActiveTurnsTests` | 通过 | 51 | CCActiveTurns.swift CCStepsTabs.swift CCTurnSteps.swift CCTurnTitle.swift CCTermLines.swift CCChatText.swift |
| `CCAskNotifyPolicyTests` | 通过 | 74 | CCPresence.swift CCFaceMood.swift CCQuickReply.swift CCAskNotifyPolicy.swift |
| `CCAttachRulesTests` | 通过 | 256 | CCAttachRules.swift CCChatHistory.swift CCChatText.swift CCChatSyncRules.swift CCReactionRules.swift |
| `CCAudioRecoveryRulesTests` | 通过 | 162 | CCAudioRecoveryRules.swift |
| `CCBotProfileRulesTests` | 通过 | 74 | CCBotProfileRules.swift |
| `CCBubbleWidthTests` | 通过 | 42 | CCBubbleWidth.swift |
| `CCChatGuardTests` | 通过 | 7 | —（参数：`VoiceAgent/` 目录） |
| `CCChatListRulesTests` | 通过 | 153 | CCChatListRules.swift |
| `CCChatStoreTests` | 通过 | 133 | CCChatHistory.swift CCReactionRules.swift CCChatStore.swift |
| `CCChatSyncRulesTests` | 通过 | 40 | CCChatSyncRules.swift CCChatHistory.swift CCReactionRules.swift |
| `CCChatTextTests` | 通过 | 41 | CCChatText.swift |
| `CCCopyRulesTests` | 通过 | 24 | CCCopyRules.swift CCVoiceNoteRules.swift CCHistoryAudioRules.swift CCChatSyncRules.swift CCChatHistory.swift CCReactionRules.swift |
| `CCDeviceAuthRulesTests` | 通过（Mac） | 75 | CCDeviceAuthRules.swift |
| `CCDiagLogTests` | 通过 | 95 | CCDiagLogRules.swift CCDiagLog.swift |
| `CCDiagUploadTests` | 通过 | 30 | CCDiagLogRules.swift CCDiagUploadRules.swift |
| `CCEmojiCatalogTests` | 通过 | 10 | CCEmojiData.swift CCEmojiCatalog.swift |
| `CCExternalMicRulesTests` | 通过 | 196 | CCExternalMicRules.swift CCInputPickRules.swift CCIdleSleepPolicy.swift CCVoiceNoteRules.swift |
| `CCFaceMoodTests` | 通过 | 320 | CCPresence.swift CCFaceMood.swift |
| `CCFaceMotionTests` | 通过 | 279 | CCPresence.swift CCFaceMood.swift CCFaceMotion.swift CCFaceGrokEyes.swift CCMetalGlow.swift |
| `CCFileShareRulesTests` | 通过（Mac） | 23 | CCFileShareRules.swift CCAttachRules.swift CCChatHistory.swift CCChatText.swift CCChatSyncRules.swift CCReactionRules.swift CCLinkSafetyRules.swift CCSidebarRules.swift |
| `CCFileViewerRulesTests` | 通过 | 127 | CCFileViewerRules.swift |
| `CCFileViewerSyntaxTests` | 通过 | 175 | CCFileViewerSyntax.swift CCFileViewerRules.swift CCHighlightJS.swift |
| `CCHeadsetMuteRulesTests` | 通过 | 61 | CCHeadsetMuteRules.swift |
| `CCHistoryAudioRulesTests` | 通过 | 61 | CCHistoryAudioRules.swift CCChatSyncRules.swift CCChatHistory.swift CCReactionRules.swift |
| `CCHitRulesTests` | 通过 | 68 | CCHitRules.swift |
| `CCIdleSleepPolicyTests` | 通过 | 67 | CCIdleSleepPolicy.swift CCAttentionRules.swift |
| `CCInputLogRulesTests` | 通过 | 126 | CCInputLogRules.swift CCDiagLogRules.swift |
| `CCInputPickRulesTests` | 通过 | 146 | CCInputPickRules.swift |
| `CCLectureStageRulesTests` | 通过 | 70 | CCLectureStageRules.swift |
| `CCLiveActivityPolicyTests` | 通过 | 330 | CCPresence.swift CCFaceMood.swift CCFaceMotion.swift CCFaceGrokEyes.swift CCQuickReply.swift CCLiveActivityState.swift CCLiveActivityPolicy.swift |
| `CCLocalStackRulesTests` | 通过 | 32 | CCLocalStackRules.swift |
| `CCLocationTests` | 通过 | 31 | CCLocationRules.swift |
| `CCLookTests` | 通过 | 45 | CCLook.swift |
| `CCMacColumnsTests` | 通过 | 50 | CCMacColumns.swift |
| `CCMarkdownBlocksTests` | 通过 | 92 | CCMarkdownBlocks.swift |
| `CCMessageMenuRulesTests` | 通过 | 43 | CCMessageMenuRules.swift |
| `CCMotionCaptureTests` | 通过 | 39 | CCMotionCaptureRules.swift |
| `CCMotionPolicyTests` | 通过 | 56 | CCMotionPolicy.swift |
| `CCPTTAudioRulesTests` | 通过 | 46 | CCPTTAudioRules.swift |
| `CCPhoneTextViewTests` | 通过 | 26 | CCPhoneTextView.swift |
| `CCPlaySyncSymmetryTests` | 通过 | 2498 | CCPlaySync.swift CCPlaybackRules.swift |
| `CCPlaySyncTests` | 通过 | 154 | CCPlaySync.swift CCPlaybackRules.swift |
| `CCPlaybackPollPolicyTests` | 通过 | 40 | CCPlaybackPollPolicy.swift |
| `CCPlaybackRulesTests` | 通过 | 123 | CCPlaybackRules.swift |
| `CCPowerTestTests` | 通过 | 30 | CCPowerTest.swift |
| `CCPresenceTests` | 通过 | 52 | CCPresence.swift |
| `CCQuickReplyTests` | 通过 | 45 | CCPresence.swift CCFaceMood.swift CCQuickReply.swift |
| `CCQuoteRulesTests` | 通过 | 73 | CCQuoteRules.swift CCChatHistory.swift CCChatSyncRules.swift CCAttachRules.swift CCChatText.swift CCReactionRules.swift |
| `CCReactionRulesTests` | 通过 | 82 | CCReactionRules.swift CCSelectMenuRules.swift CCMessageMenuRules.swift CCChatSyncRules.swift CCChatHistory.swift |
| `CCReconnectPolicyTests` | 通过 | 95 | CCReconnectPolicy.swift CCPresence.swift |
| `CCReplyCacheRulesTests` | 通过 | 60 | CCReplyCacheRules.swift CCHistoryAudioRules.swift |
| `CCReplyMetaTests` | 通过 | 33 | CCReplyMeta.swift CCTurnSteps.swift CCChatSyncRules.swift CCChatHistory.swift CCReactionRules.swift |
| `CCReplyQueueRulesTests` | 通过 | 46 | CCReplyQueueRules.swift |
| `CCRoomSelectionTests` | 通过 | 26 | CCRoomSelection.swift |
| `CCSameTextTests` | 通过 | 5 | CCChatSyncRules.swift CCChatHistory.swift CCReactionRules.swift CCChatStore.swift |
| `CCSelectMenuRulesTests` | 通过 | 34 | CCSelectMenuRules.swift |
| `CCSendFeedbackRulesTests` | 通过 | 183 | CCSendFeedbackRules.swift |
| `CCSidebarRulesTests` | 通过 | 214 | CCLinkSafetyRules.swift CCSidebarRules.swift |
| `CCStatusLineTests` | 通过 | 26 | CCStatusLine.swift |
| `CCStepDetailTests` | 通过 | 56 | CCStepDetail.swift |
| `CCStepsTabsTests` | 通过 | 96 | CCTurnSteps.swift CCTermLines.swift CCStepsTabs.swift |
| `CCTermLinesTests` | 通过 | 73 | CCTurnSteps.swift CCTermLines.swift |
| `CCTextFitRulesTests` | 通过 | 63 | CCTextFitRules.swift CCBubbleWidth.swift |
| `CCTextMeasureBench` | 通过（基准程序，不计断言） | — | CCTextFitRules.swift |
| `CCTurnStepsTests` | 通过 | 77 | CCTurnSteps.swift |
| `CCTurnTitleTests` | 通过 | 70 | CCTurnTitle.swift CCTurnSteps.swift CCTermLines.swift CCChatText.swift |
| `CCVoiceBundleRulesTests` | 通过 | 30 | CCChatHistory.swift CCChatText.swift CCAttachRules.swift CCVoiceBundleRules.swift |
| `CCVoiceMeterRulesTests` | 通过 | 26 | CCVoiceMeterRules.swift |
| `CCVoiceNoteRulesTests` | 通过 | 126 | CCVoiceNoteRules.swift |
| `CCVoiceSendMarkTests` | 通过 | 58 | CCChatHistory.swift CCReactionRules.swift CCChatStore.swift |
| `CCWatchVoiceTests` | 通过 | 165 | CCVoiceNoteRules.swift CCWatchProtocol.swift |
| `CCWittyTipsTests` | 通过 | 82 | CCWittyTips.swift CCWittyTipsRules.swift |
| `CCWorkingCardRulesTests` | 通过 | 90 | CCWorkingCardRules.swift |
| `HeadGestureDetectorTests` | 通过 | 188 | HeadGestureConfig.swift HeadGestureFilters.swift HeadGestureGait.swift HeadGestureClassifier.swift HeadGestureAnswer.swift HeadGestureTelemetry.swift |
