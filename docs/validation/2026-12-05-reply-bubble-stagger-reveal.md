# 2026-12-05 回复气泡逐条顶出动画验证

## 问题根因

1. `AgentModel.finishTask` 在一轮回复完成后会将拆分后的全部气泡一次性追加到列表，导致多气泡回复一口气全部弹出，缺乏逐条消息的自然节奏。
2. `ResponseGroupView` 原本使用 `ZStack` 原位切换与 `0.05 s` 延迟的整块透明度/位移过渡；当内层包含原生 `NSViewRepresentable`（`NSTextView`）且叠加滚动视口瞬间对齐时，容易产生首帧闪屏与等待气泡残影重叠。

## 修改内容

- `App/Sources/AgentView.swift`：
  - 新增视图层 `TranscriptReplyPacer`：在实时任务 `isRunning` 从 `true` 切回 `false` 的首帧即纯函数投影出仅包含首条回复气泡的列表（避免 1 帧全量闪烁），随后按 `210 ms` 间隔逐条释放后续气泡；历史加载、回复定位跳转、新任务启动与减少动态效果时自动跳过分批延迟。
  - 新增 `ChatBubbleRevealModifier`：移除整块延迟透明度过渡、缩放动画与透明度淡入（避免与原生 `NSTextView` 叠加产生缩放畸变或闪烁），改为单条新气泡以纯位移从左下方滑入落位（`offset: (-14, +12) → (0, 0)`，`.spring(duration: 0.24, bounce: 0)`）；等待三点气泡在首条回复出现时立即让位，消除残影叠加。
  - 在 `TranscriptViewport` 新增 `smoothAlignLatestContent`（滚屏动画循环中使用 `layoutIfNeeded: false` 避免高频重排），配合 `CompatibleTranscriptScroll` 监听 `latestReplyItemID`，每次新气泡顶出时平滑将上方已有消息往上顶，同时保留长回复停在开头及手动滚动接管规则。
- `App/Tests/AgentReplyRegression.swift`：
  - 更新 `--reply-transition-preview` 为三段 `<asky-split/>` 多气泡回复，依次捕获 `thinking`、`bubble1`、`bubble2`、`bubble3`、`settled` 五帧。
- `docs/design-system.md`：
  - 更新 2026-12-05 等待气泡到回复气泡逐条顶出动画规范。

## 实测结果

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（92 tests in 16 suites passed）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`** BUILD SUCCEEDED **`）。
- `python3 App/Tests/run-agent-reply-regression.py --reply-transition-preview --capture-prefix build/reply-stagger`：通过；人工审阅实窗五帧截图（`thinking`、`bubble1`、`bubble2`、`bubble3`、`settled`），确认 `bubble1` 无等待三点残影、无闪屏，三条气泡严格按序从左下角逐条弹出并自动切换连续气泡圆角。
- `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --bubble-chain`：通过（连续同侧气泡间距 4.0 pt 与圆角回归通过）。
- `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --reading-scroll`：通过（手动滚动保持与一键回到底部 `gap=0.0`）。
- `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --restored-transcript`：通过（冷启动、反复重开与阅读接管 `gap=0.0`）。
