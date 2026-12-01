# Launcher 窗口模式（简洁 / 展开）与展开态默认列表验证

- 日期：2026-12-01
- 关联 Issue：https://github.com/Niall-Young/Asky/issues/3
- 分支：`Niall-Young/issue-3-attempt-1`
- 基准提交：`76698865a76b70a58a026aec70e5e5f9e9181bea`

## 变更摘要

- `App/Sources/SettingsPreferences.swift`：新增 `LauncherWindowMode`（`compact` / `expanded`），默认 `.compact`，在 `init(from:)` 中兼容解码旧版偏好。
- `App/Sources/SettingsView.swift`：在「设置 › 通用 › 外观」新增「窗口模式」设置行，右侧提供贴合 Asky 视觉语言的「简洁」与「展开」微缩预览卡片，支持浅色/深色模式、选中态高亮、悬停、高对比度、减少动态效果与辅助功能标签。
- `Packages/KulaCore/Sources/Search/Providers.swift`：在 `AppsProvider` 中新增 `cachedDefaultResults(limit:)` 与 `defaultResults(limit:)`，优先展示最近启动的应用，其次为常用已安装应用，并统一规范化启动路径以兼容符号链接路径。
- `App/Sources/LauncherModel.swift` 与 `App/Sources/LauncherView.swift`：接入窗口模式；简洁模式保持原有 52 pt 单行呼出与空输入收起行为；展开模式呼出即以 `availableShellHeight`（最大 433 pt）呈现，空输入及清空输入时保持展开并展示默认列表（最近使用/常用应用与已启用内置搜索指令），支持键盘 `↑`/`↓`、`Return`、`⌘K` 与即时搜索切换。
- `App/Resources/zh-Hans.lproj/Localizable.strings`、`App/Resources/en.lproj/Localizable.strings`：补充中英文本地化键（中文末尾无句号）。
- `Packages/KulaCore/Tests/SearchTests/SearchTests.swift`、`App/Tests/SettingsRegression.swift`、`App/Tests/LauncherWindowRegression.swift`：补充单元测试与原生回归测试。

## 实际执行检查

| 检查命令 | 结果 | 退出码 | 说明 |
| --- | --- | --- | --- |
| `python3 App/Tests/check-localization.py` | 通过 | 0 | 215 个 Swift 源文件键一致性、占位符与静态键校验通过 |
| `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)` | 通过 | 0 | 包含新增 `appsProviderDefaultResultsPreferRecentLaunchesAndCacheInMemory` 在内的全部核心包测试通过 |
| `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build` | 通过 | 0 | `BUILD SUCCEEDED` |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --window-mode` | 通过 | 0 | 验证默认值、旧 JSON 无损兼容解码、SQLite 持久化重载及浅/深色「通用」设置页布局 |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-window-regression.py --window-mode` | 通过 | 0 | 在 `NSAppearanceNameAqua` 与 `NSAppearanceNameDarkAqua` 下验证简洁模式 52 pt、展开模式直达 `availableShellHeight`、默认列表（应用优先 + 内置指令）、`↑`/`↓`/`Return`/`⌘K`、输入搜索、清空输入保持展开及隐藏重开 |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --command-reset` | 通过 | 0 | 命令重置回归通过 |
| `run-settings-regression.py`（全量）/ `run-launcher-window-regression.py`（默认、`--fixed-expanded`、`--shell-lifecycle`） | 环境受限 | 1 | 当前后台无头/锁屏会话中 macOS 显示器未唤醒，导致 `screencapture` 报 `could not create image from window` 且 `CADisplayLink` 不触发；需在已解锁桌面会话中做人工视觉与截屏回归 |
