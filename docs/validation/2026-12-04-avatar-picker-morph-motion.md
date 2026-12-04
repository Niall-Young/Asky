# 头像配置形变菜单动画统一

## 改动

- [App/Sources/AgentMonsterAvatar.swift](../../App/Sources/AgentMonsterAvatar.swift)：
  - 将 `AgentAvatarPicker` 的展开/收起弹簧由单一 `.spring(response: 0.20, dampingFraction: 0.72)` 统一为与聊天表单形变菜单（`FormPickerMorphMotion`）一致的非对称阻尼曲线：展开 `.spring(response: 0.16, dampingFraction: 0.84)`、收起 `.spring(response: 0.13, dampingFraction: 0.88)`；减少动态效果时保持无动画直接切换。
  - 在 macOS 26 原生 Liquid Glass 分支中，将前景 `menu` / `trigger` 放入 `ZStack(alignment: .topLeading)`，添加 `.transition(.opacity)`、当前目标尺寸 `.frame` 与 `.clipShape(shape)`，与 `SettingsChoiceMenu`、`FormPickerOverlay` 及旧系统兼容分支对齐，防止形变过程中前景溢出圆角边界。
  - 将 `.glassPointerFeedback` 的 `scales` 参数由 `!showing` 改为 `false`（与 `SettingsChoiceMenu` 触发态一致），避免点击打开菜单松手瞬间在展开中的整个 260 × 340 面板上叠加缩放回弹。
- [App/Sources/GlassPointerFeedback.swift](../../App/Sources/GlassPointerFeedback.swift)：
  - 当 `scales == false` 时，松手恢复动画由 `.spring(response: 0.34, dampingFraction: 0.42)` 改为 `.easeOut(duration: 0.12)`，避免非缩放控件在松手时触发高回弹弹簧。
- [docs/design-system.md](../../docs/design-system.md)：
  - 同步更新头像配置面板的展开/收起弹簧参数、前景裁剪淡入淡出及触发态无缩放回弹说明。

## 已执行

- `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（91 tests in 16 suites + XCTest 全部通过）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：构建成功（`** BUILD SUCCEEDED **`）。

## 边界

- 本次仅调整 `AgentAvatarPicker` 的形变动画与 `GlassPointerFeedback` 在 `scales == false` 下的松手曲线，不改变 `scales == true` 的普通玻璃按钮（如右上角置顶/关闭胶囊）的按压鼓起与回弹反馈。
- 构建产物位于既有的忽略路径 `build/` 与 `Asky.xcodeproj/`，无新增忽略规则。
