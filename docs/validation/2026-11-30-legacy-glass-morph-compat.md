# macOS 26 以下液态玻璃变形动效与内嵌材质兼容修复验证

日期：2026-11-30

## 问题根因

1. `App/Sources/NativeGlassBackground.swift` 在 macOS 26 以下或关闭液态玻璃时，所有调用 `.nativeGlassBackground` 的窗口内弹层、菜单与变形控件（包含 AI 头像选择器、表单选择器浮层、设置下拉菜单、启动器/剪贴板「更多」菜单、输入框等）均创建了嵌套的 `NSVisualEffectView`（`blendingMode = .behindWindow`）。在 macOS 14/15 的 `NSHostingView` 中，嵌套 `.behindWindow` `NSVisualEffectView` 会破坏层级合成、圆角裁剪与弹簧过渡动画，导致打开后被遮挡或空白不显示。
2. `App/Sources/AgentMonsterAvatar.swift` 的 `AgentAvatarPicker` 在旧系统分支中将触发按钮与配置面板拆成两个独立的 `if/else` 视图并各自挂载 `nativeGlassBackground`，未复用单一连续圆角容器与裁剪边界。
3. `App/Sources/LauncherActions.swift` 与 `App/Sources/ClipboardWindow.swift` 的「更多」菜单在旧系统分支缺少锚定右下角的平滑缩放过渡。

## 修复内容

- `App/Sources/NativeGlassBackground.swift`：新增 `windowBackdrop: Bool = false` 参数。窗口级根背景（`WindowSurfaceBackground`、`SettingsBackdrop`、`SettingsVersionBackground`）显式传 `windowBackdrop: true`，继续保留 `NSVisualEffectView`（`.behindWindow`）原生窗后模糊；所有窗口内浮层、菜单与控件默认使用纯 SwiftUI `.regularMaterial` 叠加语义背景色与描边，避免嵌套 `NSVisualEffectView`。
- `App/Sources/AgentMonsterAvatar.swift`：`AgentAvatarPicker` 旧系统分支改为单一连续 `RoundedRectangle(cornerRadius: 18)` 容器（`36×36 ↔ 260×340` 弹簧变形 + 裁剪 + 纯 SwiftUI 材质 + 前景淡入淡出）。
- `App/Sources/LauncherActions.swift`、`App/Sources/ClipboardWindow.swift`：为旧系统分支的「更多」菜单补充右下角锚定缩放与淡入淡出过渡（遵守减少动态效果）。

## 实际执行的验证

1. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：构建通过（`BUILD SUCCEEDED`）。
2. `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：16 个测试套件共 91 项测试全部通过。
3. 离屏兼容检查（`--preview-macos14`，浅色 `aqua` 与深色 `darkAqua`）：
   - AI 窗口收起态与展开头像配置面板后，窗口内仅存在 1 个窗口级 `NSVisualEffectView`（`560×680`），无任何嵌套 `NSVisualEffectView`。
   - 点击左上角头像后 `AvatarMenuReader` 正常挂载于 `260×340`，视觉截图中造型/表情/颜色选项清晰可见且背后文字自然磨砂透出；点击外部后正常收起卸载。

## 仍待实机确认

- 本机为 macOS 27.0.1，以上检查通过 `--preview-macos14` 覆盖了旧系统分支与视图层级；macOS 14/15 实机视觉与交互验收仍需在对应系统版本上最终确认。
