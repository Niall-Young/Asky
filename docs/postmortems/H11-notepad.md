# H11 — Built-in Notepad Window, Markdown Editor & Multi-Note Store

- **Hotspot ID**: `H11-notepad`
- **Historical Fix Commits**: `issue-74`
- **Affected Paths**: `App/Sources/Notepad/`, `App/Sources/Launcher/LauncherModel+Notepad.swift`, `App/Sources/Settings/Pages/Extensions/NotepadExtensionSettingsView.swift`, `Packages/KulaCore/Sources/Contracts/Notepad*`, `Packages/KulaCore/Sources/LocalStore/NotepadStore.swift`

## 故障现象（Symptoms）
1. 独立记事本窗口脱离 `WindowSurface.glassContentView` 封装，在关闭液态玻璃时背景透明，或浮层下 `NSTextView` 泄漏 I-Beam 光标。
2. 记事本停用后快捷键仍残留生效，或多显示器切换后窗口坐标越界跑到不可见屏幕外。
3. IME 中文输入期间触发实时 Markdown 渲染导致选区跳位或字符丢失。

## 引爆根因（Root Cause & Blast Chain）
1. **玻璃底板与光标守卫缺失**：自定义面板未配对 `.windowSurfaceBackground(in:)`，且编辑器未在 `cursorUpdate`/`mouseMoved` 接入 `ActionArrowCursor.applyIfCovered`。
2. **持久化边界未收口**：窗口 frame 未按当前可见显示器 `visibleFrame` 钳制，扩展禁用开关未联动注销热键。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] `NotepadPanel` 始终经由 `WindowSurface.glassContentView` + `.windowSurfaceBackground(in:)` 构建（E4、E26）。
- [ ] Markdown 编辑器保留 IME marked-text 保护与 E13 光标遮挡守卫。
- [ ] 验证 `NotepadStore` SQLite 持久化、多屏 frame 钳制与 `notepadEnabled == false` 时的快捷键屏蔽。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter NotepadStoreTests)
python3 App/Tests/run-notepad-regression.py
```
