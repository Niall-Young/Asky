# 多语言支持（日语 / 韩语 / 西班牙语）验证记录

- 日期：2026-12-02
- 范围：
  - [ApplicationLanguage.swift](../../Packages/KulaCore/Sources/ToolService/ApplicationLanguage.swift)：新增 `japanese ("ja")`、`korean ("ko")`、`spanish ("es")` 枚举项。
  - [SettingsView.swift](../../App/Sources/SettingsView.swift)：在「通用 › 应用语言」下拉菜单中新增 `日本語`、`한국어`、`Español`。
  - [CoreLocalization.swift](../../Packages/KulaCore/Sources/Contracts/CoreLocalization.swift)：支持所有已打包语言及区域语言码回退（如 `ja-JP`、`ko-KR`、`es-419`），新增 `normalizedLanguage(_:)`。
  - [ToolResultCard.swift](../../Packages/KulaCore/Sources/Contracts/ToolResultCard.swift) 与 [ConfirmationCenter.swift](../../App/Sources/ConfirmationCenter.swift)：将日期、星期、时长、默认分类标题及确认弹窗文案/标点从仅区分中英文扩展至完整支持 `zh-Hans`、`en`、`ja`、`ko`、`es`。
  - [TimeZoneConverter.swift](../../Packages/KulaCore/Sources/DirectActions/TimeZoneConverter.swift) 与 [Currency.swift](../../Packages/KulaCore/Sources/DirectActions/Currency.swift)：补充 `ja`、`ko`、`es` 地区的国家/时区/币种本地化别名解析。
  - `App/Resources/{ja,ko,es}.lproj/{InfoPlist,Plugins,Clipboard,Launcher,Localizable}.strings` 与 `Packages/KulaCore/Sources/Contracts/Resources/{ja,ko,es}.lproj/Core.strings`：完整翻译全部 6 张字符串表；同步补齐 `en.lproj` 与 `zh-Hans.lproj` 中缺失的 2 条搜索窗口快捷键文案键。
  - [check-localization.py](../../App/Tests/check-localization.py)、[ApplicationLanguageTests.swift](../../Packages/KulaCore/Tests/ToolServiceTests/ApplicationLanguageTests.swift)、[CoreLocalizationTests.swift](../../Packages/KulaCore/Tests/ContractsTests/CoreLocalizationTests.swift)：将本地化一致性校验与单元测试扩展至 5 种语言。

## 已运行的验证

1. 本地化键与占位符一致性校验：
   - 命令：`python3 App/Tests/check-localization.py`
   - 结果：`PASS: 215 Swift sources; language parity, format arguments and static localization keys`
2. 字符串文件语法校验：
   - 命令：`plutil -lint App/Resources/*.lproj/*.strings Packages/KulaCore/Sources/Contracts/Resources/*.lproj/*.strings`
   - 结果：全部 30 个 `.strings` 文件均返回 `OK`。
3. KulaCore 单元测试：
   - 命令：`cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：全部测试通过（0 失败），含 `ApplicationLanguageTests` 与 `CoreLocalizationTests` 的 `ja`/`ko`/`es` 及区域码回退用例。
4. Xcode 工程生成与 macOS Debug 构建：
   - 命令：`xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：`BUILD SUCCEEDED`；已核实 `Asky.app/Contents/Resources/` 与 `KulaCore_Contracts.bundle/Contents/Resources/` 均包含 `zh-Hans.lproj`、`en.lproj`、`ja.lproj`、`ko.lproj`、`es.lproj`。
