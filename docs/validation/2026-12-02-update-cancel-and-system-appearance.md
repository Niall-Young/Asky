# 修复更新下载卡住置灰与跟随系统主题错配验证

日期：2026-12-02

## 问题根因

1. **检查更新按钮在下载中长期置灰且无法恢复**：
   - `Packages/KulaCore/Sources/ToolService/AppUpdate.swift` 原先使用 `URLSession.shared.download(for:)` 下载更新包（默认 `timeoutIntervalForResource` 为 7 天且开启连接等待），下载期间不回报字节/百分比进度，网络缓慢或卡死时页面会长期停留在“正在下载…”。
   - `App/Sources/AboutSettings.swift` 在 `.checking` 与 `.downloading` 状态下渲染的是置灰的“检查更新”按钮，未提供取消入口；且 `AppUpdater` 未持有可取消的检查/下载任务句柄，关闭“自动更新”也无法中止由页面触发的下载任务。
2. **跟随系统主题在 macOS 26 以下浅色系统可能错配暗色**：
   - 应用启动时仅在窗口控制器初始化之后设置一次 `NSApp.appearance = nil`，未监听系统主题切换（`AppleInterfaceThemeChangedNotification`）、休眠唤醒与对比度变更，也未在 `NSApp.effectiveAppearance` 与全局 `AppleInterfaceStyle` 不一致时回退对齐。
   - `SettingsWindowController` 复用 `isReleasedWhenClosed = false` 窗口重新打开时未刷新外观；`LegacyBackdropBlur`（macOS < 26）在 `colorScheme` 变化时未触发重绘。

## 修复内容

- [AppUpdate.swift](../../Packages/KulaCore/Sources/ToolService/AppUpdate.swift)：改为独立 `.ephemeral` `URLSession`（查询 20s/30s 超时、下载 30s/600s 超时、`waitsForConnectivity = false`），新增可随 Swift `Task` 立即取消的 `AppUpdateDownloader` 并输出百分比/已下载大小进度，校验文件下载也补充 HTTP 状态码检查并保留 `CancellationError`。
- [AppUpdater.swift](../../App/Sources/AppUpdater.swift) 与 [AboutSettings.swift](../../App/Sources/AboutSettings.swift)：由 `AppUpdater` 统一管理活跃任务与操作序号，新增 `startCheck` / `startDownload` / `cancel()`，关闭自动更新时同步中止进行中的自动下载；关于页在检查中显示可点击的“取消”，下载中显示实时进度与可点击的“取消下载”，取消后立即清理临时目录并恢复为可点击的“下载更新”。同步补齐 8 种语言的 `取消下载` 本地化文案。
- [AppAppearance.swift](../../App/Sources/AppAppearance.swift)、[AskyApp.swift](../../App/Sources/AskyApp.swift)、[AppModel.swift](../../App/Sources/AppModel.swift)、[SettingsWindow.swift](../../App/Sources/SettingsWindow.swift) 与 [NativeGlassBackground.swift](../../App/Sources/NativeGlassBackground.swift)：启动早期应用外观并在 `"system"` 模式下核对全局 `AppleInterfaceStyle`，若 AppKit 继承值与系统实际浅/深色不一致则回退到对应显式外观；新增 `AppAppearanceObserver` 监听系统主题切换、唤醒与高对比度变化；设置窗口复用打开时刷新外观，旧系统 `LegacyBackdropBlur` 随 `colorScheme` 触发重绘。

## 实际执行的验证

1. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：`BUILD SUCCEEDED`。
2. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：全部测试套件通过，含新增 `AppUpdateTests`（超时配置、进度格式化、取消错误保留共 10 项）。
3. `python3 App/Tests/check-localization.py`：通过（`PASS: 216 Swift sources; language parity, format arguments and static localization keys`）。
4. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --about-page --preview-legacy-material -AppleLanguages '(zh-Hans)'`：通过，校验了 `AppAppearance` 浅/深色与错配回退、真实窗口跟随系统浅色、下载中显示进度与可点击“取消下载”、取消后中止任务并恢复可点击“下载更新”。
5. 目视检查新构建实际窗口截图（`build/settings-about-light.png`、`build/settings-about-dark.png`、`build/settings-about-downloading-light.png`），确认浅/深色卡片层次与下载中 `正在下载… 42%` + `查看发布说明` + `取消下载` 按钮渲染正常。

## 仍待实机确认

- 本机为 macOS 27.0.1，以上验证通过 `--preview-legacy-material` 与错配单测覆盖了 macOS < 26 材质分支和外观回退逻辑；macOS 14/15 实机升级后仍建议再核对一次默认启动外观与弱网取消下载体验。
