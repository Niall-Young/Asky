# H6 — Dialog Response Order, Cursor Leakage & Menu Icon Layout

- **Hotspot ID**: `H6-dialogs-and-cursor`
- **Historical Fix Commits**: `821dc568`, `6cdf6b43`, `0095a6bf`, `2cfd3a9f`, `adaa1eb8`, `c1b910e9`, `975956c6`, `4542ac6d`
- **Affected Paths**: `App/Sources/AppDialogModifier.swift`, `App/Sources/AppDialogPresenter.swift`, `App/Sources/Settings/Components/SettingsDialog.swift`, `App/Sources/ChatDeleteConfirmDialog.swift`, `App/Sources/Launcher/SnippetForm.swift`, `App/Sources/ContentPreviewWindow.swift`

## 故障现象（Symptoms）
1. 模型或外部 MCP 删除确认弹窗点击「删除」后毫无反应。
2. 鼠标悬停在确认弹窗、思考强度浮层、片段占位符菜单或设置弹窗上时，指针变成 I-Beam 文本输入光标或在箭头与输入态间高频闪烁。
3. 确认弹窗出现多余右上角关闭按钮、多余内元素阴影，或更多操作菜单左侧多出空图标占位。

## 引爆根因（Root Cause & Blast Chain）
1. **回调与状态清空顺序颠倒**：先将 `isPresented = false` 触发上层可选绑定（如 `pendingDeleteTarget = nil`）清空，随后才调用 `onResponse(.confirmed)`，导致删除闭包读取到 `nil` 目标而静默空转。
2. **底层 `NSTextView` 未检查遮挡**：弹出层下方的 `NSTextView` 持续响应 `cursorUpdate(with:)` / `mouseMoved(with:)`，将光标覆盖为 I-Beam。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 所有弹窗确认/取消操作必须**先调用 `onResponse(...)`，再置 `isPresented = false`**（E18）。
- [ ] 凡位于浮层/菜单/顶栏下方的 `NSTextView`，必须用 `ActionArrowCursor.applyIfCovered` 守卫 `cursorUpdate(with:)` 与 `mouseMoved(with:)`（E13）。
- [ ] 确认弹窗不放右上角关闭按钮；菜单项图标与占位严格遵循 E16 规范。

## 必跑验证命令（Verification）
```sh
python3 App/Tests/run-settings-regression.py --model-delete-dialog
python3 App/Tests/run-launcher-window-regression.py --file-preview
python3 App/Tests/run-launcher-window-regression.py --snippets
```
