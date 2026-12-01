# 换算副列表分组优化验证（2026-12-01）

## 问题

汇率（及时区）换算结果中，双卡与下方其他货币列表之间留有约 29 pt 无归属空白，列表滚动时在顶部被硬切，视觉上像被切割。

## 改动摘要

- `App/Sources/LauncherView.swift`：`ConversionPairView` 增加 `bottomPadding`；有副列表时双卡底部留白 20 → 8 pt（`LauncherLayout.conversionPairListHeight`）。
- 副列表上方新增 30 pt 分组标题「其他货币」/「其他时区」（12/500、`kTextSubtle`、左缘 28 pt），高度计入列表预算。
- 副列表滚动区加顶部 8 pt / 底部 12 pt 渐隐遮罩。
- `App/Resources/{zh-Hans,en}.lproj/Localizable.strings` 增加两条文案。

## 实测验证结果

- `xcodegen generate` + `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：BUILD SUCCEEDED。
- 未执行：运行时截图目视检查（需用户在应用内确认）。
