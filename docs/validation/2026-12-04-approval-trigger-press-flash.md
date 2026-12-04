# 审批模式入口点击无颜色闪动

## 改动

- 在 `App/Sources/AgentView.swift` 中新增静态按钮样式 `ApprovalModeTriggerButtonStyle`（直接返回 `configuration.label`，不响应 macOS `.buttonStyle(.plain)` 的按压态变暗/闪动），将 `ApprovalModePicker` 从 `.buttonStyle(.plain)` 切换为 `.buttonStyle(ApprovalModeTriggerButtonStyle())`。
- 保留原有菜单开关逻辑、`.actionArrowCursor()`、命中热区及辅助功能属性。
- 在 `App/Tests/ApprovalMenuRegression.swift` 中补充 `maxChannelDiff` 与「自动审批 / 完全访问」双模式按压静止断言，收紧按压像素差异阈值（`mean < 0.001 && max < 0.02`）。

## 已执行

- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（91 tests in 16 suites + XCTest 全部通过）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData-approval-trigger-press -skipPackageUpdates build`：构建成功（`** BUILD SUCCEEDED **`）。
- `ASKY_DERIVED_DATA=build/DerivedData-approval-trigger-press python3 App/Tests/run-agent-reply-regression.py --approval-menu-hover`：通过：
  - 浅色自动审批 / 完全访问按压差异：`mean=0.0, max=0.0`
  - 深色自动审批 / 完全访问按压差异：`mean=0.0, max=0.0`
  - 审批菜单上下行悬停、移出、按下高亮及模式切换均通过，并已人工查看浅色与深色实际窗口截图。

## 边界

- 仅移除对话输入框中审批模式触发按钮（`ApprovalModePicker`）的点击颜色闪动，未改动审批菜单内部行（`GlassRowButtonStyle`）的悬停/按压反馈与其他页面的 `.buttonStyle(.plain)` 按钮。
- 验证完成后已清理临时构建目录 `build/DerivedData-approval-trigger-press` 与临时截图 `build/approval-hover-*.png`。
