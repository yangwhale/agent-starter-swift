# CrabDiagnostics（第 8 层）

- **放什么**：诊断日志页面与上传、外设输入探针、头部运动采样录制与电量/性能计数器。
- **不放什么**：日常聊天与音频主链路状态。
- **对应契约**：§3b（`cc.diag` 诊断日志流）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 9 个）：
  - `Rules/`（3）：`CCDiagUploadRules.swift`、`CCInputLogRules.swift`、`CCMotionCaptureRules.swift`
  - `Views/`（6）：`CCDiagLogApp.swift`、`CCDiagUpload.swift`、`CCDiagnostics.swift`、`CCInputProbe.swift`、`CCMotionCapture.swift`、`CCPowerMeter.swift`
- **测试与检查**：相关离线测试：`Tests/CCDiagUploadTests.swift`、`Tests/CCInputLogRulesTests.swift`、`Tests/CCMotionCaptureTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
