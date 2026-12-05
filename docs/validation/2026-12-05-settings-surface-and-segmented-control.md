# 设置窗口白底灰卡层级、自定义纯色分段控件与导航行去悬停验证（2026-12-05）

## 变更范围

- [SurfaceWindow.swift](../../App/Sources/SurfaceWindow.swift)：将设置窗口亮色模式主画布 `settingsWindowBackground` 与侧栏 `sidebarBackground` 调整为纯白 `#FFFFFF`（侧栏选中态 `#F2F2F2`），分组卡片（cell）`cardBackground` 与顶栏搜索框 `settingsSearchBackground` 调整为浅灰 `#F6F6F6`，卡片内嵌套输入与控件 `settingsInputBackground` 调整为纯白 `#FFFFFF`；新增纯色分段控件轨道与选中滑块色板（`segmentedTrackBackground`、`segmentedTrackBorder`、`segmentedThumbBackground`、`segmentedThumbBorder`）；暗色模式维持纯中性深灰层级。
- [SettingsSearchField.swift](../../App/Sources/SettingsSearchField.swift)：顶栏搜索框改用 `SolidWindowPalette.settingsSearchBackground(scheme)`，在白色画布上呈现浅灰输入面。
- [SettingsStyle.swift](../../App/Sources/SettingsStyle.swift)、[PluginSettings.swift](../../App/Sources/PluginSettings.swift)、[CommandSettings.swift](../../App/Sources/CommandSettings.swift)：将 `SettingsSegmentedControl` 由 `NSSegmentedControl`（显式 `.controlColor`）改为自定义纯色胶囊控件 `SettingsSolidSegmentedControlView`，高度 `29 pt`（与顶栏搜索框 `29 pt` 高度及 `+ 添加` 按钮视觉外缘对齐）、内边距 `2 pt`，提供清晰的底轨、选中胶囊、细描边、亮色轻投影与切换动画。
- [SettingsMuseComponents.swift](../../App/Sources/SettingsMuseComponents.swift)：移除二级页面导航行 `SettingsNavigationRow` 的鼠标悬停背景色填充。
- [PluginSettingsRegression.swift](../../App/Tests/PluginSettingsRegression.swift)、[SettingsRegression.swift](../../App/Tests/SettingsRegression.swift)：适配自定义分段控件 `SettingsSolidSegmentedControlView`。
- [design-system.md](../design-system.md)：记录 2026-12-05 设置窗口层级、分段控件与导航行变更。

## 已执行验证

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（exit code 0，所有测试套件通过）。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build CODE_SIGNING_ALLOWED=NO`：首次完整构建通过（`** BUILD SUCCEEDED **`）；将分段控件高度微调为 `29 pt` 后再次编译，`SettingsStyle.swift`、`PluginSettings.swift`、`CommandSettings.swift` 均编译通过（工作区中并发修改的无关文件 `AgentView.swift` 因缺少 `TranscriptReplyPacer` 导致整包链接阶段中止）。
- `ASKY_DERIVED_DATA=/Users/niallyoung/Library/Developer/Xcode/DerivedData/Asky-fkaxhxvzlvhaymeqljouqqtstdgx python3 App/Tests/run-settings-regression.py --plugin-tabs`：编译、签名、定位 `SettingsSolidSegmentedControlView`（`plugin-tabs`、`segmentCount == 2`）及 AI 分页开关断言通过；随后在调用 `/usr/sbin/screencapture -x -l` 时因当前终端会话无屏幕录制权限中止（`could not create image from window`）。
