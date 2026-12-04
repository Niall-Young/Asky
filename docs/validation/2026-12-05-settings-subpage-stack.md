# 设置多级子页面推入转场验证

- 日期：2026-12-05
- 范围：`App/Sources/SettingsMuseComponents.swift`、`App/Sources/AgentSettingsView.swift`、`App/Tests/SettingsRegression.swift`

## 问题与改动

- 原 `SettingsSubpageContainer` 仅区分 `route == nil`（根页）与 `route != nil`（单层子页），在「设置 › 智能体 › 记忆 › 主题记忆文件（如 `projects.md`）」从二级页进入三级页时，仅在 `detail` 分支内部切换视图，呈现原地替换而非继续从右往左推入一层。
- 在 `SettingsMuseComponents.swift` 新增任意深度的栈式容器 `SettingsSubpageStack`（每层 push 均将当前页向左移出并淡出、新页面从右侧移入并淡入；每层 pop 均将当前页向右移出并淡出、上一层从左侧滑回并淡入，兼容 `accessibilityReduceMotion` 与侧边栏重点 `popToRoot()`），并将 `SettingsSubpageChrome` 改为标题栈，避免多层子页返回时父页标题被误清。
- `AgentSettingsView` 切换为基于 `[AgentSettingsRoute]` 路径栈的 `SettingsSubpageStack`，并在三级页返回二级页时刷新主题文件列表（且保留未保存的 `MEMORY.md` 草稿）。

## 已运行验证

1. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：通过（`** BUILD SUCCEEDED **`）。
2. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（`ToolServiceTests` 9 tests、`ContractsTests` 及 Swift Testing 92 tests in 16 suites 全部通过）。
3. 原生窗口回归 `SettingsRegression --subpage-stack -AppleLanguages '(zh-Hans)'`（基于 `HEAD` 隔离工作区无关并发改动，叠加本次修改的 3 个文件编译运行）：通过（`Settings multi-level subpage stack transitions regression passed`），断言 1 → 2 → 3 → 2 → 1 完整点击链路与窗口标题（`智能体` → `记忆` → `projects.md` → `记忆` → `智能体`），并实拍检视 `build/settings-subpage-l2-settled.png`、`build/settings-subpage-l2-to-l3-mid.png`、`build/settings-subpage-l3-settled.png`、`build/settings-subpage-l3-to-l2-mid.png`，确认二级进三级为严格从右往左推入、三级返回二级为严格从左往右弹出。
