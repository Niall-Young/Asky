# 头像配置菜单展开收起动画验证

## 问题原因

原 `AgentAvatarPicker` 通过动画 `frame(width: 36 ↔ 260, height: 36 ↔ 340)` 并配合 `.overlay(alignment: .topLeading)` + `.clipShape(RoundedRectangle(cornerRadius: 18))` 切换触发按钮与配置面板：展开/收起过程中固定尺寸的 260 × 340 菜单被外框直接裁切拉幕，与启动器（`LauncherMorphingActions`，`.smooth(duration: 0.12)`）和剪贴板（`ClipboardMorphingActions`，`.smooth(duration: 0.18)`）底部操作菜单“整体平滑从触发点缩放浮现、无裁切、无回弹”的动效观感不一致。

## 改动

- 修改 `App/Sources/AgentMonsterAvatar.swift` 中的 `AgentAvatarPicker`：
  - 移除逐帧改 `frame` + `clipShape` 裁切前景的实现。
  - 保留 36 × 36 pt 圆形 Regular 玻璃触发按钮于左上角，点击后展开的 260 × 340 pt Regular 玻璃菜单以触发按钮圆心 `UnitPoint(x: 18/260, y: 18/340)` 为缩放锚点整体缩放并淡入淡出（展开 `scale: 0.72 → 1.0`，`.smooth(duration: 0.16)`；收起 `scale: 1.0 → 0.76`，`.smooth(duration: 0.14)`），展开与收起均通过 `withAnimation` 驱动，且不裁剪内部预览与选项。
  - 展开态保留 `.actionArrowCursor()` 与无悬停提亮，收起态保留 `36 × 36` 命中区域与无缩放按压反馈；`reduceMotion` 时退化为纯 `.opacity` 切换。
- 同步更新 `docs/design-system.md` 中的头像配置动效说明。

## 实际检查

- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：通过（`BUILD SUCCEEDED`）。
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（92 tests in 16 suites passed；ToolServiceTests 9 tests passed）。
- 原生窗口 60 fps 录屏逐帧核验（macOS 27.0.1，独立 `NSHostingView` 窗口托管真实 `AgentAvatarPicker`）：
  - 展开（`build/avatar-motion/final_out/burst_3.png`）：连续 10+ 帧平滑从左上角圆形头像圆心整体放大展开，内部大头像预览及「造型」「表情」「颜色」三组选项无裁切、无跳变，背景文字随原生液态玻璃实时磨砂。
  - 收起（Esc，`build/avatar-motion/final_out/burst_5.png`）：连续 14 帧平滑向左上角头像圆心整体缩回并淡出，圆形头像按钮同步显现，无突然消失或边界裁切。

未重启用户当前运行中的 Asky，也未实测 macOS 14/15 实体机与系统级「减少动态效果」开关下的录屏表现。
