# 设置弹窗与全局双按钮操作区横排验证

日期：2026 年 12 月 2 日

## 变更范围

- [App/Sources/SettingsDialog.swift](../../App/Sources/SettingsDialog.swift)：将共享的 `SettingsDialogActions` 由上下堆叠改为与 `AppDialogCard` 一致的等宽横排（`HStack(spacing: AppDialogLayout.buttonRowSpacing)`，12 pt 间距、36 pt 高度，左中性取消配 Esc、右突出主操作配 Return），覆盖添加／编辑别名、添加插件与插件配置三类设置表单弹窗；同步将默认最小宽度回退值与 `AppDialogActionButton` 对齐为 120 pt。
- [App/Sources/PermissionAuthorizationWindow.swift](../../App/Sources/PermissionAuthorizationWindow.swift)：将权限拖拽授权浮窗底部可能同时出现的「打开系统设置」与「重新启动 Asky」两个按钮由外层 `VStack` 竖排改为 `HStack(spacing: AppDialogLayout.buttonRowSpacing)` 横排（左次操作、右主操作）。
- [App/Tests/PluginSettingsRegression.swift](../../App/Tests/PluginSettingsRegression.swift)：更新 `checkDialogChrome` 断言，校验添加插件、插件配置与添加别名弹窗的底部双按钮水平对齐、左取消右主操作、12 pt 间距、等宽铺满内容区与 36 pt 高度。
- [docs/design-system.md](../design-system.md)：同步更新 Dialog 与 Alert 章节中 `SettingsDialog` 与全局双按钮横排规范。

## 全局核查结果

- 排查全仓库 `App/Sources/` 与 `Packages/` 内所有弹窗、表单、提示横幅与设置操作区：`AppDialogCard`、`ChatDeleteConfirmDialog`、`MessageCalendarEditor`、`ReminderBanner`、`AboutSettings`、`SettingsView`、`PermissionSettings` 的双按钮区均已横排；`AppInstallationPrompt` 沿用启动前同步系统 `NSAlert`。仅发现共享 `SettingsDialogActions` 与 `PermissionAuthorizationWindow` 存在双按钮竖排，已一并修正。

## 执行检查与结果

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（XCTest 与 Swift Testing 全部通过）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/SettingsDialogDerivedData -skipPackageUpdates build`：通过（`BUILD SUCCEEDED`）。
- `ASKY_DERIVED_DATA=build/SettingsDialogDerivedData python3 App/Tests/run-settings-regression.py --plugin-tabs -AppleLanguages "(zh-Hans)"`：通过，并人工复核 `build/plugin-tabs-zh-Hans-alias-dialog.png`、`build/plugin-tabs-zh-Hans-add-dialog-light.png`、`build/plugin-tabs-zh-Hans-add-dialog-dark.png` 与 `build/plugin-tabs-zh-Hans-configuration-dialog.png`。
- `ASKY_DERIVED_DATA=build/SettingsDialogDerivedData python3 App/Tests/run-settings-regression.py --plugin-tabs -AppleLanguages "(en)"`：通过，并人工复核 `build/plugin-tabs-en-alias-dialog.png`、`build/plugin-tabs-en-add-dialog-light.png` 与 `build/plugin-tabs-en-configuration-dialog.png`。

## 限制

- `PermissionAuthorizationWindow` 双按钮同时出现依赖系统设置打开失败且需重启的异常分支，已通过编译构建与代码审阅核对布局，未单独构造实机错误窗口截图。
