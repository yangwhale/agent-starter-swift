# CrabVoiceInput（第 5 层）

- **放什么**：按住说话入口条与录音器、外接麦克风物理静音键触发、AirPods 耳机静音手势触发与语音分片打包。
- **不放什么**：底层 `AVAudioSession` 类别切换与让麦（归 `CrabAudio`）。
- **对应契约**：§3c（`cc.voice` 字节流）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 8 个）：
  - `Rules/`（3）：`CCExternalMicRules.swift`、`CCHeadsetMuteRules.swift`、`CCVoiceBundleRules.swift`
  - `Live/`（2）：`CCExternalMic.swift`、`CCVoiceClips.swift`
  - `Views/`（3）：`CCHeadsetMute.swift`、`CCHoldToTalk.swift`、`CCVoiceNote.swift`
- **测试与检查**：相关离线测试：`Tests/CCExternalMicRulesTests.swift`、`Tests/CCHeadsetMuteRulesTests.swift`、`Tests/CCVoiceBundleRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
