# CrabWatchLink（第 5 层）

- **放什么**：iPhone 与 Apple Watch 之间的 WatchConnectivity 桥接：状态同步、选项推送、遥控转发与手表录音接收。
- **不放什么**：手表端协议定义（归 `CrabVoiceCore`）与手表界面（归 `CloseCrabWatch`）。
- **对应契约**：无直接跨端服务端契约（复用 `CrabVoiceCore` 与播放/语音输入入口）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 1 个）：
  - `Live/`（1）：`CCWatchLink.swift`
- **测试与检查**：本模块暂无独立离线测试文件（随主工程编译与真机/界面回归验证）。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
