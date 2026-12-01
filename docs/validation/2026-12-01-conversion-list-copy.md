# 换算副列表选择与复制验证（2026-12-01）

## 问题

汇率与时区换算结果中，「其他货币」/「其他时区」分组标题让双卡与副列表之间间距过大，像被切开；副列表只读，无法用键盘向下选中滚动，也无法复制。

## 改动摘要

- `App/Sources/LauncherView.swift`：移除分组标题与 `conversionListHeader`；双卡有副列表时底部留白 8 → 4 pt，列表顶部 4 pt 内边距兼作渐隐带。新增 `ConversionSelectableList`，汇率与时区副列表共用：行选中为 16 pt 圆角 `kBackgroundSelected`，键盘移动滚动跟随，悬停只改选中；目标卡在第 0 项选中时底色为 `kBackgroundSelected`。换算区域固定填满结果区，底部悬浮 `LauncherActionBar`，列表底部预留操作区高度并渐隐。
- `App/Sources/LauncherModel.swift`：汇率行带 `.copy("%.2f")`、时区行带 `.copy(formattedTime)`；`move` 与 `selectedActionResult` 不再排除汇率/时区，使 `↑` / `↓` 可选、左下显示「复制结果 ↵」，`Return` 复制选中值；新增 `activateConversion(at:)` 供点击卡片或行复制。
- `App/Resources/{zh-Hans,en}.lproj/Localizable.strings`：删除不再使用的两条分组文案。

## 实测验证结果

- `cd Packages/KulaCore && swift test`：91 tests in 16 suites passed。
- `xcodegen generate` + `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -destination 'platform=macOS' build`：BUILD SUCCEEDED。
- 未执行：运行时交互与截图目视检查（键盘选择、滚动跟随、复制内容需用户在应用内确认）。
