# 2026-12-04 启动器展开过程中回车启动应用卡顿修复验证

## 变更范围

- `App/Sources/LauncherView.swift`：
  - 新增 `LauncherController.prepareForHide()`，在回车提交打开应用的同一事件循环中立即停止 `resultReveal` 展开弹簧并取消待执行的 `resizeTask`。
  - 在 `LauncherController.hide()` 中将 `resizeTask` 取消提前到 `orderOut` 之前，并在 `panel.orderOut(nil)` 后立即调用 `CATransaction.flush()` 将隐藏提交到 WindowServer，避免半展开窗口在离屏 SwiftUI 卸载与尺寸重置期间停留在屏幕上造成卡顿；同时去除 `hide()` 中重复的 `hosting?.layoutSubtreeIfNeeded()` 调用。
- `App/Sources/LauncherModel.swift`：
  - 新增 `onWillHide` 回调与 `pendingApplicationLaunch` 防重入标记；在 `openApplication(_:)` 中立即取消搜索任务与展开动画、将 `apps.recordLaunch(path:)` 的路径解析移出 `@MainActor` 到后台任务执行，并在 `onHide()` 后 `await Task.yield()` 再触发 `applicationOpener(url)`。
  - 当热缓存已同步命中应用结果时，在后续慢速源搜索中排除 `.app`，避免 60ms 后重复扫描并刷新一次应用批次。
- `Packages/KulaCore/Sources/Search/SearchCoordinator.swift`：
  - 为 `query(_:excluding:onBatch:)` 增加可选 `excluding` 参数以跳过已同步解析的搜索源。
- `Packages/KulaCore/Tests/SearchTests/SearchTests.swift`：
  - 新增 `coordinatorExcludesAlreadyResolvedSources` 单元测试。

## 已执行验证

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（含新增 `coordinatorExcludesAlreadyResolvedSources` 用例）。
2. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：`** BUILD SUCCEEDED **`。
