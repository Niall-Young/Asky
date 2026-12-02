# 2026-12-02 全屏屏幕检测（Chrome Immersive Fullscreen）与关闭窗口后列表刷新修复验证

## 变更范围

- `Packages/KulaCore/Sources/ToolService/LauncherWindowDisplayLayout.swift`：新增 `isFullScreenCandidate(_:display:maxTopInset:tolerance:)`，支持按同一进程在目标屏幕上的 `layer == 0` 窗口并集识别全屏候选（覆盖 Chrome Immersive Fullscreen 拆分多子窗、刘海/菜单栏顶部缩进及 Split View）。
- `Packages/KulaCore/Sources/ToolService/LauncherWindows.swift`：
  - `fullScreenOccupiedDisplays` 改为按 `(displayIndex, pid)` 聚合 `layer == 0` 可见窗口并集后初筛，再由 `AXFullScreen == true` 确认。
  - `LauncherWindowSnapshot` 新增 `removing(id:)`；`ToolService` 新增 `waitForLauncherWindowClosed(_:in:timeout:)` 用于等待异步关闭动画（如全屏窗口关闭）完成。
- `App/Sources/LauncherModel.swift`：
  - 关闭窗口时先乐观移除条目并刷新列表，后台等待目标窗口真正消失，若取消关闭（如未保存确认框）则静默重抓快照恢复。
  - 窗口检索模式下同时监听 `NSWorkspace.activeSpaceDidChangeNotification`，在外部关闭全屏窗口或切换 Space 时防抖静默刷新窗口列表。
- `Packages/KulaCore/Tests/ToolServiceTests/LauncherWindowDisplayLayoutTests.swift`：补充 `fullScreenCandidateCoversImmersiveUnionMenuBarInsetAndSplitView` 单元测试。

## 实际执行的验证

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（XCTest 9/9 + Swift Testing 91/91 in 16 suites）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData-window-fix build`：`BUILD SUCCEEDED`。
