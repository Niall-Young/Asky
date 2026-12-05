# 人设与记忆文档子页标题、按钮布局及默认直接编辑验证

日期：2026-12-05

## 变更范围

- `App/Sources/AgentSettingsView.swift`：
  - `SoulEditorSubpage` 顶部导航标题直接显示 `SOUL.md`，`MemoryManagerSubpage` 顶部导航标题直接显示 `MEMORY.md`，`MemoryTopicsSubpage` 在仅有 1 份主题文件时顶栏直接显示该文件名（如 `projects.md`）并隐藏卡片上方重复的文件名标题行（多份主题文件时顶栏保持「主题记忆」，各卡片显示对应文件名）。
  - `SettingsMarkdownDocumentCard` 移除「编辑」切换按钮与只读态分支，默认打开即直接可编辑（使用 `SettingsMultilineTextEditor`，支持防抖自动保存、失焦/返回/退出时立即落盘）。
  - 将「在访达中显示」移至卡片下方左侧，将「恢复默认人设模板」（`SOUL.md`）与「删除」（主题记忆）移至卡片下方右侧。

## 已执行检查

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（`ToolServiceTests` 9/9 通过，Swift Testing 16 个套件共 92 项测试全部通过）
2. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`
   - 结果：通过（`BUILD SUCCEEDED`）
3. `python3 App/Tests/check-localization.py`
   - 结果：未通过（因仓库既有其他文件 `ContentPreviewWindow.swift` 与 `ComposerCardViews.swift` 缺少本地化键；本次修改的 `AgentSettingsView.swift` 无缺失键）
