# CrabVoiceCore（第 1 层）

- **放什么**：按住说话的状态机、音量表与音频边界判定、发送反馈文案，以及手表与手机之间的语音消息协议。
- **不放什么**：真实录音采集、AVFoundation 会话或 LiveKit 传输。
- **对应契约**：§3c（`cc.voice` 字节流主题与大小限制）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 5 个）：
  - `Rules/`（5）：`CCPTTAudioRules.swift`、`CCSendFeedbackRules.swift`、`CCVoiceMeterRules.swift`、`CCVoiceNoteRules.swift`、`CCWatchProtocol.swift`
- **测试与检查**：相关离线测试：`Tests/CCPTTAudioRulesTests.swift`、`Tests/CCSendFeedbackRulesTests.swift`、`Tests/CCVoiceMeterRulesTests.swift`、`Tests/CCVoiceNoteRulesTests.swift`、`Tests/CCWatchVoiceTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
