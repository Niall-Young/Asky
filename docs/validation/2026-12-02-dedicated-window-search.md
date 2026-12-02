# 独立窗口搜索与全局快捷键 `⌃⇧ W` 验证

日期：2026-12-02

## 变更范围

- [SettingsPreferences.swift](../../App/Sources/SettingsPreferences.swift)、[LocalShortcuts.swift](../../App/Sources/LocalShortcuts.swift)、[AppModel.swift](../../App/Sources/AppModel.swift)、[AskyApp.swift](../../App/Sources/AskyApp.swift)、[SettingsView.swift](../../App/Sources/SettingsView.swift)：新增“搜索窗口”全局快捷键（默认 `⌃⇧ W`），支持全局热键注册/冲突检测、设置页自定义与恢复默认、菜单栏入口。
- [LauncherModel.swift](../../App/Sources/LauncherModel.swift)、[LauncherView.swift](../../App/Sources/LauncherView.swift)：将窗口搜索改为独立的无左侧 Logo 搜索模式（占位符为“搜索窗口”），支持 `⌃⇧ W` 直接展开/收起、与 `⌥ Space` 互相切换，同时保留 `sw` 指令入口；`Esc` 直接关闭窗口（先关闭操作菜单），空输入退格不再退出窗口搜索。
- [Localizable.strings](../../App/Resources/zh-Hans.lproj/Localizable.strings)、[Localizable.strings](../../App/Resources/en.lproj/Localizable.strings)、[PRD.md](../PRD.md)、[WindowSearchRegression.swift](../../App/Tests/WindowSearchRegression.swift)：更新本地化、产品文档与回归用例。

## 验证结果

1. `KulaCore` 单元测试：
   - 命令：`cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（91 tests in 16 suites passed）。
2. `Asky` 工程生成与 Debug 构建：
   - 命令：`xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：通过（`** BUILD SUCCEEDED **`）。
3. 窗口搜索回归测试：
   - 命令：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-window-regression.py --window-search`
   - 结果：通过（`PASS: window actions, negative styling, Command K, menu navigation, Escape, light/dark screenshots`、`PASS: sw entry, custom trigger, mode isolation, exit, cancellation`）。
   - 覆盖：`sw` 与自定义触发词进入无左侧 Logo 窗口搜索、空输入退格保持窗口搜索、默认全局快捷键 `⌃⇧ W` 与本地快捷键冲突检测、`showWindowSearch()` / `toggleWindowSearch()` 开关行为、`⌘K` 操作菜单与多屏切换动作。
