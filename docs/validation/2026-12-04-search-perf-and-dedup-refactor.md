# 2026-12-04 检索性能优化与公共组件去重重构验证

## 变更范围

### 1. 检索与运行时性能优化（零功能变化、保留 macOS 14–26 兼容）
- **Chrome 书签与链接补全**：[LinksProvider.swift](../../Packages/KulaCore/Sources/Search/LinksProvider.swift) 在调用 `knownSites()` 前先做单 ASCII 词校验；[ChromeBookmarks.swift](../../Packages/KulaCore/Sources/ToolService/ChromeBookmarks.swift) 按书签文件 `(path, mtime, size)` 缓存解析结果，消除每次按键全量 JSON 解析。
- **应用与快捷指令检索**：[SearchCoordinator.swift](../../Packages/KulaCore/Sources/Search/SearchCoordinator.swift) 新增 `FuzzyMatch.PreparedCandidate` 预归一化候选；[Providers.swift](../../Packages/KulaCore/Sources/Search/Providers.swift) 缓存 `PreparedIndex` 且快路径仅校验已缓存目录的 `mtime`，不再每次按键扫描目录项；[LauncherModel.swift](../../App/Sources/LauncherModel.swift) 为 `ShortcutsProvider` 增加 60s TTL 与预归一化缓存，并缓存单次 `IntentRouter.route(query)` 结果。
- **Spotlight 文件检索**：[LauncherFileSearch.swift](../../Packages/KulaCore/Sources/ToolService/LauncherFileSearch.swift) 将 `NSMetadataQuery` 迁移至独立后台 `OperationQueue` 执行，限制单次提取上限并在排序阶段使用 `Substring` 过滤，仅对最终 Top N 构造 `URL` 与路径缩写。
- **正则与语法高亮缓存**：将 [Currency.swift](../../Packages/KulaCore/Sources/DirectActions/Currency.swift)、[TimeZoneConverter.swift](../../Packages/KulaCore/Sources/DirectActions/TimeZoneConverter.swift) 与 [WebPageImageService.swift](../../Packages/KulaCore/Sources/ToolService/WebPageImageService.swift) 中的热路径 `NSRegularExpression` 提升为 `static let`；[SyntaxHighlighter.swift](../../Packages/KulaCore/Sources/ToolService/SyntaxHighlighter.swift) 缓存各语言 `SyntaxGrammar`。
- **SQLite 与剪贴板检索**：[Database.swift](../../Packages/KulaCore/Sources/LocalStore/Database.swift) 启用 `PRAGMA synchronous = NORMAL` 与 `busy_timeout = 5000`；[Schema.swift](../../Packages/KulaCore/Sources/LocalStore/Schema.swift) 新增 v8 迁移补齐 `clipboard`、`messages`、`conversations`、`executions` 索引，并增加 `LocalStore.settingsRevision` 供 [AppModel.swift](../../App/Sources/AppModel.swift) `SettingsReader` 内存缓存；[Repositories.swift](../../Packages/KulaCore/Sources/LocalStore/Repositories.swift) 缓存 `imageTitle` 的 `DateFormatter`、新增 `ClipboardStore.item(id:)` 主键查询并用 `UNION` 恢复 `clipboard_fts` 索引驱动；[ClipboardAccess.swift](../../Packages/KulaCore/Sources/ToolService/ClipboardAccess.swift) 改为图像元数据头可用性检测与 `NSCache` 文件图标缓存；[ClipboardSearch.swift](../../Packages/KulaCore/Sources/ToolService/ClipboardSearch.swift) 匹配阶段优先使用内存态 `UTType`；[ClipboardWindow.swift](../../App/Sources/ClipboardWindow.swift) 列表行截断长文本后再替换换行。
- **窗口检索与图标缓存**：[LauncherWindows.swift](../../Packages/KulaCore/Sources/ToolService/LauncherWindows.swift) 改为 `AXUIElementCopyMultipleAttributeValues` 单次 IPC 批量读取 + 8 路有界并发扫描；[LauncherRowPresentation.swift](../../Packages/KulaCore/Sources/ToolService/LauncherRowPresentation.swift) 将应用/浏览器图标缓存 TTL 提升至 300s。
- **AI 流式输出**：[AgentModel.swift](../../App/Sources/AgentModel.swift) 对 `.textDelta` 增加首 token 零延迟 + 33ms（~30Hz）帧合并刷新，并在 `.message` / `.toolCall` / `.clarification` / `finishTask` 前立即排空。

