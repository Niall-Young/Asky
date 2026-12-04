# AI 与设置窗口纯色画布与容器优化验证

日期：2026-12-04

## 变更范围

- `App/Sources/SurfaceWindow.swift`：新增 `SolidWindowPalette` 纯色色板（主画布亮色 `#FFFFFF`、暗色 `#16171A`，以及侧栏、卡片、输入框、分割线、聊天气泡、代码块、表单选项行与外描边）、`SolidSurfaceContainerView`、`WindowSurface.solidContentView` 与 `.solidWindowBackground`
- `App/Sources/AgentView.swift`、`App/Sources/ChatMarkdownView.swift`、`App/Sources/ChatFormView.swift`、`App/Sources/ToolResultCardView.swift`、`App/Sources/ChatImageGallery.swift`：AI 对话窗口切换为纯色画布，保留顶栏、头像配置面板、底部滚动变形输入框与弹层的原生液态玻璃；将中性气泡、代码块、工具结果卡、图片占位与表单选项行优化为纯色填充
- `App/Sources/SettingsStyle.swift`、`App/Sources/SettingsWindow.swift`、`App/Sources/AliasSettings.swift`：设置窗口移除背景液态玻璃与模糊层，改用纯色主画布与侧栏分色，并将分组卡片、分割线、输入框与分段控件统一为纯色填充与清晰描边
- `docs/design-system.md`：记录驻留工作区纯色画布与瞬时浮层液态玻璃的分层规范
- 2026-12-04 补充微调：
  - 设置窗口亮色调整为通体灰色背景（`settingsWindowBackground` 与 `sidebarBackground` 均为 `#F5F6F8`）、次级分组卡片与画布顶栏搜索框白色（`#FFFFFF`）、卡片内次次级输入框与选择器灰色（`settingsInputBackground` `#F5F6F8`），暗色全部色值保持不变
  - AI 窗口收起态输入框移除额外的 `compactComposerHorizontalPadding` / `compactComposerWidthInset` 内缩，保持左右与底边距均为 `12 pt` 与外圆角对齐
  - AI 窗口顶部与底部移除 `ProgressiveHeaderBlur`（并删除未再引用的 `App/Sources/ProgressiveHeaderBlur.swift`），改为与窗口背景色一致的透明到不透明平滑渐隐遮罩 `EdgeFadeBackdrop`（顶部 `headerHeight + 12`、前 `20 pt` 实色后平滑过渡至透明；底部 `activeHeight + 8`、上缘起平滑过渡至实色，不遮挡回到底部按钮）
  - 将 `SolidWindowPalette` 全部中性灰色阶改由纯无色相灰度 helper `gray(_:)`（`R == G == B`）生成（如主画布暗色 `#171717`、设置浅灰 `#F6F6F6`、聊天气泡 `#F4F4F4` / `#242424`、代码块 `#ECECEC` / `#1B1B1B`、卡片 `#FFFFFF` / `#212121`、边框与分割线 `#EBEBEB` / `#2C2C2C`、`#DEDEDE` / `#353535`、`#E6E6E6` / `#2D2D2D`），并同步将 `ComposerCardViews` 暗色便签底色、`SettingsStyle` 旧版分段选中态与 `NativeGlassBackground` 旧版实色按钮调整为纯中性灰，避免冷偏色与黄色、红色等暖色冲突

## 已运行检查

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（16 个 Swift Testing 套件共 92 项测试与全部 XCTest 套件通过）
2. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`
   - 结果：通过（`BUILD SUCCEEDED`）

## 待人工目视复核

- 亮/暗外观下分别打开 AI 对话窗口并滚动消息列表，核对顶部顶栏下方与底部输入框上缘均为与窗口背景色一致的透明到不透明平滑渐变、无硬切边，且不遮挡「回到底部」按钮
