# CrabDesign（第 1 层）

- **放什么**：颜色原语、字号排版、间距布局、按钮与表面样式、触感反馈、背景与动效策略、在线状态圆点、通用看图缩放与错误/加载小件。
- **不放什么**：读取房间状态、用户配置或依赖 LiveKit 会话。
- **对应契约**：无直接跨端契约（供主 App 与锁屏扩展共用）。（见 CloseCrab 仓库 `docs/livekit-cross-end-contract.md`）
- **文件与入口**（共 29 个）：
  - `Live/`（1）：`CCFileImageCache.swift`
  - `Rules/`（6）：`CCChatTime.swift`、`CCHitRules.swift`、`CCLook.swift`、`CCMotionPolicy.swift`、`CCPresence.swift`、`CCWindowID.swift`
  - `Views/`（22）：`CCBackdrop.swift`、`CCChatType.swift`、`CCColorPrimitives.swift`、`CCHaptics.swift`、`CCHitArea.swift`、`CCLayout.swift`、`CCLineReveal.swift`、`CCMacLook.swift`、`CCMetalGlow.swift`、`CCNavigationEnv.swift`、`CCPresenceDotView.swift`、`CCRenderGate.swift`、`CCTheme.swift`、`CCTileConnector.swift`、`CCTouchPad.swift`、`CCTypography.swift`、`CCZoomImage.swift`、`Chat/CCChatLook.swift`、`ErrorView.swift`、`Spinner.swift`、`Style.swift`、`macOS/CCMacFlat.swift`
- **测试与检查**：相关离线测试：`Tests/CCHitRulesTests.swift`、`Tests/CCLookTests.swift`、`Tests/CCMotionPolicyTests.swift`、`Tests/CCPresenceTests.swift`。
  - 全量离线测试：`python3 tools/run-offline-tests.py`
  - 纯逻辑类型检查：`tools/typecheck-rules.sh`
  - 分层依赖检查：`python3 tools/arch-deps.py check`
