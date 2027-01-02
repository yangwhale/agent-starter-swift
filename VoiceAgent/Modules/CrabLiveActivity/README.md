# CrabLiveActivity（第 5 层）

- **放什么**：主 App 侧控制锁屏实时活动开/关/续期/节流的策略与控制器。
- **不放什么**：扩展侧视图与共享结构体定义（归 `CrabActivityShared` 与 `CloseCrabActivity`）。
- **对应契约**：§2（参与者属性状态）、§5g（等你回话快捷回复）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 2 个）：
  - `Rules/`（1）：`CCLiveActivityPolicy.swift`
  - `Views/`（1）：`CCLiveActivity.swift`
- **测试与检查**：相关离线测试：`Tests/CCLiveActivityPolicyTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
