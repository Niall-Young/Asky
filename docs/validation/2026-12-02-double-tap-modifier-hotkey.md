# 基础功能键双击全局快捷键支持验证

日期：2026-12-02

## 变更范围

- [HotKey.swift](../../App/Sources/HotKey.swift)：
  - 新增 `DoubleTapModifier`（仅限 `⌃` Control、`⌥` Option、`⇧` Shift、`⌘` Command 四个基础修饰键，拒绝 Caps Lock、Fn/Globe 及多修饰键组合）与 `ModifierDoubleTapDetector` 状态机；
  - `HotKey` 新增对基础修饰键双击（哨兵键码 `0xFFFF` + 单个 Carbon 修饰键位）的全局与本地事件监听支持，并结合 `CGEventSource.secondsSinceLastEventType` 检测按键期间的普通键盘/鼠标/滚轮输入，无需辅助功能权限即可避免 `⌘C` 后紧接 `⌘V` 或组合键释放误触发；
  - 任意 Carbon 全局热键触发时自动重置待定的双击状态；同一修饰键重复注册时返回 `Failure.alreadyInUse`。
- [LocalShortcuts.swift](../../App/Sources/LocalShortcuts.swift)：
  - 为 `LauncherActionShortcut` 增加 `doubleTapModifier` / `isDoubleTapModifier` 属性，并在 `menuKeyEquivalent` 中对双击修饰键返回空串，避免状态栏菜单出现无效快捷键字符。
- [SettingsEditingWindow.swift](../../App/Sources/SettingsEditingWindow.swift)：
  - 录制态优先将 `flagsChanged` 交给当前 `HotKeyRecorderField`，确保修饰键双击事件完整送达。
- [SettingsView.swift](../../App/Sources/SettingsView.swift)：
  - 仅为 4 个全局快捷键（唤起启动器、搜索窗口、打开剪贴板历史、打开 AI 对话）启用 `allowsDoubleTapModifier`，本地快捷键保持原有逻辑；
  - 录制 Popover 新增单次按下/等待第二次按下的实时键帽与提示，冲突时展示红色双键帽与具体冲突功能名称，超时自动恢复空闲提示；
  - 录制框 `HotKeyRecorderField.parse(_:)` 解析双击标签并在固定槽位高亮对应修饰键，右侧展示 `×2`。
- `App/Resources/{en,es,fr,ja,ko,pt,zh-Hans,zh-Hant}.lproj/Localizable.strings`：补齐新增 3 条录制提示的多语言文案。
- [HotKeyRegression.swift](../../App/Tests/HotKeyRegression.swift) 与 [LocalShortcutsRegression.swift](../../App/Tests/LocalShortcutsRegression.swift)：补充 4 个基础修饰键双击注册/冲突/注销、防误触（`⌘C`/`⌘V`、长按、超时间隔、组合键释放、Caps Lock/Fn）、全局录制持久化、跨槽位冲突拦截、本地快捷键拒收及 `×2` 解析断言。

## 实际执行的验证

| 检查项 | 命令 | 结果 |
| --- | --- | --- |
| 本地化一致性检查 | `python3 App/Tests/check-localization.py` | 通过（215 Swift sources; language parity, format arguments and static localization keys） |
| HotKey 独立回归测试 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -swift-version 6 App/Sources/HotKey.swift App/Tests/HotKeyRegression.swift -o build/hotkey-regression && build/hotkey-regression` | 通过（多热键、替换、处理器重装及基础修饰键双击与防误触全部通过） |
| KulaCore 单元测试 | `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test` | 通过（exit 0，全部 Swift Testing 与 XCTest 通过） |
| Xcode 工程生成与 Debug 构建 | `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build` | 通过（`** BUILD SUCCEEDED **`） |
| 快捷键设置与录制回归测试 | `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --local-shortcuts` | 通过（exit 0，并已检查新构建生成的浅色/深色设置窗口截图 `build/shortcut-edit-light.png` 与 `build/shortcut-edit-dark.png`，`⌥ ×2` 与 `⇧ ×2` 对齐清晰） |
