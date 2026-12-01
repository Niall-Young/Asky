# 头像配置弹窗关闭容器悬停提亮

## 改动

- [AgentMonsterAvatar.swift](../../App/Sources/AgentMonsterAvatar.swift)：
  - `AgentAvatarPicker` 在 macOS 26 原生 Liquid Glass 分支中将展开态玻璃由 `.regular.interactive()` 统一改为 `.regular`，与其他弹出面板保持一致，不再触发系统级整块容器交互高亮。
  - 将同一分支的 `.glassPointerFeedback` 参数由 `pressed: pressed, in: shape` 调整为 `pressed: pressed && !showing, in: shape, illumination: !showing, scales: !showing`，与旧系统兼容分支对齐：收起态头像按钮继续保留悬停提亮与按压缩放，展开为配置弹窗后关闭整个容器的悬停提亮与按压缩放。

## 已执行验证

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（91 tests in 16 suites passed，另含 ToolServiceTests 9 tests passed）。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：通过（`** BUILD SUCCEEDED **`）。
