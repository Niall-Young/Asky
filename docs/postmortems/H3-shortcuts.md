# H3 — Global, Plugin & Local Shortcut Conflict Checks & Presets

- **Hotspot ID**: `H3-shortcuts`
- **Historical Fix Commits**: `8e60e942`, `98c8fc15`, `d8af9f25`, `4900c83b`, `07ca271a`
- **Affected Paths**: `App/Sources/Settings/Architecture/ShortcutCoordinator.swift`, `App/Sources/LocalShortcuts.swift`, `App/Sources/AskyApp.swift`, `App/Sources/HotKey.swift`, `App/Sources/Settings/Pages/Extensions/WindowManagementSettingsView.swift`, `Packages/KulaCore/Sources/ToolService/WindowTilingCommand.swift`

## 故障现象（Symptoms）
1. 新增窗口分屏预设、多窗口场景或预览缩放快捷键后，与已有全局/应用内快捷键静默冲突，导致按键失效或误触发另一功能。
2. 恢复默认指令或修改应用内快捷键后，旧的 Carbon `HotKey` 注册未同步失效或被抢占。
3. 清除快捷键按钮风格不统一（误用 `xmark` 图标按钮替代标准「清除」文本按钮）。

## 引爆根因（Root Cause & Blast Chain）
1. **枚举分支漏校**：`ShortcutBindingID` 新增 case 或带 Shift 等价缩放键未同步纳入 `ShortcutCoordinator.conflict(...)`。
2. **注册前未查本地冲突**：`AskyApp.swift` 中的 `sync*HotKey*` 直接调用 `try HotKey(...)` 而未先检查 `localConflictMessage(...)` 及订阅 `onLocalShortcutChange`。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 每个 `ShortcutBindingID` case（含 Shift 等价缩放键）都在 `ShortcutCoordinator.conflict(...)` 中全覆盖校验（E17）。
- [ ] `AskyApp.swift` 中每处 `sync*HotKey*` 在 `try HotKey(...)` 前必须检查 `localConflictMessage(...)`，并在 `onLocalShortcutChange` 时重新同步。
- [ ] 快捷键清除控件统一使用 `SettingsButton(L10n.text("清除"))`，不使用 `SettingsIconButton(systemImage: "xmark")`。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter WindowTilingTests)
python3 App/Tests/run-settings-regression.py --local-shortcuts --shortcut-conflicts
```
