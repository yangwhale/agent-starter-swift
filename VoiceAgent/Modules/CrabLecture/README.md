# CrabLecture（第 5 层）

- **放什么**：讲课画板与多媒体投屏的状态模型、版式规则与高亮进度。
- **不放什么**：具体投屏画板界面（归 `CrabLectureUI`）。
- **对应契约**：§5g-3（讲课投屏 `show` 与 `cc-file://`）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 2 个）：
  - `Rules/`（1）：`CCLectureStageRules.swift`
  - `Live/`（1）：`CCLectureStageModel.swift`
- **测试与检查**：相关离线测试：`Tests/CCLectureStageRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
