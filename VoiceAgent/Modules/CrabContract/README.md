# CrabContract（第 1 层）

- **放什么**：与服务端约定的跨端名称、请求地址拼装、按设备签发校验与签名规则（`device_hmac`）、回复元数据与状态行解析。
- **不放什么**：何时发送、发给谁以及网络会话管理。
- **对应契约**：§0（版本与正本）、§5i（按设备签发取票）、§接口总表。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 7 个）：
  - `Rules/`（7）：`CCContract.swift`、`CCDeviceAuthRules.swift`、`CCEndpoint.swift`、`CCReplyMeta.swift`、`CCSlashCommandRules.swift`、`CCStatusLine.swift`、`CCTokenError.swift`
- **测试与检查**：相关离线测试：`Tests/CCDeviceAuthRulesTests.swift`、`Tests/CCReplyMetaTests.swift`、`Tests/CCContractTests.swift`、`Tests/CCSlashCommandRulesTests.swift`、`Tests/CCStatusLineTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
