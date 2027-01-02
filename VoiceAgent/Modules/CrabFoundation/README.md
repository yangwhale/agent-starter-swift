# CrabFoundation（第 0 层）

- **放什么**：诊断日志落盘与凭据脱敏、启动参数（`CCPowerTest`）、`CCStore` 持久化（UserDefaults / Keychain）与耗时打点等通用基础工具。
- **不放什么**：具体业务功能的键名、枚举或界面代码（R2 之后键名下放各业务模块）。
- **对应契约**：无直接跨端契约（提供本地基础能力）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 8 个）：
  - `Rules/`（8）：`CCDiagLog.swift`、`CCDiagLogRules.swift`、`CCLinkSafetyRules.swift`、`CCPTTTrace.swift`、`CCPowerCount.swift`、`CCPowerMach.swift`、`CCPowerTest.swift`、`CCStore.swift`
- **测试与检查**：相关离线测试：`Tests/CCDiagLogTests.swift`、`Tests/CCPowerTestTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
