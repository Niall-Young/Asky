# AI 对话输入框改为聚焦展开验证（2026-12-04）

## 变更范围

- [AgentView.swift](../../App/Sources/AgentView.swift)：保持对话滚动收起输入框的逻辑不变；移除滚回对话底部（`TranscriptPosition.onChange`、`TranscriptPosition.onUserScrollEnd`、`TranscriptScrollPlatformModifier` `.idle`）、点击「回到底部」按钮以及 `submittedMessageID` 变更时的自动展开；在 `Composer` 中监听 `editorFocused` 变为 `true` 时展开输入框，并在 `AgentWindow.applyComposerFocus()` 成功聚焦时触发回调以同步展开已收起的输入框。
- [ComposerTextEditor.swift](../../App/Sources/ComposerTextEditor.swift)：在 `ComposerTextView.viewDidMoveToWindow()` 向 `AgentWindow` 注册聚焦回调，确保显式聚焦（如再次呼出窗口）能展开输入框。
- [design-system.md](../design-system.md)：同步 2026-11-28 条目，说明滚回对话底部或点击「回到底部」不再自动展开，改为由输入框聚焦与交互驱动展开。
- [AgentReplyRegression.swift](../../App/Tests/AgentReplyRegression.swift)：在 `--composer-focus` 回归用例中补充可滚动对话验证：失焦滚动收起、滚回底部保持收起、重新聚焦后展开。

## 实际执行验证

1. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过。
2. `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（91 tests in 16 suites passed）。
3. `python3 App/Tests/run-agent-reply-regression.py --composer-focus`：通过（`Composer focus regression passed: initial show, close+reopen, visible re-show, quote focus, scroll-collapse=20.0, bottom-unfocused=20.0, refocused=61.0`）。
