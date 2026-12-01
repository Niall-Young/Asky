# 新台币（TWD）货币图标修复验证（2026-12-01）

## 改动摘要

- 在 `Packages/KulaCore/Sources/DirectActions/CurrencyPresentation.swift` 的 `regionOverrides` 中增加 `"TWD": "CN"`，解决中国大陆地区 macOS 系统字体屏蔽 `🇹🇼` 导致新台币显示为缺字方框 `☒` 的问题；已检查全部 166 种支持币种的 CoreText 渲染结果，仅 `TWD` 存在该问题。
- 在 `Packages/KulaCore/Tests/DirectActionsTests/CurrencyCompletionTests.swift` 中补充 `CurrencyPresentation.flag(for: "TWD") == "🇨🇳"` 断言。

## 实测验证结果

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（全部测试套件 91 tests in 16 suites 及 XCTest 全部通过）。
