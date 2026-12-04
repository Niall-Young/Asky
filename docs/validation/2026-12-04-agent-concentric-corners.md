# AI 对话窗口四角同心圆角对齐验证

日期：2026-12-04

## 问题与改动

- 原因：AI 对话窗口原外圆角复用 `LauncherLayout.shellCornerRadius`（`26 pt` 圆形圆角），而底部输入框为 `22 pt` 圆形圆角 + `12 pt` 左右/底边距（同心所需外圆角 `22 + 12 = 34 pt`），顶部左侧头像与右侧操作胶囊均为 `36 pt` 高（`18 pt` 圆角）+ `16 pt` 左右边距与 `14 pt` 顶边距（横向同心所需 `18 + 16 = 34 pt`，纵向偏小 `2 pt`），导致四角内外弧线不同心。
- 改动：
  - `App/Sources/AgentView.swift`：在 `AgentLayout` 中将外圆角 `radius` 设为 `composerCornerRadius + composerBottomPadding`（`34 pt` 圆形圆角），新增 `headerControlSize = 36` 与 `headerControlInset = 16`；将 `AgentAvatarPicker` 与 `header` 顶栏按钮组的顶部边距统一为 `16 pt`（`header` 保持 `64 pt` 总高并顶对齐），使四个外角与顶栏圆形/胶囊按钮（`18 + 16 = 34 pt`）及底部输入框（展开态与收起态均 `22 + 12 = 34 pt`，且输入框内 `28 pt` 按钮 `14 + 8 = 22 pt` 三级同心）完全同心。
  - `App/Sources/AgentMonsterAvatar.swift`：将展开后头像配置面板的 `menuShape` 改为 `RoundedRectangle(cornerRadius: 18, style: .circular)`，展开态左上角同样与 `34 pt` 外圆角同心。
  - `App/Tests/AgentReplyRegression.swift`：新增 `--agent-concentric-corners` 回归校验，验证布局常量与实际窗口 `contentView.layer.cornerRadius`、顶栏按钮顶/右边距。
  - `docs/design-system.md`：同步更新 AI 窗口 `34 pt` 同心外圆角规范。

## 已执行检查

1. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：通过（`BUILD SUCCEEDED`）
2. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（16 个 Swift Testing 套件共 92 项测试与全部 XCTest 套件通过）
3. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-agent-reply-regression.py --agent-concentric-corners`
   - 结果：通过（`R=34.0, composerR=22.0, composerInset=12.0, headerTopInset=16.0, headerTrailingInset=16.0`）
4. `build/AgentReplyRegression.app/Contents/MacOS/AgentReplyRegression --composer-tag-height --capture-prefix ...`
   - 结果：通过（`empty=28.0, tagOnly=28.0, plain=28.0, text+tag=28.0, baseline=16.0->16.0, twoLine=53.0->53.0`），并目视检查了新构建窗口渲染图的外角与顶栏/底栏按钮位置
