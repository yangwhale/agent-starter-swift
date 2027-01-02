# CrabTransport（第 2 层）

- **放什么**：取票数据源（`CloseCrabTokenSource`）、断线重连与探活策略、音频发布选项与麦克风策略。
- **不放什么**：具体业务 RPC 的载荷与界面展示。
- **对应契约**：§0（`cc.contract_version`）、§5i（`/api/token`）、§2（参与者属性）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 6 个）：
  - `Rules/`（1）：`CCReconnectPolicy.swift`
  - `Live/`（3）：`CCRoomConnection.swift`、`CloseCrabTokenSource.swift`、`Session+CloseCrab.swift`
  - `Views/`（2）：`AudioOptions.swift`、`CCMicPolicy.swift`
- **测试与检查**：相关离线测试：`Tests/CCReconnectPolicyTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
