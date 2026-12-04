# 2026-12-04 回复气泡过渡动画优化验证

## 问题根因

1. `ChatTypingBubble` 与 `ChatBubble` 仅对背景图形（`bubbleShape.fill(ThemeColor.kBackgroundNeutral)`）绑定了 `matchedGeometryEffect(id: "reply-surface", properties: .frame, anchor: .topLeading)`，而正文为 `NSViewRepresentable`（`NSTextView`），在动画首帧即按最终尺寸排版，导致文字先浮在正在扩张的小胶囊外，文字与气泡尺寸长期脱节。
2. 等待气泡与新插入的回复气泡在同一 `VStack` 中互为兄弟节点，过渡期间两者同时占据垂直高度，造成容器高度短暂上跳。

## 修改内容

- `App/Sources/AgentView.swift`：
  - 移除 `matchedGeometryEffect(id: "reply-surface")`、`bubbleMotion` 命名空间、`morphsFromTyping`、`replySurfaceMotion` 及仅为此服务的 `ResponseGroupView.isLatest`。
  - 在 `ResponseGroupView` 中将非前置内容（`.assistant`、`.tool` 结果卡、`.notice`、`.error`）与 `ChatTypingBubble` 放入同一 `ZStack(alignment: .topLeading)` 原位切换。
  - 等待气泡退场使用 80 ms `easeOut` 原位轻缩淡出（`scale: 0.9, anchor: .topLeading` + `opacity`）；回复气泡整体（正文与背景底板绑定为单一层）延迟 50 ms 后以 220 ms 临界阻尼弹簧（`.spring(duration: 0.22, bounce: 0)`）从 `y: +6 pt` 淡入上浮落位；减少动态效果时退化为 140 ms 纯淡入淡出。
- `App/Tests/AgentReplyRegression.swift`：
  - 新增 `--reply-transition-preview` 回归用例，打开真实 `Asky AI` 窗口依次捕获 `thinking`、`mid-50ms`、`mid-120ms`、`settled` 四帧。
- `docs/design-system.md`：
  - 补充 2026-12-04 等待气泡到回复气泡过渡动画规则。

## 实测结果

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`** BUILD SUCCEEDED **`）。
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（91 tests in 16 suites passed）。
- `python3 App/Tests/run-agent-reply-regression.py --reply-transition-preview --capture-prefix build/reply-transition`：通过；人工审阅实窗截图确认 `mid-50ms` 时三点气泡正在退场无文字叠加，`mid-120ms` 与 `settled` 时文字与气泡底板完全同步对齐、无溢出或高度跳动。
- `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --bubble-chain`：通过（连续同侧气泡间距 4.0 pt 与圆角回归通过）。
