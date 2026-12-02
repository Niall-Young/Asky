# 快捷键角标拆分、MingCute 矢量图标与圆角协调验证

日期：2026-12-01

## 变更摘要

- `App/Sources/LauncherActions.swift`：
  - 新增 `LauncherShortcutToken` 与 `LauncherActionKeyCap.tokens(for:)`，将单键与多修饰键组合拆分为有序独立按键 token 序列（支持空格分隔、无空格修饰键、`Return`/`Enter`/`Delete`/`Backspace` 录制键名、方向键与多词键名如 `Key 999`）。
  - 重构 `LauncherActionKeyCap` 为横向独立按键 Tag（高 `20 pt`、最小宽 `20 pt`、`8 pt` `.continuous` 圆角、Tag 间距 `4 pt`、`1 pt` `ThemeColor.kBorder` 描边、保留 `.accessibilityHidden(true)`）；修饰键与特殊功能键使用 `11 pt` MingCute 模板矢量图标并继承 `ThemeColor.kTextSubtle`，字母/数字/文字键居中渲染 `11 pt` medium 文本。
  - 更新 `LauncherActionLabel` 支持 `tableName`，带快捷键时采用左 `12 pt` / 右 `7 pt` 内距以协调 `32 pt` `Capsule()` 胶囊按钮弧度。
- `App/Sources/ClipboardWindow.swift`：`ClipboardActionBar.label(_:shortcut:)` 统一复用 `LauncherActionLabel(..., tableName: "Clipboard")`，消除重复布局定义。
- `scripts/mingcute-icons.json`、`scripts/import-mingcute-icons.py`、`App/Sources/MingCute.swift`、`App/Artwork/option.svg`、`App/Assets.xcassets/`、`App/Resources/ThirdParty/MingCute/NOTICE`：
  - 从锁定 MingCute revision `ca98bb55513a22ff0dab713aaf7870b512944653` 导入 `arrow_down`、`arrow_left`、`arrow_right`、`corner_down_left`、`delete_back`、`large_arrow_up`，复用 `command`、`arrow_up`、`up`，并补充线性风格自定义 `App/Artwork/option.svg`（因锁定版本不含 macOS Option 符号）。
- `docs/design-system.md`：同步更新启动器与剪贴板快捷键角标几何与图标规范。
- `App/Tests/LauncherWindowRegression.swift`：新增 `checkShortcutKeyCaps()`（含 `--shortcut-keycaps` 独立入口，并在 `checkActionBar()` 与 `checkWindow()` 中执行），覆盖快捷键拆分、默认快捷键与录制键名、以及 `Bundle.main` 中全部 10 个 MingCute 模板图标加载断言。

## 已执行验证

| 命令 | 结果 | 说明 |
| --- | --- | --- |
| `xcodegen generate` | 通过（exit 0） | 生成 `Asky.xcodeproj` |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build` | 通过（exit 0） | Debug App 与 `Assets.car` 完整构建成功 |
| `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)` | 通过（exit 0） | 16 suites / 91 tests 全部通过 |
| `python3 App/Tests/run-launcher-window-regression.py --shortcut-keycaps` | 通过（exit 0） | 浅色/深色外观下拆分解析、全部默认快捷键与 10 个 MingCute 模板图标资产加载断言通过 |
| `python3 App/Tests/run-settings-regression.py --local-shortcuts` | 通过（exit 0） | `LocalShortcutsRegression` 既有持久化、冲突与录制断言全部通过 |
| `python3 App/Tests/run-clipboard-regression.py` | 通过（exit 0） | 剪贴板列表、操作栏与浅/深色渲染通过，并核查 `build/clipboard-light.png` 与 `build/clipboard-dark.png` 中的独立键帽、MingCute 图标与圆角效果 |
| `python3 App/Tests/check-localization.py` | 通过（exit 0） | 215 个 Swift 源文件本地化一致性检查通过 |
| `python3 App/Tests/run-launcher-window-regression.py --action-bar` | 受限（exit 1，环境原因） | `checkShortcutKeyCaps()` 通过，但在无屏幕录制权限的后台终端会话中 `/usr/sbin/screencapture -x -l` 返回 `could not create image from window`；需在已授权桌面会话复核启动器实机窗口截图 |

## 2026-12-02 键帽边框对比度调整

- 原因：原有 `ThemeColor.kBorder`（浅色 `black8` / 深色 `white8`，8% 不透明度）在浅色液态玻璃操作按钮上对比度过低，键帽边框几乎不可见。
- 变更：
  - `Packages/KulaCore/Sources/Theme/SwiftUITheme.swift`：新增 `ThemeColor.kBorderPrimary`（映射既有语义色 `borderPrimary`，浅色 `black20` / 深色 `white20`）。
  - `App/Sources/LauncherActions.swift`：`LauncherActionKeyCap.tagView(for:)` 描边由 `ThemeColor.kBorder` 调整为 `ThemeColor.kBorderPrimary`。
  - `docs/design-system.md`：同步更新快捷键角标描边说明。
- 验证：
  - `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)`：通过（exit 0）。
  - `xcodegen generate` 与 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`：通过（exit 0）。
  - `python3 App/Tests/run-launcher-window-regression.py --shortcut-keycaps`：通过（exit 0）。
  - `python3 App/Tests/run-clipboard-regression.py`：通过（exit 0），实查 `build/clipboard-light.png` 与 `build/clipboard-dark.png` 中浅/深色键帽边框清晰度均正常。
