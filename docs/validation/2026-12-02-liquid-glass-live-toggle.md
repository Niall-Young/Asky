# 液态玻璃开关实时切换窗口外壳同步验证（2026-12-02）

## 根因与修复

关闭「设置 › 通用 › 外观 › 液态玻璃」后创建或打开的窗口会使用 `LegacySurfaceContainerView` 作为 `window.contentView`，依赖 SwiftUI 的 `WindowSurfaceBackground` 绘制 `LegacyBackdropBlur` 背景；当再次开启「液态玻璃」时，SwiftUI 因 `SurfaceCompatibility.state.liquidGlassEnabled` 立即移除了回退背景，但 AppKit 层的 `window.contentView` 仍停留在透明的 `LegacySurfaceContainerView`，导致 AI 对话窗口背景整体透明（反向切换则会出现双层材质叠加）。

修复内容：

- [SurfaceWindow.swift](../../App/Sources/SurfaceWindow.swift)：为 `GlassSurfaceView` 与 `LegacySurfaceContainerView` 保存圆角/胶囊曲线/`matchesActiveAppearance` 配置并自动注册所属窗口，新增 `WindowSurface.reconcile(_:)` 与 `WindowSurface.reconcileAllWindows()` 在液态玻璃开关或系统辅助功能显示选项变更时无损替换 `window.contentView`（保留原宿主 `NSView`、弹窗覆盖层与输入焦点），同时改写 `WindowSurfaceBackground` 保持内容视图结构标识稳定。
- [NativeGlassBackground.swift](../../App/Sources/NativeGlassBackground.swift)：在 `SurfaceCompatibility.state.liquidGlassEnabled` 变更时自动触发 `WindowSurface.reconcileAllWindows()`。
- [AgentView.swift](../../App/Sources/AgentView.swift)：在 `AgentWindowController.show` 重新显示窗口时保底调用 `WindowSurface.reconcile(_:)`，移除会破坏视图标识的 `FallbackClipShape`。
- [LauncherView.swift](../../App/Sources/LauncherView.swift)：在 `LauncherController.show` 重新显示面板时保底调用 `WindowSurface.reconcile(_:)`。
- [SettingsWindow.swift](../../App/Sources/SettingsWindow.swift)：监听 `WindowSurface.materialDidChangeNotification`，实时同步设置窗口根层圆角与侧栏标题栏分割线样式。
- [ContentPreviewWindow.swift](../../App/Sources/ContentPreviewWindow.swift)：统一预览窗背景修饰符并保留 `cornerRadius: 16` / `legacyCornerRadius: 0` 配置，使预览窗同样支持实时切换。
- [AgentReplyRegression.swift](../../App/Tests/AgentReplyRegression.swift)：新增 `--liquid-glass-toggle` 回归用例，覆盖先关后开、已开窗口开→关→开、关闭状态下切换后重开、标题栏窗口双圆角、覆盖层与宿主视图保留，以及设置窗口外壳实时更新。

## 实测命令与结果

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`BUILD SUCCEEDED`）
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（`ToolServiceTests` 9 tests + Swift Testing 16 suites / 91 tests，0 failures）
- `python3 App/Tests/run-agent-reply-regression.py --liquid-glass-toggle`：通过（`OFF->ON`, `ON->OFF->ON`, `closed->reopen`, `titled radius`, `settings chrome` 及宿主视图/覆盖层保留全部通过）
