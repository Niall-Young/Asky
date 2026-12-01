# 全球时区与全量汇率换算升级验证（2026-12-01）

## 改动摘要

1. **时区全量覆盖与新语法**
   - 新增 `Packages/KulaCore/Sources/DirectActions/TimeZoneData.swift`，收录 248 个 ISO 3166-1 国家/地区主 IANA 时区映射（基于 IANA `zone.tab` 及多时区国家主时钟覆写）与精选别名（缩写、机场三字码、中英文非 IANA 热门城市）。
   - 升级 `Packages/KulaCore/Sources/DirectActions/TimeZoneConverter.swift`：
     - 四层解析：`aliases` → Foundation 全量 `TimeZone.knownTimeZoneIdentifiers`（~440+ 城市，含变音符号折叠）→ 248 个国家/地区 `zh_Hans`/`zh_Hant`/`en_US_POSIX` 本地化名称 → 全量 Foundation 本地化时区名称。
     - 支持多词国家/城市与时间自由组合（如 `时区 南非`、`南非现在几点`、`South Africa 9am`、`Cape Town 10:00 to Beijing`）。
     - 新增**时差查询**（`时差 纽约 东京`、`时差 南非`、`北京和纽约时差`、`diff london and tokyo`）与**多城市世界时钟**（`东京, 纽约, 南非`）。
     - `TimeZonePresentation.name(for:)` 支持将非预设 IANA 时区优先本地化为国家/地区名；`TimeZoneEndpoint.badgeText` 同时支持时差与跨天标记，并接入 `LauncherView.swift`、`LauncherModel.swift` 与 `IntentRouter.swift`。

2. **汇率全量覆盖与符号前置**
   - 升级 `Packages/KulaCore/Sources/DirectActions/Currency.swift` 与 `CurrencyPresentation.swift`：
     - 币种集合扩展至 166 种 ISO 4217 法币，利用 Foundation `zh_Hans`/`zh_Hant`/`en_US_POSIX` 自动补全本地化币种名称，并扩充高频中英文与符号别名。
     - 支持货币符号前置（`$100`、`€20 to cny`、`£50`、`¥500`/`￥500`、`HK$250`、`NT$300`）。
     - 主数据源切换为 Open ExchangeRate-API（`https://open.er-api.com/v6/latest/EUR`），保留 ECB XML 自动兜底与本地 6 小时磁盘缓存；同步更新中英文 `Core.strings`。

## 实测验证结果

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（全部 16 个 Swift Testing 套件共 91+ 项测试与 9 项 XCTest 全部通过）。
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter "TimeZoneConverterTests|CurrencyCompletionTests|CurrencyLoadingTests|RouterTests"`：通过（含新增的 `globalCountriesCitiesAndAirports`、`timeDifferenceAndMultiCityWorldClock`、`globalCurrenciesAndPrefixSymbols`、`openERJSONParsingAndFallback`）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO`：通过（`** BUILD SUCCEEDED **`）。
