# H2 — AI Composer IME Layout, Header Drag & Transcript Scroll Stability

- **Hotspot ID**: `H2-composer-and-chat-scroll`
- **Historical Fix Commits**: `47873caf`, `1931e4ff`, `2a8886c1`, `0f8e15b2`, `ed23f6bd`, `2328d07f`, `bdf52801`, `b2e520da`
- **Affected Paths**: `App/Sources/ComposerTextEditor.swift`, `App/Sources/AgentView.swift`, `App/Sources/Agent/*.swift`, `App/Sources/ComposerCardViews.swift`, `App/Sources/ChatMarkdownView.swift`, `App/Sources/ChatTextSelection.swift`

## 故障现象（Symptoms）
1. 中文输入法行尾拼写（marked text）触发输入框临时折行、高度抖动，或展开时多出空白行再回缩。
2. AI 对话窗口顶部区域无法拖动，或点击穿透导致失焦。
3. AI 回复完成后未自动滚动露出末尾内容；已发送的图片/粘贴文本卡片误带阴影或悬停上浮动画。

## 引爆根因（Root Cause & Blast Chain）
1. **IME 组合态未隔离高度重算**：`NSTextView` marked text 临时宽度溢出时立即反馈给 SwiftUI 高度绑定，引发单行/多行跳变。
2. **顶栏命中区域与不透明底板缺失**：顶栏未包裹 `WindowDragArea()` + `.actionArrowCursor()` 或 `SolidSurfaceContainerView` 底层透明导致鼠标命中穿透。
3. **卡片视觉规范漂移**：在已发送消息卡片上叠加 `.shadow` 或 hover scale/lift，违背平面卡片契约（E15）。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 单行 IME marked text 输入不触发临时折行/高度跳动，点击聚焦展开无多余空行。
- [ ] 窗口顶栏保留 `WindowDragArea()` + `.actionArrowCursor()`，底板维持不透明。
- [ ] 已发送附件、笔记与图片卡片严格平面无 `.shadow`、无悬停缩放/上浮（E15），按钮使用 `.pressless`（E9）。
- [ ] 滚动容器统一使用 `AskyScrollView` / `installAskyScrollIndicator`（E24）。

## 必跑验证命令（Verification）
```sh
python3 App/Tests/run-agent-reply-regression.py
```
