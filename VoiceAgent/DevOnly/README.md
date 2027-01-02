# DevOnly（开发与界面测试入口）

- **放什么**：仅用于本地调试与真机 XCUITest 界面回归的测试入口页、启动路由与探针标记（`-ccUITest YES`）。
- **不放什么**：正式用户路径的业务逻辑或通用组件。
- **文件**（共 4 个）：`CCLaunchRoot.swift`、`CCSpikeMarker.swift`、`CCUITestResponderProbe.swift`、`CCUITestScreen.swift`。
- **跑法**：见 `Tests/README.md`「界面回归」一节与 `UITests/run-iphone.sh`。
