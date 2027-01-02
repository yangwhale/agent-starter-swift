# CrabActivityShared（第 3 层）

- **放什么**：锁屏实时活动（Live Activity）的 `ActivityAttributes`、`ContentState` 与快捷回复共用规则，同时被主 App 与 `CloseCrabActivity` 扩展编译。
- **不放什么**：何时开启或更新卡片的业务决策（归 `CrabLiveActivity`）。
- **对应契约**：§2（状态快照）、§5g（快捷回复）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 3 个）：
  - `Rules/`（2）：`CCLiveActivityState.swift`、`CCQuickReply.swift`
  - `Live/`（1）：`CCLiveActivityAttributes.swift`
- **测试与检查**：相关离线测试：`Tests/CCQuickReplyTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
