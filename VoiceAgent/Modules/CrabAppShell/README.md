# CrabAppShell（第 9 层）

- **放什么**：应用装配壳：`CCRoomSlot` / `CCRooms` 多房间管理、`CloseCrabConfig`、根视图与导航、闲置休眠、用户活跃度、本地通知、系统媒体中心（Now Playing）、菜单栏与 Mac 窗口命令。
- **不放什么**：可下沉至领域层的纯业务逻辑（第 5～12 批持续瘦身）。
- **对应契约**：§1（`cc.attention`）、§0～§5 总装配入口。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 31 个）：
  - `Rules/`（4）：`CCAskNotifyPolicy.swift`、`CCAttentionRules.swift`、`CCIdleSleepPolicy.swift`、`CCMacColumns.swift`
  - `Live/`（8）：`AgentView.swift`、`CCIdleSleep.swift`、`CCRoomSlot.swift`、`CCRooms.swift`、`ControlBar.swift`、`HeadGesture/HeadGestureDetector.swift`、`LocalParticipantView.swift`、`ScreenShareView.swift`
  - `Views/`（19）：`AppView.swift`、`CCAskNotifier.swift`、`CCAttention.swift`、`CCMacCommands.swift`、`CCMacNotify.swift`、`CCMacWindowControls.swift`、`CCMenuBar.swift`、`CCNowPlaying.swift`、`CloseCrabConfig.swift`、`Environment.swift`、`Root/CCRootBanners.swift`、`Root/CCRootView.swift`、`Root/CCShell+Chrome.swift`、`Root/CCShell+Tiles.swift`、`Root/CCShell+Touch.swift`、`Root/CCShell+Wide.swift`、`StartView.swift`、`VideoDeviceSelector.swift`、`VoiceInteractionView.swift`
- **测试与检查**：相关离线测试：`Tests/CCAskNotifyPolicyTests.swift`、`Tests/CCIdleSleepPolicyTests.swift`、`Tests/CCMacColumnsTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
