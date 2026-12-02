# macOS 26 以下非液态玻璃前端向下兼容验证（2026-12-02）

## 变更范围

针对 macOS 14/15（不支持原生 Liquid Glass 或关闭液态玻璃的回退模式）进行前端显示与交互向下兼容适配，所有视觉与控件回退均严格隔离在 `SurfaceCompatibility.useLegacyMaterial`、`SurfaceCompatibility.useMacOS14Compatibility` 或 `!WindowSurface.usesNativeGlass` 分支，确保 macOS 26+ 原生液态玻璃路径（含纯原生 `NSButton`、`NSGlassEffectView`、`GlassPointerFeedback`）不受影响：

- 基础材质与反馈：`NativeGlassBackground.swift`、`SurfaceWindow.swift`、`GlassPointerFeedback.swift`
- 按钮、弹窗、表单与设置控件：`SettingsDialog.swift`、`AppDialogPresenter.swift`、`ChatFormView.swift`、`SettingsStyle.swift`、`SettingsView.swift`、`PluginSettings.swift`、`AliasSettings.swift`、`CommandSettings.swift`
- 标题栏窗口与辅助面板：`SettingsWindow.swift`、`ContentPreviewWindow.swift`、`PermissionAuthorizationWindow.swift`、`ChatSourcePreview.swift`
- 对话、划词与浮层过渡：`AgentView.swift`、`AgentMonsterAvatar.swift`、`ChatTextSelection.swift`、`ChatBubbleMenu.swift`、`ChatImageGallery.swift`、`ChatShareCard.swift`、`FormPickerOverlay.swift`、`SettingsChoiceMenu.swift`、`LauncherActions.swift`、`ClipboardWindow.swift`

## 实测命令与结果

在 macOS 27.0.1 / Xcode 27B52 环境下实际执行并通过：

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`BUILD SUCCEEDED`）
- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（16 suites / 91 tests）
- `(cd MCPBridge && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build)`：通过
- `python3 App/Tests/run-settings-regression.py --button-states`：通过
- `python3 App/Tests/run-settings-regression.py --about-page`：通过
- `python3 App/Tests/run-settings-regression.py --plugin-tabs`：通过
- `python3 App/Tests/run-calendar-editor-regression.py`：通过
- `python3 App/Tests/run-agent-reply-regression.py --image-gallery`：通过
- `python3 App/Tests/check-localization.py`：通过（216 Swift sources）
- 三模式实机窗口渲染与像素对比检查（`--preview-legacy-material`、`--preview-macos14` 及原生 macOS 26+ 液态玻璃）：
  - 原生 macOS 26+ 液态玻璃：设置窗口、插件弹窗、`AppDialog` 按钮、划词菜单与预览窗渲染与修改前完全一致。
  - `--preview-legacy-material` / `--preview-macos14`：深浅色主操作与破坏性按钮、分段控件中性色、深色开关轨道、浅色设置卡片与浮层阴影、标题栏预览窗四角、指令页 `Form` 输入框、数据来源页脚及划词菜单阴影与悬停层次均已通过截图核对。

## 限制说明

- 本轮验证基于 macOS 27 宿主上的 `--preview-legacy-material` 与 `--preview-macos14` 兼容模拟模式；macOS 14/15 实机硬件上的系统级 `NSThemeFrame` 圆角与外接滚轮行为仍需在对应真机上复核。
