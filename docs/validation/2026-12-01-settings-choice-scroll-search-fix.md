# 修复可搜索下拉菜单滚动后搜索结果空白问题

- 日期：2026-12-01
- 范围：[SettingsChoiceMenu.swift](../../App/Sources/SettingsChoiceMenu.swift)、[SettingsRegression.swift](../../App/Tests/SettingsRegression.swift)

## 根因与修复

1. **根因**：在 `SettingsChoiceOverlayView.searchableListContent` 中，列表滚动到底部后再输入搜索词导致 `filteredOptions` 大幅缩减（例如从 21 个时区缩减到 1 个「芝加哥」）时，macOS SwiftUI 的 `ScrollView` + `LazyVStack` 会保留旧的滚动/按需渲染视口缓存，即使 `NSClipView` 滚动偏移已回到顶部，新匹配行仍不被渲染，表现为菜单内容区空白。
2. **修复**：
   - 在 `SettingsChoiceOverlayModel` 中新增 `filteredListRevision`，当搜索词分词结果变化时递增，并在 `searchableListContent` 的 `ScrollViewReader` 上绑定 `.id(model.filteredListRevision)`，每次过滤结果变化时挂载全新的 `ScrollView` 与列表状态，从顶部 `y = 0` 开始渲染（清空搜索词时通过 `.onAppear` 滚动回当前选中项）。
   - 当 `filteredOptions.count <= 40` 时使用立即布局的 `VStack` 渲染，超过 40 项（如 160+ 项的币种全表与宽泛过滤结果）继续使用 `LazyVStack` 保持滚动性能。
3. **回归覆盖**：在 `SettingsRegression.swift --choice-menu` 中新增「先将时区列表滚到底部再搜索 `芝加哥`」以及「先将 160+ 币种列表滚到底部再搜索 `a`（> 40 项）与 `USD`（1 项）」的断言与浅/深色截图校验。

## 实际执行的验证

- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --choice-menu`：通过（`Settings choice menu: morphing glass overlay, zero NSPopUpButton, selection, close and light/dark renders passed`），验证滚动后过滤会重建 `NSScrollView` 并重置滚动偏移到顶部。
- 人工查看本次新构建生成的原生设置窗口截图：`build/settings-choice-timezone-scroll-search-light.png`、`build/settings-choice-timezone-scroll-search-dark.png`、`build/settings-choice-currency-broad-search-dark.png`、`build/settings-choice-currency-search-dark.png`，确认滚动后搜索「芝加哥」「a」「USD」结果均正常显示在列表顶部。
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（91 tests in 16 suites passed）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`BUILD SUCCEEDED`）。
