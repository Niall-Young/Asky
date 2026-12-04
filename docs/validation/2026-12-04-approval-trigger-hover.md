# 审批模式入口悬停背景色

## 改动

- 在 `App/Sources/AgentView.swift` 的 `ApprovalModeTriggerButtonStyle` 中补充统一悬停背景色：使用 `RoundedRectangle(cornerRadius: 14)` 与 `InteractionHighlight.hoverFill(for: colorScheme)`（浅色 `Palette/black6`、深色 `Palette/white8`），在悬停或按住时保持同一柔和底色，支持 `120 ms` `easeOut` 过渡与减少动态效果回退；继续保留无按压变暗、无闪动、无缩放行为。
- 在 `App/Tests/ApprovalMenuRegression.swift` 中补充 `assertTriggerHoverAndStaticPress`，在浅色与深色外观下对「自动审批 / 完全访问」两种模式同时验证入口悬停高亮与按压静止。

## 已执行

- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（91 tests in 16 suites + XCTest 全部通过）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData-approval-trigger-hover -skipPackageUpdates build`：构建成功（`** BUILD SUCCEEDED **`）。
- `ASKY_DERIVED_DATA=build/DerivedData-approval-trigger-hover python3 App/Tests/run-agent-reply-regression.py --approval-menu-hover`：通过：
  - 浅色自动审批悬停：`diff=0.0241, delta=0.0345`；按压：`mean=0.0, max=0.0`
  - 浅色完全访问悬停：`diff=0.0230, delta=0.0318`；按压：`mean=0.0, max=0.0`
  - 深色自动审批悬停：`diff=0.0277, delta=0.0399`；按压：`mean=0.0, max=0.0`
  - 深色完全访问悬停：`diff=0.0273, delta=0.0376`；按压：`mean=0.0, max=0.0`
  - 已人工查看浅色与深色实际窗口截图，确认「完全访问」胶囊悬停背景与右侧发送按钮高度协调、无裁切或闪动。

## 边界

- 仅调整对话输入框审批模式入口（`ApprovalModePicker`）的悬停背景色，未改动审批菜单内部行或页面其他按钮样式。
- 验证完成后已清理临时构建目录 `build/DerivedData-approval-trigger-hover` 与临时截图 `build/approval-hover-*.png`。
