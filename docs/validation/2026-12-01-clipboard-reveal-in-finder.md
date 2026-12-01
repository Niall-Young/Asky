# 剪贴板本地文件在访达中显示与统一 `⌘ F` 快捷键验证（2026-12-01）

## 改动范围
- `Packages/KulaCore/Sources/ToolService/LauncherIcons.swift`：新增 `ToolService.revealInFinder(_ urls: [URL])`，支持单文件与多文件在访达中选中定位。
- `Packages/KulaCore/Sources/ToolService/ClipboardAccess.swift`、`Packages/KulaCore/Sources/LocalStore/Repositories.swift`、`App/Sources/ClipboardMonitor.swift`：
  - `ClipboardAccess.Snapshot` 保留 `sourceFileURLs`，单张本地图片转为 `.image` 存储时保留原本地路径到 `filePaths`（不改变 `fileURLs` 既有语义，且清理/删除仍不触碰原文件）。
  - 新增 `ClipboardAccess.revealableFiles(for:)`，仅对 `.file` 及带有原本地路径的 `.image` 检查原路径仍在磁盘上存在，不暴露内部 `.img` 缓存文件。
- `App/Sources/SettingsPreferences.swift`、`App/Sources/LocalShortcuts.swift`：
  - 将「在访达中显示」默认快捷键统一为 `⌘ F`，并将旧默认 `⌘ ↵` 自动迁移至 `⌘ F`（保留自定义绑定）。
  - `.reveal` 冲突作用域覆盖 `launcher` 与 `clipboard`，防止与两处本地快捷键冲突。
- `App/Sources/ClipboardWindow.swift`、`App/Resources/{zh-Hans,en}.lproj/Clipboard.strings`：
  - 剪贴板选中仍存在的本地文件/本地图片原文件时，底部左侧操作区紧随主操作显示「在访达中显示 ⌘ F」，支持点击与 `⌘ F`（跟随用户自定义 `.reveal`）触发；未固定窗口触发后自动隐藏，固定窗口保持开启；原文件在点击前被删除时刷新并提示不可用。

## 已执行验证
1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：
   - `ToolServiceTests`（含新增 `revealableFilesRequiresExistingOriginalFiles`）、`LocalStoreTests`、`SearchTests`、`AgentHostTests`、`MemoryTests`、`SchedulerTests`、`AdaptersTests`、`MCPGatewayTests` 均通过；首轮并行编译时 `DirectActionsTests` 中 `CurrencyLoadingTests.coldPrefetchPersistsRatesForNextLaunch` 偶发时序失败，单独复跑 `swift test --filter DirectActionsTests`（41 tests in 8 suites）全部通过。
2. `xcodegen generate` 与 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：构建成功（`BUILD SUCCEEDED`）。
3. `python3 App/Tests/run-settings-regression.py --local-shortcuts`：通过（验证 `⌘ ↵ → ⌘ F` 迁移、自定义绑定保留、启动器与剪贴板双向冲突检测、设置页录制与快捷键分发）。
4. `python3 App/Tests/run-clipboard-regression.py --reveal-in-finder`：通过（验证本地文件、本地图片、原文件删除后禁用与状态提示、截屏图片/纯文本不显示、固定与未固定窗口行为、自定义 `.reveal` 同步生效）。
5. `build/ClipboardRegression.app/Contents/MacOS/ClipboardRegression --chat-images`：通过（验证聊天图片与临时文件删除后仍可正常预览和复制）。
6. 实际窗口视觉检查：已查看 `build/clipboard-reveal-light.png`、`build/clipboard-reveal-dark.png`、`build/shortcut-edit-light.png`，确认浅深色剪贴板底栏「粘贴到光标位置 ↵」「在访达中显示 ⌘ F」「更多 ⌘ K」间距与样式对齐，设置页显示 `Reveal in Finder ⌘ F`。

## 未验证项
- 未在真实桌面环境中触发系统 Finder 窗口弹出（回归测试通过注入回调验证传给 `ToolService.revealInFinder` 的目标 URL 列表）。
