# CrabSettings（第 8 层）

- **放什么**：设置页与子页、配置展示协调器、App 内二维码扫码配对页与音色选择弹窗。
- **不放什么**：底层持久化读写（归 `CrabFoundation` `CCStore`）与签名校验（归 `CrabContract`）。
- **对应契约**：§5f（音色设置）、§5i（按设备签发配对）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 10 个）：
  - `Views/`（10）：`CCPairQRScannerView.swift`、`CCSettingsPresenter.swift`、`CCVoicePickerSheet.swift`、`CloseCrabSettingsView.swift`、`Sections/CCAdvancedSection.swift`、`Sections/CCAppearanceSection.swift`、`Sections/CCConnectionSection.swift`、`Sections/CCIdleSleepSection.swift`、`Sections/CCSettingsHome.swift`、`Sections/CCSoundSection.swift`
- **测试与检查**：本模块暂无独立离线测试文件（随主工程编译与真机/界面回归验证）。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
