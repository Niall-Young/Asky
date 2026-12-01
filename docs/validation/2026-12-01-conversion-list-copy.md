# 换算结果列表与答案操作验证（2026-12-01）

## 问题

1. 汇率与时区换算的「其他货币」/「其他时区」分组标题让双卡与列表之间间距过大，像被切开；首项用双卡特殊展示，与下方列表割裂。
2. 汇率、时区、单位换算结果只读，无法用键盘选中滚动或复制；计算器也缺少更多操作。

## 改动摘要

- `App/Sources/LauncherView.swift`：汇率与时区不再显示双卡和分组标题，所有目标交给 `ResultList`，以 `ConversionResultRow` 渲染（行高、圆角选中、悬停、点击与搜索结果一致；汇率为国旗 + 名称、时区无图标仅名称 + 代码或偏移 + 右侧等宽数值，时区附日期偏移）。单位换算结果卡底部加悬浮操作区。删除旧的双卡、副列表及其布局常量。
- `App/Sources/LauncherModel.swift`：汇率行带 `.copy("%.2f")`、时区行带 `.copy(formattedTime)`；`selectedActionResult` / `submit` 不再排除换算结果。新增 `CalculationAnswer` / `selectedCalculationAnswer`，计算器、单位换算、汇率、时区共用更多操作：「将答案放入搜索栏 ⌘↵」（如 `7.00 CNY`）和「拷贝计算 ⇧⌘↵」（如 `1 USD = 7.00 CNY`）。在这些结果上，这两个固定快捷键优先于「询问 AI」。单位换算只有一张卡，`↑` / `↓` 不移动选中。
- `App/Sources/LauncherActions.swift`：新增 `fillAnswer`、`copyCalculation` 两种操作类型。
- `App/Resources/{zh-Hans,en}.lproj`：删除旧的分组文案，新增两条操作文案。
- `App/Tests/LauncherCalculationRegression.swift`：原来断言「换算只读」，改为断言复制主操作、更多操作标题、答案/算式文本、汇率 `↓` 选中，以及 ⌘↵ 写回搜索栏。

## 实测验证结果

- `cd Packages/KulaCore && swift test`：通过（64 + 91 tests）。
- `xcodegen generate` + `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：BUILD SUCCEEDED。
- `python3 App/Tests/run-launcher-calculation-regression.py`：连续 3 次通过（亮/暗外观）。此前有一次在「currency answer actions」处失败、未能复现，已在断言信息里加入实际值，便于再次出现时定位。`--currency-only`：通过。
- 人工查看 `build/currency-selected-NSAppearanceNameAqua.png`：列表首行紧贴分隔线，选中行圆角底色正确，左下为「复制结果 ↵」，右下为「更多 ⌘K」。人工查看 `build/unit-2.0-NSAppearanceNameAqua.png`：单位卡底部显示同样的操作区。
- 未执行：在真机上按 ⌘↵ / ⇧⌘↵ 的实际按键检查（逻辑已由回归测试经 `performLauncherAction` 覆盖）。
- 追加（时区去图标）：Debug 构建 `BUILD SUCCEEDED`，`run-launcher-calculation-regression.py` 通过，`cd Packages/KulaCore && swift test` 通过。
