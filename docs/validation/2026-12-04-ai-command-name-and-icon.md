# 2026-12-04 询问 AI 指令名称与图标统一样式

## 变更说明

- 将 `ai` 搜索指令名称从「AI 搜索」改为「询问 AI」（`App/Sources/AppModel.swift`、`App/Sources/LauncherView.swift`），复用已有 8 种语言的 `询问 AI` 本地化文案，并同步更新 `docs/PRD.md`。
- 将 `LauncherFunctionIcon.Kind.ai` 从原有 `Agent` 彩色品牌图改为与其他内置工具一致的样式：白色 16×16 pt MingCute `sparkles` 线性矢量图标叠加 20×20 pt、5 pt 普通圆弧圆角的 `ToolIconPalette.purple` 纯色底板，覆盖指令设置、启动器搜索结果与输入模式，并同步更新 `docs/design-system.md`。

## 已运行验证

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`BUILD SUCCEEDED`）。
- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（全部测试套件 0 失败）。
