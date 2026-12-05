# 设置分组卡片去边框与浅灰底色微调验证（2026-12-05）

## 变更范围

- [SurfaceWindow.swift](../../App/Sources/SurfaceWindow.swift)：将设置分组卡片（cell）亮色背景 `SolidWindowPalette.cardBackground` 由 `#F6F6F6` 调浅为 `#F9F9F9`（暗色模式保持 `#212121`）。
- [SettingsStyle.swift](../../App/Sources/SettingsStyle.swift)：在 `SettingsForm.sectionCards` 与 `SettingsCardSurface` 中移除标准对比度下的 `1 pt` 外描边，仅在系统增强对比度（`contrast == .increased`）时保留描边。
- [AgentSettingsView.swift](../../App/Sources/AgentSettingsView.swift)：同步移除 Agent 设置页分组卡片在标准对比度下的 `1 pt` 外描边（Markdown 文档卡在编辑聚焦时仍保留聚焦边，增强对比度时保留描边）。
- [design-system.md](../design-system.md)：同步更新 2026-12-05 设置窗口分组卡片底色与无边框说明。

## 已执行验证

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（exit code 0，92 tests in 16 suites + ToolServiceTests 9 tests 全部通过）。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build CODE_SIGNING_ALLOWED=NO`：通过（exit code 0，`** BUILD SUCCEEDED **`）。
