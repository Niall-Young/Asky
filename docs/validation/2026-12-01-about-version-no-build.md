# 关于页面版本号移除 Build 后缀验证（2026-12-01）

## 变更范围

- [AboutSettings.swift](../../App/Sources/AboutSettings.swift)：`currentVersionText` 仅展示 `当前版本 <CFBundleShortVersionString>`，不再拼接括号内的 `CFBundleVersion`（Build 号）。
- [zh-Hans Localizable.strings](../../App/Resources/zh-Hans.lproj/Localizable.strings)、[en Localizable.strings](../../App/Resources/en.lproj/Localizable.strings)：移除不再使用的 `"当前版本 %@（%@）"` 本地化条目。

## 实际执行与结果

1. Xcode 工程生成与 Debug 构建：
   - 命令：`xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：通过（`BUILD SUCCEEDED`）。
2. `KulaCore` 单元测试：
   - 命令：`cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（退出码 0）。
3. 关于页面 UI 回归与视觉核查：
   - 命令：`python3 App/Tests/run-settings-regression.py --about-page`
   - 结果：通过（`About page hierarchy regression passed in light and dark`）。
   - 核查实际截图 `build/settings-about-light.png`、`build/settings-about-dark.png`：亮暗模式下版本行均只显示版本号（`Current version 0.1.0`），不再附带 `(1)`。
