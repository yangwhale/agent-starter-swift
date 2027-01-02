# CrabPlayback（第 4 层）

- **放什么**：回复语音在本机的缓存、队列、播放、跨端播放状态同步、直播时移缓冲、历史音频补拉与锁屏遥控指令处理。
- **不放什么**：锁屏卡片、手表或系统媒体中心的展示逻辑（计划于第 9 批 R11 改为订阅）。
- **对应契约**：§1（播放控制 RPC）、§5b（历史音频）、§3（播放同步数据消息）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 14 个）：
  - `Rules/`（6）：`CCHistoryAudioRules.swift`、`CCPlaySync.swift`、`CCPlaybackPollPolicy.swift`、`CCPlaybackRules.swift`、`CCReplyCacheRules.swift`、`CCReplyQueueRules.swift`
  - `Live/`（6）：`CCHistoryAudio.swift`、`CCLocalReplyPlayer.swift`、`CCPlaySyncDriver.swift`、`CCPlaybackRemote.swift`、`CCReplyAudioStore.swift`、`CCReplyQueue.swift`
  - `Views/`（2）：`CCLiveTimeshift.swift`、`CCPlaybackBar.swift`
- **测试与检查**：相关离线测试：`Tests/CCHistoryAudioRulesTests.swift`、`Tests/CCPlaySyncSymmetryTests.swift`、`Tests/CCPlaySyncTests.swift`、`Tests/CCPlaybackPollPolicyTests.swift`、`Tests/CCPlaybackRulesTests.swift`、`Tests/CCReplyCacheRulesTests.swift`、`Tests/CCReplyQueueRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
