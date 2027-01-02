# CrabAudio（第 3 层）

- **放什么**：`AVAudioSession` 策略与恢复、输入设备选择、后台麦克风、Mac 放麦、按住说话暂停协调、音频输出、提示音与音量柱视图。
- **不放什么**：具体某一个播放器的内部播放队列（计划于第 10 批 R3 改为登记制）。
- **对应契约**：无直接跨端契约（本地音频会话与硬件路由）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 15 个）：
  - `Rules/`（3）：`CCAudioRecoveryRules.swift`、`CCInputPickRules.swift`、`CCPTTPause.swift`
  - `Live/`（3）：`CCBackgroundMic.swift`、`CCMacMicRelease.swift`、`CCPTTSound.swift`
  - `Views/`（9）：`CCAudioOutput.swift`、`CCAudioSessionPolicy+Observer.swift`、`CCAudioSessionPolicy+PushToTalk.swift`、`CCAudioSessionPolicy+Recovery.swift`、`CCAudioSessionPolicy+Yield.swift`、`CCAudioSessionPolicy.swift`、`CCSendFeedback.swift`、`CCVoiceBars.swift`、`CCVoiceModeControl.swift`
- **测试与检查**：相关离线测试：`Tests/CCAudioRecoveryRulesTests.swift`、`Tests/CCInputPickRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
