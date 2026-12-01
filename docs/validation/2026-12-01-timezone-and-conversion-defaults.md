# 聚焦搜索时区换算与默认换算目标配置验证

日期：2026-12-01

## 变更概要

1. **时区计算与换算（`DirectActions` / `Router` / `Launcher`）**：
   - 新增 `TimeZoneConverter`、`TimeZonePresentation`、`TimeZoneQuery`、`TimeZoneConversionResult`（`Packages/KulaCore/Sources/DirectActions/TimeZoneConverter.swift`）。
   - 支持 `UTC 8`、`UTC 8:30`、`8:30am PST`、`东京 9点半`、`北京时间 8点`、`UTC+8 14:00`、`14:30Z`、`东京时间`、`UTC 8 to Tokyo`、`UTC 8 转 纽约` 等表达；普通搜索词（如 `UTC`、`北京`、`Tokyo`）保持普通搜索路由。
   - 单时区输入默认换算为目标时区（默认北京时间 `Asia/Shanghai`）展示在顶部双卡片，并在下方列表展示其余常用世界时区（含跨日偏移标记 `+1天` / `-1天`）；显式指定源与目标时区时仅展示目标时区。
2. **汇率与时区默认目标配置（`SettingsPreferences` / `SettingsView` / `Currency` / `ToolService`）**：
   - `SettingsPreferences` 新增 `defaultCurrencyCode`（默认 `CNY` 人民币）与 `defaultTimeZoneIdentifier`（默认 `Asia/Shanghai` 北京时间），旧版配置解码自动回填默认值。
   - `Settings › 搜索与导航` 新增「换算默认值」分组，可配置「默认目标时区」与「默认目标货币」。
   - `CurrencyPresentation.targetCodes(from:preferredTarget:)`、`CurrencyQuery.parse(_:defaultTarget:)`、`ExchangeRateService.conversions(_:preferredTarget:allowNetwork:)`、`ToolService.launcherCurrencyResults` 与 `IntentRouter` 均接入可配置默认值。
3. **本地化与测试**：
   - 补齐 `Core.strings`、`Launcher.strings`、`Localizable.strings` 的中英文文案。
   - 新增 `TimeZoneConverterTests`，扩展 `CurrencyCompletionTests`、`RouterTests` 与 `LauncherCalculationRegression`。

## 实测验证结果

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（全部 16 个测试套件共 91 项测试通过，含新增的 `TimeZoneConverterTests`、`CurrencyCompletionTests.configurableDefaultTargetCurrency` 与 `RouterTests.timeZoneAndCustomDefaults`）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build`：通过（`** BUILD SUCCEEDED **`）。

## 后续优化（2026-12-01）

- 扩展自然语言与零记忆触发：支持「时区 / 世界时间 / tz / time in ...」统一入口、中文区域/系统本地化时区名（如「太平洋时间」「东部时间」「Pacific Time」）、东西时区编号（如「东八区」「西八区 9点」「零时区」）以及「太平洋现在几点 / 东京几点」问句形式。
- 移除时区卡片、列表与设置项中的国旗 emoji，避免地区缺字（如 `🇹🇼` 豆腐块）并保持界面简洁，列表改用单色地球图标。
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter TimeZoneConverterTests`：8/8 项测试通过。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build`：通过（`** BUILD SUCCEEDED **`）。

## 换算列表视觉重构（2026-12-01）

- 移除时区列表中的重复地球图标与每行右侧重复的「时区」「汇率」类型标签。
- 移除时区顶卡、时区列表与汇率列表中的所有中点（`·`）拼接：
  - 时区顶卡跨日偏移（`+1天` / `-1天`）改为卡片右上角胶囊标记，`UTC` 不再重复显示相同副标题。
  - 时区列表改为左栏「城市名 + 次要偏移（去重）」、右栏「次要跨日偏移 + 等宽右对齐时间」的双栏排版，与顶卡左右边距对齐。
  - 汇率列表改为左栏「国旗 + 货币名 + 次要货币代码」、右栏「等宽右对齐换算金额」的双栏排版。
- 实测验证：
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/KulaCore --filter "TimeZoneConverterTests|CurrencyCompletionTests|CurrencyLoadingTests|RouterTests"`：通过（Router 27/27、DirectActions 15/15）。
  - `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`** BUILD SUCCEEDED **`）。
  - `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-calculation-regression.py --currency-only`：通过（浅色与深色外观均通过断言，并实查 `build/timezone-pacific-NSAppearanceNameAqua.png`、`build/currency-NSAppearanceNameAqua.png`、`build/currency-NSAppearanceNameDarkAqua.png` 视觉排版）。
