# 修复 AI 对话输入框内容上移导致的底边距偏差

## 原因与改动

- 在 `App/Sources/AgentView.swift` 的 `Composer.glassShell` 中，`composerForeground`（`ZStack(alignment: .bottom)`）在展开态下的固有高度为 `expandedEditorHeight + 44`（空输入时 72 pt），而外层容器高度 `targetHeight` 为 `expandedEditorHeight + 54`（82 pt）。由于 `.frame(height: targetHeight)` 使用了默认 `.center` 对齐，整个前景内容被垂直居中上移了 5 pt，导致底部工具栏（`+`、审批模式、发送按钮）底边距变为 13 pt（左右为 8 pt），编辑区顶边距被压到 5 pt。
- 将 `Composer.glassShell` 中 macOS 26 液态玻璃与降级材质两条分支的 `composerForeground` 均改为 `.frame(height: targetHeight, alignment: .bottom)`，恢复展开态底边距 8 pt、编辑区与工具栏间距 8 pt、编辑区顶边距 10 pt，且收起态维持上下各 8 pt 居中。
- 在 `App/Tests/AgentReplyRegression.swift` 的 `composerFocusRegression` 中收紧展开态与收起态编辑区底边坐标断言（分别校验 `AgentLayout.composerBottomPadding + 44` = 56 pt 与 `AgentLayout.composerBottomPadding + 8` = 20 pt）。

## 已执行

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：构建成功（`** BUILD SUCCEEDED **`）。
- `python3 App/Tests/run-agent-reply-regression.py --composer-focus`：通过（`expanded=56.0, scroll-collapse=20.0, bottom-unfocused=20.0, refocused=56.0`）。
- `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --approval-menu-hover`：通过（浅色与深色下审批模式入口悬停、按压静止、菜单行悬停与切换均通过）。
