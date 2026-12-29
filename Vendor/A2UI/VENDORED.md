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

所有上游功能改动均通过 opt-in SwiftUI `EnvironmentValues` 控制（默认值与上游 0.14.0 行为完全一致，不影响上游组件默认语义）：

- **新增辅助文件（4 个，位于 `a2ui/Sources/BasicCatalogSwiftUI/`）**：
  - `A2UIInlineEnvironment.swift`：定义六个 opt-in 环境值：`a2uiInlineVerticalList`（默认 `false`）、`a2uiAlignRowGrid`（默认 `false`）、`a2uiCaptionItalic`（默认 `true`）、`a2uiLazyMediaLoading`（默认 `false`）、`a2uiModalPresenter`（默认 `nil`）、`a2uiHostManagedAudio`（默认 `false`）。
  - `A2UITableGrid.swift`：把连续的等列数 `Row`（可夹 `Divider`）画成一张列对齐的表。三种列宽按顺序试，放得下就用：按 `weight` 分配 → 首列按内容、其余列均分 → 每列按内容；都放不下才横向滚动。
  - `A2UICachedImage.swift`：`NSCache` 内存图片缓存与远程图片加载视图，避免 `LazyVStack` 滚动复用时 `AsyncImage` 反复重载与高度跳动。
  - `A2UIPlayerLayerView.swift`：只用 `AVPlayerLayer` 的视频画面，外加点一下播放 / 暂停和一条细进度条（复用 `A2UIAudioPlayerModel`）。
    为什么不用系统控件：macOS 上 `VideoPlayer` 放在 `LazyVStack` 里滚动，会在布局过程中反复让窗口约束失效，主线程一次卡住几秒，
    次数超过窗口视图数时 AppKit 抛「more Update Constraints in Window passes than there are views」直接闪退；裸的 `AVPlayerView` 也会卡近 1 秒。
- **上游文件最小补丁（9 处，位于 `a2ui/Sources/BasicCatalogSwiftUI/`）**：
  - `A2UIList.swift`：当 `a2uiInlineVerticalList == true` 时，竖向 `List` 直接用 `VStack` 撑满自然高度，不套 `ScrollView(.vertical)`，避免聊天行内塌高与吞掉外层滚轮事件。
  - `A2UITabs.swift`：当 `a2uiInlineVerticalList == true` 时，标签栏改用 `ViewThatFits(in: .horizontal)`，放得下时不套 `ScrollView(.horizontal)`，避免表头区域拦截外层纵向滚轮。
  - `A2UIText.swift`：`caption` 变体改用 `.italic(captionItalic)`，允许在中文界面关闭伪斜体。
  - `A2UIColumn.swift`：当 `a2uiAlignRowGrid == true` 时，把连续 2 行及以上、列数相同（≥2）的 `Row`/`Divider` 片段交给 `A2UITableGrid` 做列宽对齐与窄屏横向滚动。
  - `A2UIVideo.swift`：当 `a2uiLazyMediaLoading == true` 时，先画固定 220pt 高的占位，点了才建播放器，并改用上面的 `A2UIInlineVideo`；滚出视野即释放。关着时走上游原来的 `VideoPlayer`。
  - `A2UIAudioPlayer.swift`：当 `a2uiLazyMediaLoading == true` 时，不在 `onAppear` 中提前创建 `AVPlayer` 与周期观察者，改为首次点击播放时按需加载。
  - `A2UIImage.swift`：当 `a2uiLazyMediaLoading == true` 时，改用 `A2UICachedRemoteImageView` 走内存缓存，并为 `mediumFeature` 设定 280pt 上限与连续圆角，防止滚动复用时反复闪烁和高度跳动。
  - `A2UIModal.swift`：打开前先问 `a2uiModalPresenter`，宿主自己接了（Mac 投屏卡「放大看」开可调大小的窗口）就不弹 sheet；没设时照旧。
  - `A2UIAudioPlayerModel.swift`：加 `load(fileURL:)`（宿主自己解析出来的本地文件，加载完就显示总时长）、`pause()`、`onPlay`；`isPlaying` 对外可读、`togglePlay()` 对外可调。`A2UIAudioPlayer.swift` 在 `a2uiHostManagedAudio == true` 时不自己加载、消失时不停播，播放器归宿主管（滚出屏幕、卡片更新都接着放）。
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
