# 设置页列表扁平化改造验证

日期：2026-12-04

## 变更范围

- `App/Sources/SettingsExclusionList.swift`：移除 `SettingsInsetBox` 白卡套灰框容器；将 `SettingsEditableList`（及其封装 `SettingsExclusionList`）改为直接输出独立 `Section`，标题与 `+ 添加` 按钮通过 `SettingsListHeader` 置于分组标题栏右侧，条目直接平铺为卡片内的标准行（复用 `SettingsForm` 统一内边距与 `1 pt` 分隔线），并将删除确认弹窗 `.appDialog` 挂载在常驻的 `header` 上以保持有效窗口锚点且不破坏 `ForEach(sections:)` 解析。
- `App/Sources/SettingsView.swift`：
  - 搜索与导航：移除外层「文件搜索范围」包裹卡片，「包含的文件夹」与「排除的目录名」各自作为独立顶层 `Section`。
  - 剪贴板：将「排除的应用 Bundle ID」从「剪贴板」卡片中拆出为独立 `Section`。
  - 来源：将「授权的备忘录文件夹」改为独立扁平 `Section`，移除冗余子标题与 `SettingsInsetBox`，将「连接 / 刷新」按钮移至分组标题右侧，各文件夹直接作为开关行平铺展示。
- `docs/design-system.md`：补充设置页列表扁平化规范。

## 已执行检查

1. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`
   - 结果：通过（`BUILD SUCCEEDED`）
2. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（全部 XCTest 与 16 个 Swift Testing 套件共 92 项测试全部通过）
3. `rg -n "SettingsInsetBox" App Packages`
   - 结果：通过（源码中无残留 `SettingsInsetBox` 引用）
