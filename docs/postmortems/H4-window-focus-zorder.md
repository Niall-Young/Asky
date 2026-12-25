# H4 — Window Focus Restoration, Z-Order Suppression & Settings Opacity

- **Hotspot ID**: `H4-window-focus-zorder`
- **Historical Fix Commits**: `9b2b7ffc`, `fb2bb7fe`, `d82740e2`, `ddd7a929`, `2e82a87e`, `9f223602`
- **Affected Paths**: `App/Sources/WindowPresentation.swift`, `App/Sources/Settings/Chrome/SettingsWindow.swift`, `App/Sources/Settings/Chrome/SettingsEditingWindow.swift`, `App/Sources/OutsideClickDismissal.swift`

## 故障现象（Symptoms）
1. 关闭启动器或前台浮窗时，后台原本未激活的设置窗口或 AI 对话窗口被 macOS 自动提至最前抢走焦点。
2. 呼出独立窗口或跨屏切换时，后台设置窗口被误压低、误关闭，或隐藏 Dock 图标时无法切出 AI 窗口。
3. 设置窗口在状态更新时局部闪亮（透明合成叠加常驻 Toast 浮层所致）。

## 引爆根因（Root Cause & Blast Chain）
1. **AppKit 自动晋升次级窗口**：同一进程内关闭 key window 时，AppKit 默认按 window list 晋升下一个可见普通窗口，未通过 `WindowPresentation.allowsAutomaticKeyPromotion` 拦截。
2. **常驻透明 Toast 覆盖层**：设置窗口底层非不透明且常驻 Toast 叠层，导致重绘时产生混合提亮伪影。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 关闭前台窗口绝不自动前置后台设置/AI 窗口，焦点准确归还给先前活跃的外部应用（`WindowPresentation.allowsAutomaticKeyPromotion`，E18）。
- [ ] 呼出启动器/剪贴板/AI 窗口时保持后台设置窗口原层级不被带起也不误关。
- [ ] 设置窗口保持原生圆角、透明侧栏底板、不透明详情区与按需挂载的 Toast 浮层。

## 必跑验证命令（Verification）
```sh
python3 App/Tests/run-settings-regression.py --architecture
python3 App/Tests/run-settings-regression.py --toast
python3 App/Tests/run-settings-regression.py
```
