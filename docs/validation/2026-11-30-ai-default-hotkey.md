# AI 默认快捷键调整验证

- AI 空白新对话默认快捷键改为 `Ctrl + Shift + A`（`⌃⇧ A`，`kVK_ANSI_A` + `controlKey | shiftKey`）。
- 启动器保持 `Option + Space`（`⌥ Space`），剪贴板历史保持 `Ctrl + Shift + C`（`⌃⇧ C`）。
- 新建配置、旧配置缺少 AI 快捷键字段及设置中的“恢复默认”使用新值；已保存的快捷键保持不变。
- `README.md` 中英文快捷键表已同步更新。

## 实际运行的检查

- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（91 个 Swift Testing 用例与 XCTest 全部通过）。
- `xcodegen generate`：通过。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：`BUILD SUCCEEDED`。
- `python3 App/Tests/run-settings-regression.py --local-shortcuts`：通过，验证 `SettingsPreferences` 缺省解码得到 `kVK_ANSI_A`、`controlKey | shiftKey`、`⌃⇧ A` 及菜单栏 `menuKeyEquivalent == "a"`、`modifierFlags == [.control, .shift]`，并检查生成的浅色/深色设置窗口快照（`build/shortcut-edit-light.png`、`build/shortcut-edit-dark.png`），确认“Open AI chat”显示 `⌃⇧ A`。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc App/Sources/HotKey.swift App/Tests/HotKeyRegression.swift -o build/hotkey-regression && build/hotkey-regression`：通过。

## 验证边界

- 未在实际运行的 Asky 窗口中手动触发 `⌃⇧ A` 全局快捷键验证系统级按键拦截与第三方应用冲突情况。

## 文档维护

- `README.md`：updated，同步中英文“常用入口 / Common Shortcuts”中的 AI 默认快捷键为 `Ctrl + Shift + A`。
- `AGENTS.md`：unchanged，本次仅调整默认快捷键与测试/文档，不改变架构边界、开发命令或持久协作规范。
