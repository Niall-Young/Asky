# 2026-12-05 AI 对话窗口空白区拖动修复

## 问题现象

AI 对话窗口改为无边框纯色画布后，非空对话下仅顶部 64 pt 区域挂载了 `WindowDragArea`，正文滚动区背景由 `TranscriptPosition.ObserverView` 占满且未透传命中测试，窗口同时关闭了 `isMovableByWindowBackground`。由于顶栏与对话画布无视觉分割线，在对话空白区域（气泡上下左右空白与边缘留白）按住拖动时窗口无响应。

## 修复内容

- `App/Sources/AgentView.swift`：
  - `TranscriptPosition.ObserverView` 重写 `hitTest(_:)` 返回 `nil`，避免被动滚动观察视图拦截空白区点击。
  - `CompatibleTranscriptScroll` 在滚动内容底层背景补充 `WindowDragArea()`，使非空对话中的所有空白背景区域都支持拖动窗口，同时保留气泡文字选区、按钮点击与滚轮滚动交互。
- `App/Sources/NativeGlassBackground.swift`：
  - 为 `WindowDragArea.DragView` 补充 `mouseDownCanMoveWindow = true`，与设置页顶栏拖动视图保持一致。
- `App/Tests/AgentReplyRegression.swift`：
  - 扩展 `--header-drag` 回归测试，新增短非空对话空白区域命中 `WindowDragArea.DragView` 的断言，同时保持正文文本不被 `DragView` 遮挡、顶部工具栏按钮可点击及空会话顶部可拖动断言。

## 验证记录

- `python3 App/Tests/run-agent-reply-regression.py --header-drag`：通过（`Header drag passed: non-empty scrolled header, toolbar buttons, body transcript, blank transcript area, and empty conversation header`）
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（92 tests in 16 suites + XCTest suites）
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：`BUILD SUCCEEDED`
