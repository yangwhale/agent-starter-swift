# CrabLocation（第 5 层）

- **放什么**：位置权限、定位采样规则与上报控制器。
- **不放什么**：聊天界面与房间生命周期管理。
- **对应契约**：§1（`cc.loc` 位置 RPC）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 2 个）：
  - `Rules/`（1）：`CCLocationRules.swift`
  - `Views/`（1）：`CCLocation.swift`
- **测试与检查**：相关离线测试：`Tests/CCLocationTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
