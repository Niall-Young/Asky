# 明确换算双卡布局、单向箭头与单位全称验证（2026-12-01）

## 改动摘要

- `Packages/KulaCore/Sources/DirectActions/UnitConverter.swift`、`Packages/KulaCore/Sources/Contracts/Resources/{zh-Hans,en}.lproj/Core.strings`：为全部内置单位补充本地化全称（`fromName` / `toName`，支持中英文）与规范单位缩写（`fromAbbreviation` / `toAbbreviation`，无独立缩写的「斤」「两」为 `nil`），同时保留原 `fromSymbol` / `toSymbol` 与 `display` 兼容行为。
- `App/Sources/LauncherModel.swift`：记录汇率查询是否为多币种列表（`currencyShowsAll`），新增 `explicitCurrencyConversion`、`explicitTimeZoneConversion` 与 `isCardOnlyConversion`，确保仅在单目标明确换算时以双卡展示并锁定键盘选中在首项。
- `App/Sources/LauncherView.swift`：
  - 将 `ConversionPairView` 中间连接图标由双向 `arrow.left.arrow.right` 改为单向向右箭头（`arrow.up` 顺时针旋转 90°）。
  - 单位换算双卡标题显示本地化全称、副标题显示规范单位缩写（如「千米 / km → 厘米 / cm」、「米 / m → 英寸 / in」）。
  - 明确目标的汇率换算（如 `100 USD CNY`）与明确目标的时区换算（如 `UTC 8 to Tokyo`、`太平洋时间 12:20 in 南非`）复用同一双卡结构；未指定目标的多币种/多时区查询（如 `1美元`、`UTC 8`）继续以列表展示。
- `Packages/KulaCore/Tests/DirectActionsTests/DirectActionsTests.swift`、`App/Tests/LauncherCalculationRegression.swift`：补充单位全称/缩写断言以及明确汇率、明确时区双卡与键盘选中回归检查。

## 实测验证结果

- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/KulaCore`：通过（含新增 `unitDisplayNamesAndAbbreviations`）。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate` + `xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build CODE_SIGNING_ALLOWED=NO`：`BUILD SUCCEEDED`。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-calculation-regression.py --currency-only`：亮/暗外观均通过（覆盖单位换算、汇率列表与明确汇率双卡、时区列表与明确时区双卡）。
- 人工核查渲染截图：
  - `build/unit-100000.0-NSAppearanceNameAqua.png`：显示「千米 / km → 厘米 / cm」双卡与底部操作栏。
  - `build/currency-explicit-NSAppearanceNameAqua.png`：显示「🇺🇸 美元 / USD → 🇨🇳 人民币 / CNY」双卡。
  - `build/timezone-explicit-NSAppearanceNameAqua.png` / `DarkAqua.png`：显示「UTC → 东京 / UTC+9」双卡。
  - `build/currency-NSAppearanceNameAqua.png`、`build/timezone-NSAppearanceNameAqua.png`：未指定目标的 `1美元`、`UTC 8` 仍保持列表展示。
