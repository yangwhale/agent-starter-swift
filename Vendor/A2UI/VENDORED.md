# Vendored A2UI Swift Renderer & Runtime Dependencies

本目录包含原样引入（vendored）的官方 Google A2UI SwiftUI 渲染器及其运行时必需依赖，不通过 SwiftPM 解析，以 Xcode 原生静态库 target 方式直接编入 App，避免在受管控 macOS 上生成 SwiftPM `*-manifest` 及构建期插件可执行文件。

## 上游来源与锁定版本

1. **a2ui-project/a2ui**
   - 仓库：`https://github.com/a2ui-project/a2ui`
   - 版本 / Tag：`v0.14.0+swift`
   - Commit：`bce719f454de76b5d2c9108f2eb76b180088e9ce`
   - 许可证：Apache-2.0（原样保留于 `LICENSE` 与 `a2ui/LICENSE`；上游该版本根目录无 `NOTICE` 文件）
   - 拷贝目录（5 个运行时模块）：
     - `swift/core/Sources/A2UIJSON` -> `a2ui/Sources/A2UIJSON`
     - `swift/core/Sources/A2UICore` -> `a2ui/Sources/A2UICore`
     - `swift/core/Sources/BasicCatalog` -> `a2ui/Sources/BasicCatalog`（含 `Resources/PluralCategories.stringsdict`）
     - `swift/swiftui/Sources/A2UISwiftUI` -> `a2ui/Sources/A2UISwiftUI`
     - `swift/swiftui/Sources/BasicCatalog` -> `a2ui/Sources/BasicCatalogSwiftUI`
   - 构建期生成文件（由上游同提交自带的 `swift/core/Tools/A2UISchemaGeneratorCore/A2UISchemaGenerator.swift` 针对 `specification/` 与 `catalogs/` 原样生成，未做手工修改）：
     - `a2ui/Sources/A2UIJSON/GeneratedA2UIJSONSchemas.swift`
     - `a2ui/Sources/BasicCatalog/GeneratedBasicCatalogComponents.swift`

2. **ajevans99/swift-json-schema**（A2UI 运行时直接依赖）
   - 仓库：`https://github.com/ajevans99/swift-json-schema`
   - 版本 / Tag：`v0.13.2`（满足 A2UI `Package.swift` 的 `.upToNextMinor(from: "0.13.1")`）
   - Commit：`c0a9375ea9cd3fd47d875c98ed7f027ea61c03cb`
   - 许可证：MIT（原样保留于 `swift-json-schema/LICENSE`）
   - 拷贝目录（仅运行时模块，不含宏 / 测试 / 文档依赖）：
     - `Sources/OrderedJSON` -> `swift-json-schema/Sources/OrderedJSON`
     - `Sources/JSONSchema` -> `swift-json-schema/Sources/JSONSchema`（含 `Resources/draft2020-12/` 元 schema）

3. **apple/swift-collections**（`swift-json-schema` 运行时传递依赖）
   - 仓库：`https://github.com/apple/swift-collections`
   - 版本 / Tag：`1.1.4`（满足 `from: "1.1.0"`）
   - Commit：`671108c96644956dddcd89dd59c203dcdb36cec7`
   - 许可证：Apache-2.0（原样保留于 `swift-collections/LICENSE.txt`）
   - 拷贝目录（按其 `Package.swift` 排除 `.gyb` 模板与 `CMakeLists.txt`）：
     - `Sources/InternalCollectionsUtilities` -> `swift-collections/Sources/InternalCollectionsUtilities`
     - `Sources/OrderedCollections` -> `swift-collections/Sources/OrderedCollections`

> 上游非运行时依赖（`Yams`、`swift-syntax`、`swift-docc-plugin`、`swift-snapshot-testing` 等仅用于单测/文档/宏）未引入。

## 本地改动

- **上游源码本地改动：零**（所有来自上述三个仓库的 `.swift` 与资源文件均逐字节原样保留）。
- **外部桥接文件（1 个，位于 `Shims/`，不修改上游文件）**：
  - `Shims/BasicCatalogBundleShim.swift`：为脱离 SwiftPM 编译的 `BasicCatalog` 静态库 target 提供 `Bundle.module` 静态属性指向 `.main`（仅用于读取 `PluralCategories.stringsdict`）。

## 升级与同步步骤

1. 在临时目录浅克隆目标版本的三个上游仓库（锁定精确 tag，先核对上游 `Package.swift` 中依赖版本范围是否变化）。
2. 清空并重新拷贝上述 9 个 `Sources/` 目录与对应 `LICENSE` / `NOTICE` 文件到 `Vendor/A2UI/`（`swift-collections` 仍排除 `*.gyb` 和 `CMakeLists.txt`；`swift-json-schema` 排除 `*.docc`）。
3. 使用新版本 `a2ui` 自带的 `A2UISchemaGenerator` 重新生成两个 schema 文件：
   - 对 `A2UIJSON` 生成 `a2ui/Sources/A2UIJSON/GeneratedA2UIJSONSchemas.swift`
   - 对 `BasicCatalog` 生成 `a2ui/Sources/BasicCatalog/GeneratedBasicCatalogComponents.swift`
   - 在受 Santa Lockdown 管控的 macOS 上，可通过 `xcrun swift` 解释执行 `A2UISchemaGenerator.swift`（无需落地可执行文件），或在 Linux / CI 的 Swift 工具链上运行。
4. 更新本文件中的 tag / commit 记录；因 Xcode 静态库 target 使用目录同步组（`PBXFileSystemSynchronizedRootGroup`），除非上游新增或改名模块，否则无需手工逐个调整 `project.pbxproj` 中的文件列表。
5. 运行 macOS（以及后续 iOS）`xcodebuild` 编译并验证 A2UI 渲染与动作回传后提交。
