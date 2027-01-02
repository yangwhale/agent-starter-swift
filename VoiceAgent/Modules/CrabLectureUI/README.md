# CrabLectureUI（第 8 层）

- **放什么**：讲课投屏画板、悬浮 HUD、可旋转全屏看图器与配套 UI。
- **不放什么**：讲课数据契约与版式规则（归 `CrabLecture`）。
- **对应契约**：§5g-3（讲课投屏 `show`）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 4 个）：
  - `Views/`（4）：`CCLectureStageView.swift`、`CCProjector.swift`、`CCRotatingViewer.swift`、`CCStageHUDView.swift`
- **测试与检查**：本模块暂无独立离线测试文件（随主工程编译与真机/界面回归验证）。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
