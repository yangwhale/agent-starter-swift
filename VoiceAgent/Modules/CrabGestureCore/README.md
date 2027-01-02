# CrabGestureCore（第 1 层）

- **放什么**：头部手势（点头 / 摇头 / 画圈）的传感器滤波、步态判断、分类器与答题状态机（当前 `HeadGestureDetector.swift` 含运行时，计划于第 6 批拆出纯规则与壳层运行时）。
- **不放什么**：播放器控制、按住说话与业务房间调度（拆分后剥离）。
- **对应契约**：无直接跨端契约（触发结果经 A2UI `cc.ui.action` `gesture` 字段上报，见 §5g）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 7 个）：
  - `Rules/`（6）：`HeadGestureAnswer.swift`、`HeadGestureClassifier.swift`、`HeadGestureConfig.swift`、`HeadGestureFilters.swift`、`HeadGestureGait.swift`、`HeadGestureTelemetry.swift`
  - `Views/`（1）：`HeadGestureDetector.swift`
- **测试与检查**：相关离线测试：`Tests/HeadGestureDetectorTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
