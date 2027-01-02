# CrabCards（第 6 层）

- **放什么**：A2UI Surface 仓库、主题适配、卡片内图片/外链图缩放缓存/音频/视频媒体组件与本地样例卡片。
- **不放什么**：聊天列表行容器（归 `CrabChatUI`）与 `Vendor/A2UI/` 官方渲染器源码。
- **对应契约**：§1（`cc.ui.action`）、§5g（A2UI 卡片与场景卡）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 6 个）：
  - `Live/`（1）：`CCUISurfaceStore.swift`
  - `Rules/`（2）：`CCA2UIRemoteImageRules.swift`、`CCUIMockCards.swift`
  - `Views/`（3）：`CCA2UIFileMedia.swift`、`CCA2UITheme.swift`、`CCCardAudio.swift`
- **测试与检查**：相关离线测试：`Tests/CCA2UIRemoteImageRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
