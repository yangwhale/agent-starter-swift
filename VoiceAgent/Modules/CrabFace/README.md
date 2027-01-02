# CrabFace（第 2 层）

- **放什么**：bot 活脸的心情推导、帧动画引擎（含胶囊与 grok 皮肤）、矢量绘制与状态边沿提示音。
- **不放什么**：读取房间连接或业务聊天记录（供主 App 与锁屏扩展共用）。
- **对应契约**：无直接跨端契约（输入由 `CCPresence` 与状态快照推导）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 6 个）：
  - `Rules/`（3）：`CCFaceGrokEyes.swift`、`CCFaceMood.swift`、`CCFaceMotion.swift`
  - `Views/`（3）：`CCFaceChime.swift`、`CCFaceGlyph.swift`、`CCFaceView.swift`
- **测试与检查**：相关离线测试：`Tests/CCFaceMoodTests.swift`、`Tests/CCFaceMotionTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
