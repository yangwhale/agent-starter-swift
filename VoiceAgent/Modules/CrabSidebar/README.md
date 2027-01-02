# CrabSidebar（第 8 层）

- **放什么**：右侧边栏容器、内容路由、状态仓库与分栏布局规则（iPad / macOS）。
- **不放什么**：具体附件预览实现（归 `CrabFiles`）或步骤页实现（归 `CrabChatUI`）。
- **对应契约**：无直接跨端契约（界面容器层）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 4 个）：
  - `Rules/`（1）：`CCSidebarRules.swift`
  - `Views/`（3）：`CCSidebarContent.swift`、`CCSidebarHost.swift`、`CCSidebarStore.swift`
- **测试与检查**：相关离线测试：`Tests/CCSidebarRulesTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
