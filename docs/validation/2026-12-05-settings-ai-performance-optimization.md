# 2026-12-05 设置与 AI 窗口首开及滚动性能优化验证

## 变更范围

### 1. Markdown 与 TextKit 渲染减重（[ChatMarkdownView.swift](../../App/Sources/ChatMarkdownView.swift)）
- 新增 `@MainActor` `ChatMarkdownCache`，缓存 `galleryParts`、`MarkdownContent`（跳过重建时的 `cmark` AST 重复解析）、`AttributedString` 行内 Markdown 解析结果以及 `ChatListBullet` 附件。
- 新增单例 `ChatInlineTextMeasurer`，将原本每个 `ChatInlineNativeText` 独立持有的测量用 `NSTextStorage + NSLayoutManager + NSTextContainer` 收口为全局共享测量管线，并按 `RenderKey` 缓存构建好的 `NSAttributedString` 与尺寸/基线测量结果，消除双份 TextKit 栈分配与滚动重建时的重复排版。
- 新增 `ChatSourceTextViewPool`（上限 96），在 `dismantleNSView` 时清理状态并回收 `ChatSourceTextView`，在 `makeNSView` 时直接复用。
- 将标题前缀剥离与引用前后空白清理从 `.regularExpression` 改为纯 Swift 扫描；无链接/图片标记时跳过 `sources` 与 `imageURLs` 扫描。
- 为 `ChatTableScrollMonitor.handle(_:)` 增加窗口坐标包围盒预检，非表格区域滚动不再每次触发整棵视图树 `hitTest`。

### 2. AI 窗口首开与滚动优化（[AgentView.swift](../../App/Sources/AgentView.swift)、[AgentModel.swift](../../App/Sources/AgentModel.swift)）
- 将 `AgentModel.seedSourcePreviews(for:)` 移至 `Task.detached(priority: .userInitiated)` 执行，避免打开/翻页时在主线程同步扫描历史网页工具执行记录。
- 在 `TranscriptViewport` 中新增弱引用标记注册表（`TranscriptMarkerNSView`），使 `captureVisibleAnchors`、`resolveAnchorView` 与 `findReply` 优先 O(1) 命中，避免递归遍历数百个 `NSView`。
- 将 `TranscriptGroupWindow` 中对 `scrollActivity?.isScrolling` 的订阅拆入 `TranscriptGroupCollapseObserver`，仅在 `!pinned && near && placement.zone == 2` 时挂载，消除起停滚动时全量分组同时失效与任务重建风暴。
- 调整 `ChatBubbleSideActionShell.isVisible` 短路顺序，先判断 `hoverState.bubbleHovered || rowHovering`，未悬停气泡不再订阅 `scrollActivity?.isScrolling`。
- 将 `ResponseGroupView` 中的 `ChatShareTurnText.merged(from:)` 提升为每组计算一次；`alignTranscriptContent` 在布局与滚动位置连续稳定 4 帧后提前退出轮询。
- 在 `AgentWindowController` 中抽离 `ensureWindow()` 并新增 `prewarmIfNeeded()`，仅在离屏预建窗口层级，不改变 `isVisible` 状态。

### 3. 设置窗口冷启动与预热（[AgentCardMetalView.swift](../../App/Sources/AgentCardMetalView.swift)、[SettingsView.swift](../../App/Sources/SettingsView.swift)、[SettingsWindow.swift](../../App/Sources/SettingsWindow.swift)、[LaunchAtLogin.swift](../../Packages/KulaCore/Sources/ToolService/LaunchAtLogin.swift)、[AskyApp.swift](../../App/Sources/AskyApp.swift)）
- 将 `AgentCardMetalPipeline` 的 Metal Shader 编译改为异步回调（`device.makeLibrary(source:options:completionHandler:)` + `makeRenderPipelineState`），编译完成后通知已挂载视图立即绘制，并提供 `warmUp()` 预编译入口。
- 在 `ToolService` 中新增 `nonisolated static func queryLaunchAtLoginStatus()`，`GeneralSettings` 改为后台异步查询登录项状态并缓存最新值，避免主线程同步 `SMAppService` XPC。
- 在 `SettingsWindowController` 新增离屏 `prewarmIfNeeded()`；在 `AskyApp` 启动完成并空闲 1.5s 后依次预热 Metal Shader、设置窗口与 AI 窗口。

## 基准对比（Debug 构建，同机同数据）

| 指标 | 优化前 | 优化后 | 变化 |
| --- | --- | --- | --- |
| 首次打开设置窗口（空闲预热后 / 未预热冷开） | `229.5ms` | `9.3ms` / `132.0ms` | 预热后 **24.7x**（冷开 **1.74x**） |
| 切换设置「智能体」页（含 Metal 卡片） | `281.8ms` | `66.8ms` | **4.2x** |
| 首次打开 AI 窗口（40 条富 Markdown，预热后 / 冷开） | `428.9ms` | `17.4ms` / `376.0ms` | 预热后 **24.6x** |
| AI 滚动慢帧比例（`>16.7ms`，120 条消息） | `126 / 326`（38.7%） | `23 / 377`（6.1%） | 慢帧率 **-84%（6.3x）** |
| AI 滚动峰值帧耗时（`max`） | `90.49ms` | `48.04ms` | **-47%（1.88x）** |
| AI 滚动单次滚轮事件耗时（`p50 / p95`） | `0.02ms / 0.04ms` | `0.01ms / 0.02ms` | **2.0x** |
| AI 滚动活跃视图数（`NSView / NSTextView / TrackingArea`） | `930 / 162 / 103` | `757 / 125 / 81` | **-19% ~ -23%** |

## 实际运行检查

| 检查项 | 结果 |
| --- | --- |
| `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` | 通过（92 tests / 16 suites） |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build` | `BUILD SUCCEEDED` |
| `AgentReplyRegression --first-open-stability` | 通过（short-rich & long-rich，active=false/true 全部 `drift=0.0`） |
| `AgentReplyRegression --window-presentation` | 通过 |
| `AgentReplyRegression --restored-transcript`（含 `--restored-long-reply`） | 通过（`gap=0.0`） |
| `AgentReplyRegression --scroll-stability` | 通过（`maxInFlightDrift=0.0`，`maxFrameGap=147.3ms`） |
| `AgentReplyRegression --paging` | 通过 |
| `AgentReplyRegression --scroll-perf` | 通过（`p50=13.33ms, p95=19.24ms, max=48.04ms, >16.7ms=23`） |
