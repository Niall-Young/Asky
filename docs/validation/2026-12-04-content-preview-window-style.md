# 2026-12-04 预览窗口圆角与样式统一验证

## 问题根因

`ContentPreviewWindow` 仍使用 `.titled` + `.closable` 的传统系统标题栏窗口与 `16 pt` 圆角（`legacyCornerRadius: 0`），导致出现系统红绿灯按钮与较小的窗口圆角，与启动器、剪贴板、AI 对话等其他浮动玻璃窗口（无边框 Spotlight 式 Regular 液态玻璃、`26 pt` `.circular` 圆角、自绘顶栏与圆形玻璃关闭按钮）视觉不一致。

## 修改内容

- `App/Sources/ContentPreviewWindow.swift`：
  - 将 `ContentPreviewWindow` 窗口与面板样式改为 `.borderless` + `.resizable` + `.fullSizeContentView`，移除系统标题栏与红绿灯。
  - 将圆角半径统一为 `LauncherLayout.shellCornerRadius`（`26 pt`），并通过 `WindowSurface.glassContentView` + `WindowSurface.updateCorners(of:radius:circular: true)` 与 `.windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))` 同步裁剪玻璃、内容、窗口框架及回退表面；移除仅用于标题栏窗口的 `PreviewTitledWindowBackdrop` / `LegacyTitledWindowBackdrop`。
  - 新增 `PreviewWindow` 子类，保证无边框独立图片预览窗口仍可成为 key/main 窗口并响应 `Esc` 关闭；禁用 `isMovableByWindowBackground` 以保留正文拖选，由顶栏 `WindowDragArea()` 承载拖动。
  - 新增 `PreviewWindowChrome` 顶栏（左侧 `16 pt` semibold 单行居中省略标题 + 可拖拽区，右侧 `28 × 28 pt` 原生圆形液态玻璃关闭按钮），并清理各预览内容视图用于避让透明系统标题栏的硬编码顶部留白。
- `docs/design-system.md`：
  - 同步更新预览窗口规格说明。

## 实测结果

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：通过（`** BUILD SUCCEEDED **`）。
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（91 tests in 16 suites passed）。
