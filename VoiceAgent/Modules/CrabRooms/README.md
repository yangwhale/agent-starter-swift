# CrabRooms（第 5 层）

- **放什么**：房间目录拉取与缓存、房间勾选与排序、bot 名片（头像 / 显示名 / 音色 / 讲课模式）同步、在线/忙碌状态与本地一键版自动发现。
- **不放什么**：LiveKit 连接建立与底层重连（归 `CrabTransport`）。
- **对应契约**：§2（参与者属性）、§5f（`cc.profile.set` 名片）、§5h（本地一键版发现）、`/api/rooms`。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 9 个）：
  - `Live/`（3）：`CCBotProfileSync.swift`、`CCBotStatus.swift`、`CCLocalStack.swift`
  - `Rules/`（3）：`CCBotProfileRules.swift`、`CCLocalStackRules.swift`、`CCRoomSelection.swift`
  - `Views/`（3）：`CCBotIdentity.swift`、`CCRoomDirectory.swift`、`CCRoomIcons.swift`
- **测试与检查**：相关离线测试：`Tests/CCBotProfileRulesTests.swift`、`Tests/CCLocalStackRulesTests.swift`、`Tests/CCRoomSelectionTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
