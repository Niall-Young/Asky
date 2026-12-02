# 快捷键录制 Popover 与全局热键暂停修复验证

日期：2026-12-02

## 变更范围

- [AppModel.swift](../../App/Sources/AppModel.swift)：新增 `onHotKeyRecordingChange` 回调。
- [AskyApp.swift](../../App/Sources/AskyApp.swift)：录制快捷键期间暂停全部 4 个 Carbon 全局热键（防止按下已有全局快捷键如 `⌥ Space` 时截走按键并关闭设置窗口），退出录制后统一恢复。
- [SettingsEditingWindow.swift](../../App/Sources/SettingsEditingWindow.swift)：录制态优先将 `keyDown` 交给当前 `HotKeyRecorderField`，避免 `EditMenu` 菜单热键拦截录制输入。
- [LocalShortcuts.swift](../../App/Sources/LocalShortcuts.swift)：新增 `conflictingShortcutTitle(for:shortcut:)`，用于返回具体的冲突功能名称。
- [SettingsView.swift](../../App/Sources/SettingsView.swift)：
  - 为 `HotKeyRecorderField` 增加录制 Popover（`esc` 取消标签 + 实时键帽 + 固定高度提示区，避免布局偏移）；
  - 录制失败（全局快捷键缺少 `⌘/⌥/⌃`、与全局/本地快捷键冲突、或已被系统占用）时键帽与提示文字同步变红并展示具体原因；
  - 防止打开快捷键设置页时首个录制框自动获取焦点弹出 Popover，仅在点击录制框后进入录制态。
- [LocalShortcutsRegression.swift](../../App/Tests/LocalShortcutsRegression.swift)：补充录制态全局热键暂停/恢复、`Shift+C` 拒收提示与 `⌃ Space` 冲突提示断言。
- `App/Resources/{en,es,fr,ja,ko,pt,zh-Hans,zh-Hant}.lproj/Localizable.strings`：补齐新增 6 条录制与错误提示的多语言文案。

## 实际执行的验证

| 检查项 | 命令 | 结果 |
| --- | --- | --- |
| KulaCore 单元测试 | `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` | 通过（91 tests in 16 suites passed + XCTest 全部通过） |
| 本地化一致性检查 | `python3 App/Tests/check-localization.py` | 通过（215 Swift sources; language parity, format arguments and static localization keys） |
| Asky Debug 构建 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build` | 通过（`** BUILD SUCCEEDED **`） |
| 快捷键回归测试 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --local-shortcuts` | 通过（exit 0，所有持久化、录制暂停/恢复、拒收文案与分发断言通过） |
