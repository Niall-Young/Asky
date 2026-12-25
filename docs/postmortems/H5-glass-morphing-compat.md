# H5 — Liquid Glass Single-Surface Morphing, Legacy Fallback & ReminderBanner

- **Hotspot ID**: `H5-glass-morphing-compat`
- **Historical Fix Commits**: `1922a561`, `648651ef`, `321c10d9`, `c7684fe3`, `d16245b4`, `dc772741`, `871c107b`
- **Affected Paths**: `App/Sources/SurfaceWindow.swift`, `App/Sources/NativeGlassBackground.swift`, `App/Sources/AgentHeaderMenu.swift`, `App/Sources/ChatBubbleMenu.swift`, `App/Sources/Settings/Components/SettingsChoiceMenu.swift`, `App/Sources/Settings/Components/SettingsMoreMenu.swift`, `App/Sources/Settings/Components/SettingsMenuOverlayCore.swift`, `App/Sources/LauncherActions.swift`, `App/Sources/Screenshot/*.swift`, `App/Sources/SystemActions/SystemActionsMenuBarPanel.swift`, `App/Sources/ReminderBanner.swift`, `App/Sources/ProactiveReminders.swift`

## 故障现象（Symptoms）
1. 关闭「液态玻璃」开关后，菜单栏浮层或玻璃弹窗背景完全透明，文字直接漂浮在桌面上。
2. 液态玻璃菜单展开/收起失去单面连续形变动画，或在 macOS < 26 旧系统上出现边框/材质异常。
3. 浅色模式下非 key 玻璃偏暗；提醒横幅（`ReminderBanner`）连续关闭顶部/底部卡片时剩余卡片提前无动画跳变或与离场玻璃卡片重叠变暗。

## 引爆根因（Root Cause & Blast Chain）
1. **缺少兜底背景修饰符**：通过 `WindowSurface.glassContentView` 或 `SurfacePanel.setSurface(..., glass: true)` 承载的 SwiftUI 视图未配对 `.windowSurfaceBackground(in:)`，关闭 Liquid Glass 后无实体磨砂底板。
2. **错误混用形变 API**：引入 `.glassEffectTransition(.matchedGeometry)` 或 `.glassEffectID(...)` 破坏单面 `GlassEffectContainer` + `.glassEffect(.identity)` 连续形变。
3. **跨事务布局突变**：提醒卡片关闭前未冻结 `frozenY`/`frozenBehind` 与延迟 `vacated`，导致 SwiftUI Observation 在动画事务前先刷新布局。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 保持单面 `GlassEffectContainer` + `.glassEffect(.identity)`，严禁重新引入 `.glassEffectTransition(.matchedGeometry)` 或 `.glassEffectID(...)`（E14）。
- [ ] 所有玻璃浮窗视图必须配对 `.windowSurfaceBackground(in:)`（E26），并在 Liquid Glass 开启、关闭及 `SurfaceCompatibility.useLegacyMaterial`（macOS < 26）分支下核验视觉表现。
- [ ] 修改 `ReminderBanner.swift` / `ProactiveReminders.swift` 后必须运行无头回归 `run-reminder-banner-regression.py` 校验分阶段离场与动画事务。

## 必跑验证命令（Verification）
```sh
python3 App/Tests/run-settings-regression.py
python3 App/Tests/run-launcher-window-regression.py --quick-actions
python3 App/Tests/run-launcher-window-regression.py --screenshot-annotation
python3 App/Tests/run-reminder-banner-regression.py
```