### 2. AppKit 公共组件与重复代码收口（保留 macOS 14–15 兼容分支）
- 统一 [SurfaceWindow.swift](../../App/Sources/SurfaceWindow.swift) 中的 `WindowEntranceAnimator`，移除 [MessageCalendarEditor.swift](../../App/Sources/MessageCalendarEditor.swift) 与 [ChatShareCard.swift](../../App/Sources/ChatShareCard.swift) 两份重复实现。
- 统一 [AppDialogPresenter.swift](../../App/Sources/AppDialogPresenter.swift) 中的 `AppDialogActionButton`（含 macOS 26 Glass 与 macOS 14–15 Legacy 分支），收口 [SettingsDialog.swift](../../App/Sources/SettingsDialog.swift) 与 [ChatFormView.swift](../../App/Sources/ChatFormView.swift) 的重复按钮包装。
- 在 [ChatFormView.swift](../../App/Sources/ChatFormView.swift) 抽离 `ChatFormOverlayPickerField`，收口 6 个日期/时间/区间选择器字段样板。
- 在 [AgentView.swift](../../App/Sources/AgentView.swift) 合并 `ModernTranscriptScroll` 与 `LegacyTranscriptScroll` 为单一 `CompatibleTranscriptScroll` + 平台差异 `ViewModifier`，并在 [AgentView.swift](../../App/Sources/AgentView.swift) 与 [ChatBubbleMenu.swift](../../App/Sources/ChatBubbleMenu.swift) 复用 `AppDialogWeakViewBox` / `AppDialogViewReader`。

### 3. 第二波深度去重收口（零功能变化、保留 macOS 14–26 兼容）
- 在 [ChatFormView.swift](../../App/Sources/ChatFormView.swift) 抽离 `ChatFormTimeColumnsStrip`、`chatFormTimeColumnsWidth(for:)`、`nextEndTimeCandidate` 与 `bumpedSameHourEndTime`，统一日期时间、日期时间区间、时长与时间区间 4 组弹窗的时间列渲染与结束时间递增逻辑。
- 在 [AgentView.swift](../../App/Sources/AgentView.swift) 抽离 `ChatSideIconButton` 与 `ChatBubbleSideActionShell`，合并 `AssistantSideActionBar` / `UserSideActionBar` 浮现定位壳层与按钮样式。
- 在 [ChatShareCard.swift](../../App/Sources/ChatShareCard.swift) 抽离 `FenceTracker`，消除 `stripCitations(from:)` 内重复的代码围栏状态机扫描循环。
- 在 [ChatLinkService.swift](../../Packages/KulaCore/Sources/ToolService/ChatLinkService.swift) 共享 `parseAttributes(in:decodeValues:)` 与 `decode(_:)`，移除 [WebPageImageService.swift](../../Packages/KulaCore/Sources/ToolService/WebPageImageService.swift) 中重复的属性解析、实体解码及每次调用编译的正则。

### 4. 第三波浮层事件监听与日期解析优化
- 在 [OutsideClickDismissal.swift](../../App/Sources/OutsideClickDismissal.swift) 新增 `LocalPopoverDismissMonitor`，收口 [ChatBubbleMenu.swift](../../App/Sources/ChatBubbleMenu.swift)（同时合并 `.assistantMore` / `.userMore` 定位分支）与 [AgentView.swift](../../App/Sources/AgentView.swift)（`ApprovalMenuPresentation`）中重复的本地外部点击/Esc/滚动关闭监听逻辑。
- 在 [ToolResultCard.swift](../../Packages/KulaCore/Sources/Contracts/ToolResultCard.swift) 中通过 `OSAllocatedUnfairLock` 缓存 `ISO8601DateFormatter` 实例，消除每次解析日程/提醒时间时的重复构造。

## 实际运行检查

| 检查项 | 结果 |
| --- | --- |
| `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` | 全部测试通过（含 ToolServiceTests、LocalStoreTests、SearchTests、DirectActionsTests、AdaptersTests、AgentHostTests 等所有产品） |
| `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath .build/DerivedData build` | `BUILD SUCCEEDED` |

未执行真机 UI 自动化回归与付费模型联调。
