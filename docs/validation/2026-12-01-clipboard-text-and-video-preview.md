# 剪贴板文本与视频快速预览验证（2026-12-01）

## 变更范围

- [PreviewFile.swift](../../Packages/KulaCore/Sources/ToolService/PreviewFile.swift)：新增 `.video(URL)` 与 `.text(String)` 预览类型，支持 `UTType.movie` 视频文件（启动器与剪贴板）以及非空剪贴板文本记录。
- [ContentPreviewWindow.swift](../../App/Sources/ContentPreviewWindow.swift)：新增视频快速预览（复用 `NativeVideoPreview` / `AVPlayerView` 并在打开时自动播放、关闭时停止并释放）与自动换行的剪贴板文本预览（`PreviewWrappedText`）。
- [ClipboardWindow.swift](../../App/Sources/ClipboardWindow.swift) 与 [LauncherView.swift](../../App/Sources/LauncherView.swift)：剪贴板接入文本与视频快速预览、打开视频大预览时暂停右侧内嵌播放器、复用 `NativeVideoPreview`。
- [Localizable.strings](../../App/Resources/zh-Hans.lproj/Localizable.strings) / [Localizable.strings](../../App/Resources/en.lproj/Localizable.strings)：补充 `文本预览` / `Text preview` 回退标题文案。
- [PreviewFileTests.swift](../../Packages/KulaCore/Tests/ToolServiceTests/PreviewFileTests.swift) 与 [LauncherWindowRegression.swift](../../App/Tests/LauncherWindowRegression.swift)：补充视频与剪贴板文本预览的单测和窗口回归用例。

## 已执行验证

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：全部通过（含 `PreviewFileTests` 5 项测试）。
2. `python3 App/Tests/check-localization.py`：通过（215 个 Swift 源文件文案键与双语一致性校验）。
3. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：构建成功（`BUILD SUCCEEDED`）。
4. `python3 App/Tests/run-launcher-window-regression.py --file-preview`：通过（`NSAppearanceNameAqua` 与 `NSAppearanceNameDarkAqua` 均通过，覆盖启动器与剪贴板的图片、视频、Markdown、源码/CSV 与剪贴板文本 `Ctrl + Space` 快速预览及关闭恢复）。
