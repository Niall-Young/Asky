# 窗口查询与跨屏移动升级（参考 Tinycast）

日期：2026-12-02。

## 改动摘要

参考 `abue-ammar/tinycast` 的窗口切换与窗口管理实现，升级了 Asky 的窗口查询与上下屏幕移动能力：

1. **窗口查询与排序（`Packages/KulaCore/Sources/ToolService/LauncherWindows.swift`）**
   - 新增 `LauncherWindowZOrder.appRanks()`：仅读取 `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)` 的 `kCGWindowLayer == 0` 与 `kCGWindowOwnerPID`（不读取 `kCGWindowName`，无需屏幕录制权限），获取窗口服务器从前到后的最近使用顺序。
   - `LauncherWindowSnapshot.ordered(_:)` 按「非最小化优先 → 最近使用（`appRank`）优先 → 应用名 → 枚举顺序」稳定排序；搜索过滤保持最近使用顺序。
   - 识别 `kAXMinimizedAttribute` 与 `kAXMinimizeButtonAttribute`，保留被应用重标为对话框/未知子角色但可最小化的窗口，同时保持过滤 Chrome 无标题无按钮辅助表面。
   - 窗口激活时补充设置 `kAXFrontmostAttribute = true`，提升 `.accessory` 应用唤起目标窗口的可靠性。
   - `LauncherModel` 在缓存窗口快照期间监听 `NSWorkspace.didTerminateApplicationNotification`，应用退出时实时移除其窗口条目。

2. **跨屏移动引擎与全屏支持（`LauncherWindowDisplayLayout.swift`、`LauncherWindows.swift`）**
   - 新增单次快照的 `AXDisplayGeometry`（以 `origin == .zero` 的主屏高度作为 Cocoa↔AX 翻转锚点）及 `proportionalFrame` / `centered` / `rounded` / `clamped`。
   - 移动前抑制目标应用的 `AXEnhancedUserInterface`（VoiceOver 开启时跳过），结束后通过 `defer` 恢复。
   - 采用 `size → position → size` 写入序列，定位失败时回滚尺寸，二次缩放后原点偏移超过 2 pt 时补定位，遇应用最小尺寸限制时按居中锚点并 clamp 至目标屏幕可见区域重定位；同时支持不可调整尺寸的窗口与本应用自身可移动窗口。
   - 支持全屏窗口跨屏移动：先确认存在目标屏幕，再退出全屏（`AXFullScreen = false` 或 `AXFullScreenButton` 兜底）并等待系统退出动画稳定，重新采样帧与屏幕后移动到目标屏幕，再重新进入全屏。

3. **前台窗口直接跨屏命令（`AppModel.swift`、`LauncherModel.swift`、`LauncherView.swift`、`LauncherFunctionIcon.swift`）**
   - 启动器打开前记录背后的前台窗口目标（外部前台应用或 Asky 自身可移动窗口）。
   - 新增内置指令 `windowPreviousDisplay`（默认触发词 `prev`，“切换到上一块屏幕”）与 `windowNextDisplay`（默认触发词 `next`，“切换到下一块屏幕”），无需先进入 `sw` 即可直接将当前窗口移至上/下一块屏幕。
   - 窗口搜索的操作菜单对全屏窗口同样保留“切换到上一块屏幕 / 切换到下一块屏幕”。

## 已执行检查

- `plutil -lint App/Resources/zh-Hans.lproj/Localizable.strings App/Resources/en.lproj/Localizable.strings`：通过。
- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（含新增的 Z-order/最小化排序、最小化窗口过滤、`AXDisplayGeometry` 翻转与等比跨屏缩放单测）。
- `xcodegen generate`：通过。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/WindowDisplayDerivedData build`：通过（`BUILD SUCCEEDED`）。
- `ASKY_DERIVED_DATA=build/WindowDisplayDerivedData DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-window-regression.py --window-search`：通过（含 `prev` / `next` 触发词与全屏菜单项回归）。
- `ASKY_DERIVED_DATA=build/WindowDisplayDerivedData DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-window-regression.py --window-search-live`：通过（在真实多屏环境下验证精确聚焦、最小化恢复、真实上下屏幕移动、`⇧ ←` / 自定义快捷键跨屏移动与已关闭目标拒绝）。

## 验证边界

- 已验证真实多屏普通窗口的聚焦、最小化恢复、跨屏移动与关闭；未在自动化回归中对真实全屏原生窗口执行跨屏切换（全屏退出→移动→重进逻辑依赖系统全屏动画，待手工多屏全屏抽检）。
- 未替换 `/Applications/Asky.app`。
