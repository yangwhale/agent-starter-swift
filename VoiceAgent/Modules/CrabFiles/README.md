# CrabFiles（第 5 层）

- **放什么**：图片与附件的选取、压缩、上传、下载缓存、查看器、语法高亮/Markdown 渲染与分享规则。
- **不放什么**：聊天气泡的布局与消息列表状态。
- **对应契约**：§1（`cc.file.get`）、§3c（`cc.file.up` / `cc.post`）、§5c（图片和文件）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 12 个）：
  - `Live/`（1）：`CCAttachSender.swift`
  - `Rules/`（6）：`CCAttachImage.swift`、`CCFileShareRules.swift`、`CCFileViewerRules.swift`、`CCFileViewerSyntax.swift`、`CCHighlightJS.swift`、`CCMarkedJS.swift`
  - `Views/`（5）：`CCAttachViews.swift`、`CCFileShare.swift`、`CCFileStore.swift`、`CCFileViewer.swift`、`macOS/CCQuickLookView.swift`
- **测试与检查**：相关离线测试：`Tests/CCFileShareRulesTests.swift`、`Tests/CCFileViewerRulesTests.swift`、`Tests/CCFileViewerSyntaxTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
