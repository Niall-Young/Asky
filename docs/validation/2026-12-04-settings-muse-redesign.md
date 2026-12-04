# 设置页 Muse 风格右侧布局与人设/记忆卡片改造验证

日期：2026-12-04

## 变更范围

- `App/Sources/SettingsMuseComponents.swift`（新增）：提供 Muse 风格右侧内容区组件，包含带悬停内胶囊与右箭头的二级钻取行 `SettingsNavigationRow`、卡片内全宽动作行 `SettingsActionRow`、行尾链接按钮 `SettingsLinkButton`、顶部说明横幅 `SettingsInfoBanner`，以及多层级子页面包屑顶栏 `SettingsSubpageHeader` 与过渡容器 `SettingsSubpageContainer`。
- `App/Sources/SettingsStyle.swift`：扩展 `SettingsForm` 支持可选顶部 `hero` 槽位（用于承载人设与记忆双卡片），保留现有分组卡片与分隔线布局，微调分组标题/页脚排版与间距。
- `App/Sources/AgentSettingsView.swift`（新增）：重构「智能体」设置页右侧内容：
  - 顶部并排展示「人设」深红渐变颗粒质感卡片与「记忆」钴蓝渐变颗粒质感卡片（含副标题、等宽更新日期与心形图标），点击可分别钻取进入二级编辑页。
  - 「人设」子页支持在线查看与编辑 `SOUL.md`、在访达中显示以及带确认弹窗的恢复默认模板操作。
  - 「记忆」子页支持开关记忆提炼、在线编辑 `MEMORY.md` 索引，以及二级列表浏览并进一步钻取编辑/删除单个主题记忆文件。
  - 主页下方保留「个性化」（回复风格、自定义提示词与升级前旧文本提示）与「数据控制」（记忆开关、对话保留时间、清空对话历史）。
- `App/Sources/SettingsView.swift` & `App/Sources/SettingsExclusionList.swift`：保持左侧边栏不变，将「搜索与导航」「剪贴板」「数据来源」「外部 MCP」等右侧页面收拢为分组卡片 + 多层级钻取菜单结构（包含文件夹/排除目录、剪贴板排除应用、各数据来源详情页、MCP 实例详情页）。
- `App/Sources/PermissionSettings.swift`：按「核心权限」「应用与数据权限」分组展示权限状态，右侧改用轻量链接操作与卡片内「刷新权限状态」动作行。
- `App/Resources/*.lproj/Localizable.strings` & `Packages/KulaCore/Sources/Contracts/Resources/*.lproj/Core.strings`：补齐 8 种语言（`zh-Hans` / `zh-Hant` / `en` / `ja` / `ko` / `es` / `fr` / `pt`）新增本地化键，中文文案结尾无句号。

## 已执行检查

1. `python3 App/Tests/check-localization.py`
   - 结果：通过（`PASS: 222 Swift sources; language parity, format arguments and static localization keys`）
2. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（全部 XCTest 与 16 个 Swift Testing 套件共 92 项测试全部通过）
3. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO`
   - 结果：通过（`BUILD SUCCEEDED`）
4. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --agent-prompt`
   - 结果：通过（个性化样式、自定义提示词、旧版升级保留与清除全部通过，并核对明/暗模式设置页截图）
5. `build/SettingsRegression.app/Contents/MacOS/SettingsRegression --conversation-retention` 与 `--clipboard-retention`
   - 结果：通过（对话保留期限与剪贴板保留期限/排除列表回归全部通过，并核对明/暗模式设置页截图）
