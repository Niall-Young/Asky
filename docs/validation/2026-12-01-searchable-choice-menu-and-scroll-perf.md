# 换算默认值菜单搜索与币种列表滚动性能优化验证

- 日期：2026-12-01
- 范围：`App/Sources/SettingsChoiceMenu.swift`、`App/Sources/SettingsStyle.swift`、`App/Sources/SettingsView.swift`、`App/Resources/en.lproj/Localizable.strings`、`App/Resources/zh-Hans.lproj/Localizable.strings`、`App/Tests/SettingsRegression.swift`

## 变更摘要

1. `SettingsChoice` / `SettingsChoiceMenu` 新增可选的顶部搜索栏（`searchable`、`searchPlaceholder`、`searchKeywords`）：
   - 搜索栏固定在菜单顶部，带清除按钮与无匹配空状态，支持中文/英文/代码/时区标识多词过滤，并兼容中文输入法组合态（`hasMarkedText()`）与空格输入、上下方向键及回车选择。
2. 解决长列表（尤其是 160+ 项的默认目标货币菜单）滚动卡顿：
   - 缓存 `SettingsChoiceOverlayModel` 的菜单布局 `placement`，消除每次 `hitTest`、`scrollWheel` 与视图重绘时重复测量全部选项文本宽度的开销。
   - 可滚动菜单改为 `LazyVStack` 按需渲染可见行。
   - 移除逐行挂载的 `ActionArrowCursor`（避免 160+ 个 `NSView`/`NSTrackingArea` 同时触发光标刷新），改为列表容器单次挂载。
   - 悬停追踪使用 `@ObservationIgnored` 记录最后悬停项，避免滚动过程中鼠标经过行时触发整菜单 SwiftUI 重绘；未高亮行不再叠加 `.blendMode(.plusLighter)` 合成层。
   - `SearchNavigationSettings.currencyOptions` 按当前 `Locale.current.identifier` 缓存。
3. 在「设置 › 搜索与导航 › 换算默认值」的「默认目标时区」和「默认目标货币」下拉菜单启用顶部搜索。

## 实际执行的验证

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（91 tests in 16 suites passed）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`BUILD SUCCEEDED`）。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --choice-menu`：通过（`Settings choice menu: morphing glass overlay, zero NSPopUpButton, selection, close and light/dark renders passed`），覆盖时区/货币搜索过滤、空结果状态、筛选后选中持久化与浅/深色窗口渲染。
- 人工查看本次新构建生成的原生设置窗口截图：`build/settings-choice-timezone-open-dark.png`、`build/settings-choice-currency-open-dark.png`、`build/settings-choice-currency-search-dark.png`、`build/settings-choice-currency-open-light.png`，确认顶部搜索栏、分隔线、清除按钮、结果列表与 Liquid Glass 背景在浅/深色下显示正常。
