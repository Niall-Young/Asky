# 2026-12-05 回复气泡到达表现验证（稳态 IM 方案）

## 结论与取舍

对标微信 macOS、Telegram macOS 与 Chatbox 等桌面端 IM / 对话客户端的实际实现：桌面端原生文本气泡本身不附加缩放、斜向飞入、透明度延迟淡入或人为分批弹簧弹出，避免叠加原生 `NSTextView` 产生闪烁或“一弹一弹”的视觉干扰；新消息到达时仅通过滚动容器做无回弹 `easeOut` 平滑上推。

## 修改内容

- `App/Sources/AgentView.swift`：
  - 移除 `TranscriptReplyPacer`、`ChatBubbleRevealModifier` 以及 `ResponseGroupView` 中的整块/单条气泡进场缩放、位移与透明过渡。
  - 等待三点气泡在回复完成时直接让位，回复气泡以实色稳态直接落在目标列，零闪烁、零回弹。
  - 保留 `TranscriptViewport.smoothAlignLatestContent`：可滚动会话中以无回弹三次方 `easeOut`（`layoutIfNeeded: false` 循环）平滑将上方消息往上推，同时保留长回复停在开头与手动滚动接管规则。
- `App/Tests/AgentReplyRegression.swift`：
  - `--reply-transition-preview` 捕获 `thinking`、`arrived`、`settled` 三帧并断言三条分拆气泡正确落位。
- `docs/design-system.md`：
  - 更新 2026-12-05 稳态 IM 气泡到达规范。

## 实测结果

- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`** BUILD SUCCEEDED **`）。
- `python3 App/Tests/run-agent-reply-regression.py --reply-transition-preview --capture-prefix build/reply-calm`：通过；人工审阅 `arrived` 与 `settled` 实窗截图，确认零残影、零闪烁、零缩放/偏移畸变。
- `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --bubble-chain`、`--reading-scroll`、`--restored-transcript`：全部通过（`gap=0.0`）。
