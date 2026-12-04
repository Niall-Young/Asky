# 2026-12-04 聚焦搜索与剪贴板搜索流畅度及防闪烁验证

## 变更范围

- `App/Sources/ClipboardWindow.swift`：搜索输入变化时不再先清空 `items = []` 导致列表销毁并闪现空态；保留旧列表直到新页返回后再原子替换；打开窗口首次加载期间不闪现空态；将剪贴板搜索防抖从 `150ms` 降至 `50ms`（清空搜索时 `0ms`）。
- `Packages/KulaCore/Sources/ToolService/ClipboardSearch.swift`：预先归一化查询词与拼音字节，先执行内存文本匹配再检查文件可用性（避免对未命中行做磁盘 I/O），仅在直接匹配失败且存在拼音查询词时才惰性构建 `PinyinCandidate`（上限 512 段）。
- `Packages/KulaCore/Sources/Contracts/Pinyin.swift`：为大文本构建 `PinyinCandidate` 增加了折叠前的标量前缀上限，新增短路布尔匹配 `PinyinMatcher.matches(queryBytes:in:)`、`PinyinMatcher.prewarm()` 与预编译命令名匹配重载。
- `Packages/KulaCore/Sources/Search/SearchCoordinator.swift`：一次性 `FuzzyMatch.score(_:in:)` 仅在需要拼音匹配时才构建 `PinyinCandidate`。
- `Packages/KulaCore/Sources/Search/Providers.swift`：为 `AppsProvider` 新增纯内存 `searchCached(_:limit:)`，不触盘、不阻塞。
- `Packages/KulaCore/Sources/ToolService/LauncherFileSearch.swift`：取消中的 `NSMetadataQuery` 直接停止并释放，不再在串行 `queryQueue` 上继续遍历提取最多 4000 条旧结果阻塞下一次按键搜索。
- `App/Sources/LauncherModel.swift`：
  - 后台预热 `PinyinMatcher.prewarm()`，并预构建内置搜索命令与插件命令的拼音/模糊候选，避免每次按键在 `@MainActor` 重复构建。
  - 修复 `rebuildProviders()` 每次打开启动器都先将 `chromeBookmarkAccessAllowed` 重置为 `false`，随后异步检查完成又中途取消并重启搜索导致的卡顿。
  - 热缓存命中时同步更新应用搜索结果（`0ms` 延迟、消除英文名查中文应用时的逐字闪烁），将慢速源防抖从 `100ms` 缩短至 `60ms`。
  - 窗口搜索在已有 `windowSnapshot` 时立即同步过滤；文件夹、标签页/书签、插件搜索在输入时不再先清空列表再等待防抖。

## 已执行验证

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（含新增 `PinyinTests.preparedBooleanMatchAndLargeInputBound` 与 `SearchTests` 中 `AppsProvider.searchCached` 断言）。
2. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：`** BUILD SUCCEEDED **`。
