# 原生结果卡片头部图标与标题间距调整验证

日期：2026-12-04

## 变更范围

- `App/Sources/ToolResultCardView.swift`：新增 `headerIconTitleSpacing = 12`，将所有原生结果卡片（日历日程、提醒事项、备忘录、信息草稿、快捷指令、记忆、地图路线与地点）顶部 `DataSourceIcon` 与右侧类别标题文字之间的 `HStack` 间距由 `4 pt` 调整为 `12 pt`。

## 已执行检查

1. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：通过（`BUILD SUCCEEDED`）
2. `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`
   - 结果：通过（全部 XCTest 与 16 个 Swift Testing 套件共 92 项测试全部通过）
3. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-agent-reply-regression.py --tool-result-cards`
   - 结果：通过（`Tool result cards regression passed: captured real light/dark AgentWindow renders`），并已目视检查新构建实窗截图 `build/tool-result-cards-light.png` 与 `build/tool-result-cards-dark.png`，确认亮暗模式下卡片头部 logo 与右侧标题文字间距已更新为 `12 pt`
