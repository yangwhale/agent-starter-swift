# CrabRoomList（第 8 层）

- **放什么**：房间列表、侧边抽屉与平铺行视图（iOS / macOS）。
- **不放什么**：房间目录拉取、名片同步与连接管理（归 `CrabRooms` / `CrabTransport`）。
- **对应契约**：§5f（名片展示）、§5h（本地房间展示）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 6 个）：
  - `Views/`（6）：`CCChatListView.swift`、`CCIconPickerSheet.swift`、`CCRoomList.swift`、`CCRoomListView.swift`、`CCRoomTileRow.swift`、`macOS/CCMacChatList.swift`
- **测试与检查**：本模块暂无独立离线测试文件（随主工程编译与真机/界面回归验证）。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
