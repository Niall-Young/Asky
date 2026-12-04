# 人设与记忆文档卡片按钮位置及编辑态格式统一验证

日期：2026-12-04

## 变更范围

- `App/Sources/SettingsStyle.swift`：为 `SettingsMultilineTextEditor` 增加 `isEditable: Bool = true` 参数，在只读态保持 `isSelectable = true`、`isEditable = false` 且关闭编辑焦点与未提交输入法组合，切入编辑态时自动聚焦，避免在只读与编辑态之间切换不同渲染组件。
- `App/Sources/AgentSettingsView.swift`：
  - 将 `SoulEditorSubpage`、`MemoryManagerSubpage`、`MemoryTopicEditorSubpage` 原先位于右上角顶栏的「在访达中显示」按钮移至 `SettingsMarkdownDocumentCard` 标题栏中与「编辑」同一位置。
  - 点击「编辑」进入编辑态后隐藏「在访达中显示」，仅显示「取消」与「保存」。
  - `SettingsMarkdownDocumentCard` 在默认只读态与编辑态统一使用同一个 `SettingsMultilineTextEditor`（通过 `isEditable: isEditing` 切换），消除此前默认态 SwiftUI `Text`（13.5pt、无段间距）与编辑态 `NSTextView`（14pt、`paragraphSpacing = 6`、`minHeight`）混用导致的突然增高与排版跳动。

## 已执行检查

1. `python3 App/Tests/check-localization.py`
   - 结果：通过（`PASS: 223 Swift sources; language parity, format arguments and static localization keys`）
2. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（全部 XCTest 与 16 个 Swift Testing 套件共 92 项测试全部通过）
3. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`
   - 结果：通过（`BUILD SUCCEEDED`）
