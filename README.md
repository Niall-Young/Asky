<a id="top"></a>

<div align="center">

<img src="docs/assets/icon.png" alt="Asky" width="128" height="128" />

# Asky

搜索、剪贴板与 AI，一个快捷键呼出。<br />
Search, clipboard, and AI in one native macOS launcher.

<a href="project.yml"><img src="docs/assets/badges/macos.svg" alt="macOS 14+ · Apple Silicon" height="20" /></a> <a href="Packages/KulaCore/Package.swift"><img src="docs/assets/badges/swift.svg" alt="Swift 6.2+" height="20" /></a> <a href="MCPBridge/"><img src="docs/assets/badges/mcp.svg" alt="MCP Bridge" height="20" /></a> <a href="LICENSE"><img src="docs/assets/badges/license.svg" alt="MIT License" height="20" /></a> <a href="https://github.com/Niall-Young/Asky/releases"><img src="docs/assets/badges/release.svg" alt="Downloads on GitHub Releases" height="20" /></a>

[🌐 官网 / Website](https://asky.work/) · [📦 下载 / Download](https://github.com/Niall-Young/Asky/releases) · [🧩 插件文档 / Plugins](docs/plugins.md) · [📖 开发文档 / Docs](docs/development.md) · [💬 Issues](https://github.com/Niall-Young/Asky/issues)

**[中文](#中文) · [English](#english)**

<img src="docs/assets/launcher.png" alt="Asky 快速搜索" width="800" />

</div>

---

<a id="中文"></a>
## 中文

[核心功能](#核心功能) · [插件与生态](#插件skills-与双向-mcp) · [安装](#安装与快速配置) · [快捷键](#常用快捷键与指令) · [开发](#开发与项目结构)

### 核心功能

#### 快速搜索与 Quicklinks

按 `⌥Space`，用名称或拼音查找应用、文件、联系人、打开的窗口和前台应用的菜单命令。首页随使用习惯推荐常用项目，也可以按类别筛选，逐层浏览文件夹。

本地索引遵循 `.gitignore`。同一文件有多个版本时，Asky 结合修改时间和近期使用频率，让新版排在常用旧版之前。用 `{query}` 和 `{clipboard}` 创建快速链接，就能把搜索词或剪贴板内容直接带到常用网站。

在快捷脚本 `scr`、文本片段 `sn` 或快速链接 `ql` 中搜索不到结果时，窗口中央会显示对应的插画和短标题。按回车或点击右下角的「新建」，即可打开表单，名称会自动填入搜索词。新建快速链接时，以 `http://` 或 `https://` 开头的内容会填入地址。按 Esc 或保存后回到原搜索页。

在「设置 › 功能 › 浏览器搜索」中打开「内置网页搜索」，即可启用或停用各项网页和 AI 搜索指令，设置别名与快捷键。例如，输入 `gh SwiftUI` 即可搜索 GitHub。

在「浏览器搜索」主页，可将「搜索打开方式」设为系统默认浏览器或指定的本机浏览器。指定的浏览器卸载后会自动回退到系统默认浏览器。

#### 快捷脚本

在启动器输入 `scrc` 新建快捷脚本。在「设置 › 启动器 › 快捷脚本」点新建或编辑也会打开同一个启动器表单。在左栏用 ⌥Tab 缩进代码。设置「参数提示」后，可在右栏「工作目录」下方填写「试跑参数」。点右栏底部的「试运行」查看输出或错误。按 ⌘↵ 保存脚本时不会保存试跑参数。

在快捷脚本、文本片段等双栏表单里，滚动右侧表单时，左侧编辑框保持固定，滚动条显示在窗口右缘。左侧内容超过一屏时，将指针移到编辑框内即可单独滚动文本。

用 Tab 或 ⇧Tab 在输入框、下拉菜单、文件夹按钮和「试运行」之间移动。按空格、回车或方向键 ↑ ↓ 展开菜单，按 Esc 只收起菜单。「工作目录」可直接输入路径，也可点文件夹图标选择。脚本表单和设置行共用同一个别名，快捷键在设置行录制。

在设置里可以分别修改搜索、新建和运行历史指令的别名、录制全局快捷键或停用入口。也可以导入 Shell、Python、AppleScript 和 Node.js 脚本。导入时会读取 Raycast 的标题、输出模式、首个参数提示和工作目录。

在设置里，双击自建脚本、文本片段或快速链接即可编辑。行末的「更多」只提供编辑和删除。旧版本中停用的脚本和片段会恢复可用，原有快捷键也会重新生效。

在启动器输入「搜索快捷脚本」或默认别名 `scr`，可在两栏视图中筛选脚本并查看源码。快捷脚本和文本片段（`sn`）的左栏会在名称右侧显示已配置的别名。按回车运行、⌘N 新建、⌘E 编辑、⌘↵ 复制源码，也可以直接输入脚本名称或别名，或按全局快捷键运行。

填了参数提示时，启动器会先收取一段文本，以单个参数传给脚本。运行成功后可以显示轻提示、打开输出面板、静默完成或把标准输出复制到剪贴板。

从主搜索或 `scr` 运行脚本后，启动器立即收起。在「自动返回首页」设定的时间内（默认 5 分钟）重新打开，可回到刚才的列表。

脚本运行超过 180 毫秒时，屏幕底部会显示运行进度，不影响点击或输入。通过全局快捷键或 `asky://` 运行也一样。完成或出错时，提示会原地更新，单行提示只改变宽度。静默成功时提示消失，选择输出面板时则打开面板。

脚本出错时，点击「查看详情」按钮即可打开运行历史并选中这次运行，在右栏查看参数、退出码和运行日志。提示中只有这个按钮会响应点击，其余区域的点击会传给下方窗口。

从「查看详情」进入后，按 Esc 或点左上角的返回箭头回到启动器首页。若历史页有搜索词，第一次按 Esc 会先清空搜索词。在空白首页再按 Esc 才收起启动器。

在启动器输入 `scrh` 或在脚本列表按 ⌘H 打开运行历史，可搜索脚本名、参数、输出和错误。在设置中搜索 `scrh` 可配置这条指令的别名、快捷键和启用状态。

按回车或 ⌘R 用原参数运行当前版本，⌘E 编辑，⌘C 复制输出，⌃⌫ 删除记录。输出面板也支持 ⌘R 原地重跑和复制全文。从历史页或输出面板重跑时，进度和结果都在原处更新。

本机保留最近 200 次正式运行的参数和日志，每条输出最多 64 KiB。试运行不留记录。运行历史不参与配置备份和 iCloud 同步。删除脚本后仍可查看历史，可在「更多」中清空。

脚本以当前用户的权限运行，请先核对来源。应用内 AI 每次新建、修改或运行脚本都需要你确认，即使已开启完全访问。保存不会执行脚本。导出快捷脚本备份时会包含源码，请勿在脚本里写入密钥。

#### 剪贴板、快速预览与计算取色

- **剪贴板历史**在本机保存文本、图片和文件。离线 OCR 让你凭截图里的一句话找回原图，再以 PNG 或 TIFF 格式粘贴。
- **快速预览**贯穿启动器、剪贴板、记事本和 AI 对话。按 `⌘Y` 查看文件、链接、片段或笔记。在对话中放大表格或图表后，按同一快捷键即可收起。
- **计算与取色**直接在搜索框里完成。输入算式，或试试单位换算 `2 km to m`、汇率换算 `1 USD in JPY` 和时区换算 `UTC 8 in Tokyo`。屏幕取色器保留最近 200 种颜色，支持 HEX、RGB 和 HSL 等格式。
- **Unix 时间戳**　输入 10 位秒数或 13 位毫秒数（如 `1798444800000`）查看本地时间，或按 `YYYY-MM-DD HH:mm:ss` 输入本地时间换算成秒数。仅识别 2000 至 2100 年元旦之间的时间，按回车复制结果。

#### 原生 AI 助手

连接本机的 Codex、Claude Code、Cursor、OpenCode 2 或兼容 OpenAI 的服务。拖入截图、PDF，或链接当前应用窗口，让 AI 结合画面和窗口内容回答。

- **发送前看图**　点击缩略图，或按 `⌘Y` 预览鼠标悬停的图片。没有悬停时从最后添加的图片开始。用 `←` / `→` 翻看，按 `⌘Y` 或 `Esc` 回到草稿原来的光标或选区。要移除图片、文件或大段粘贴文本，将鼠标悬停在对应卡片上，再点右上角的 ×。
- **单窗并行**　最多 3 个任务在同一窗口独立流式回复，可随时对其中一路补充指令或叫停。内联表单等待填写时释放运行资源，上滚填完即可继续，其他任务照常进行。
- **并行调研**　联网检索无需额外搜索密钥。一次调研可同时查证最多 4 个问题，子任务只读且不会再派生任务。
- **记忆与人设**　在「设置 › 智能体」中，点「人设」编辑 `SOUL.md`，点「记忆」编辑 `MEMORY.md`。你也可以在对话里要求调整人设。Asky 保留你的原话，支持跨语言检索长期记忆、本机月志和你允许使用的过往对话。
- **核对改动**　结果卡提供「查看改动」时，可查看单行文字的修改或多行内容的逐行增删，并复制修改后的全文。
- **处理结果**　原生矢量 Mermaid 图表可放大查看、导出 PNG，表格可一键复制或导出 CSV。回复还可保存为 Skill 或移交编程助手。
- **跨应用操作**　选中文字，用全局「快速操作」翻译、改写或总结。对话可联动 Apple 日历、提醒事项、备忘录、通讯录和地图，也能起草短信。

#### 内置效率工具

- **[记事本](docs/notepad.md)**　用 `⌥N` 呼出实时 Markdown 浮窗，支持代码高亮、任务列表和插图。按 `⌘P` 检索标题或正文，或用 `ns` 在启动器中并排浏览笔记列表与预览。
- **[文本片段](docs/snippets.md)**　在双栏编辑器中编写富文本、设置标签和动态占位符。按标签筛选常用回复，或在其他应用里输入别名自动展开。
- **截图与「截图问 AI」**　用 `capa` 直接截取当前外部应用窗口并带入 AI 对话。截图可冻结多屏、吸附窗口、放大像素，支持自动识别固定顶栏和底栏的长截图 `capl`、贴图置顶 `capp` 和离线取字 `capo`。用箭头、步骤编号或马赛克标注，再从 25 套渐变、内置壁纸和自选图片中挑选背景。
- **日历**显示今天起的日程和下一场会议倒计时，也支持新建日程。用**窗口管理**的分屏命令排列窗口，保存为场景后即可一键恢复多个窗口的布局。
- **系统动作**让你从原生液态玻璃菜单栏面板切换外观、调节音量和控制播放。
- **浏览器搜索**无需扩展，可在本机只读搜索 Chrome、Safari、Dia 和 ego(lite) 的标签页、书签与近 90 天历史。

#### iCloud 同步、备份与隐私

开启 iCloud 同步后，Asky 通过 CloudKit 或 iCloud 云盘在多台 Mac 间双向同步笔记与配图、文本片段、AI 记忆、人设及通用设置。每次只同步变更内容，笔记发生冲突时自动保留副本。

JSON 备份支持 14 类配置，包括快捷脚本、网页搜索指定的浏览器和自定义 MCP 应用的名称、路径及标识。恢复后，新增的 MCP 应用默认停用，需要重新授权。

在「设置 → 备份 → 从 Raycast 导入」中选择 Raycast 2.x 的 `.rayconfig`，输入导出密码即可在本机解锁。单独导出的文本片段或快速链接 JSON 可直接预览。

勾选要导入的文本片段、快速链接、应用和内置指令的别名与快捷键。剪贴板文本默认不勾选。默认合并会保留本机已占用的别名和快捷键，也可以改为覆盖所选项目。

「设置 → 使用情况」和分享图中的统计数字达到 10,000 后，所有语言都统一使用 K、M、B、T 缩写。在设置中，将指针悬停在 `123M` 这样的数字上可查看精确值，悬停在 20 周热力图的日期格上可查看当天的启动器呼出次数和 AI 提问次数。

Asky 使用 SwiftUI 和 AppKit 构建，支持 8 种界面语言与 macOS 26+ 液态玻璃。搜索和剪贴板历史离线可用，API Key 仅保存在本机钥匙串。Asky 不向作者服务器上传用户数据，AI 请求可能发往你配置的服务。详见[隐私政策](PRIVACY.md)。

### 插件、Skills 与双向 MCP

- **插件**可从本地或 GitHub Release 安装和更新，发布包通过 SHA-256 校验。[API v4](docs/plugin-ui.md) 将 TSX 组件渲染为原生界面，[API v2](docs/plugins.md) 支持原生可执行插件。浏览[全部示例](examples/plugins/)，从[静态列表](examples/plugins/symbols/symbols.json)、[交互表单](examples/plugins/studio/src/index.tsx)或 [Swift 插件](examples/plugins/native-echo/asky-plugin.json)开始。
- **本机 Skills**　Asky 自动发现 `~/.agents/skills`、`~/.codex/skills` 和 `~/.claude/skills` 下的技能，按需读取 `SKILL.md`。在「设置 › AI 能力」中管理目录和技能开关。已启用的技能可按智能体执行权限运行自带脚本或本机命令，默认工作目录是技能目录。Asky 从登录 Shell 的 PATH 和常用安装目录查找程序。
- **接入外部 MCP**　内置 AI 可通过 stdio、Streamable HTTP 或 SSE 调用工具。远程服务支持 OAuth，令牌保存在钥匙串。启用超过 24 个工具时，Asky 按需检索加载。
- **向外提供 Asky 能力**　通过 `asky-mcp` 一键连接 Claude Code、Claude Desktop、Cursor、Codex 或 OpenCode。按客户端管理五组权限，涵盖内容与效率、操控与状态、个人敏感数据、扩展与联网，以及 Apple 与系统原生能力。所有外部写操作均需在 Asky 原生弹窗中确认。

### 安装与快速配置

适用于搭载 **Apple Silicon** 且运行 **macOS 14 Sonoma 或更高版本** 的 Mac。可通过 Homebrew 安装。

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

也可从 [Releases](https://github.com/Niall-Young/Asky/releases) 下载 DMG，将 Asky 拖入「应用程序」。发行版经开发者签名和 Apple 公证，内置自动更新，安装更新前校验 SHA-256 和签名。

1. **唤起**　从菜单栏或按 `⌥Space` 打开搜索，输入应用名并按 `Return`。
2. **授权**　「设置 › 系统权限」按开启状态分组。点击「去授权」，按需为自动粘贴和窗口管理开启辅助功能，为截图开启屏幕录制权限。
3. **快捷键**　在「设置 › 快捷键」点击右上角的放大镜，按功能名、指令别名或已绑定的按键搜索。切换全局和应用内快捷键时会保留搜索词。你可以录制组合键、双击修饰键或自定义指令别名。
4. **AI（可选）**　在「设置 › 智能 › 模型配置」连接已登录的本机 CLI 或模型服务。

设置窗口左上角的红色按钮用于关闭，黄色按钮可将窗口最小化到程序坞。点击绿色按钮可将窗口拉满当前屏幕的可用高度，宽度不变，也不会进入全屏。再次点击可恢复放大前的高度和顶边位置。放大期间横向拖动窗口，缩回时会保留新的水平位置。

在「设置 › 通用」开启「登录时启动」时，如果 macOS 要求批准，点浮层提示中的「打开登录项设置」即可前往授权。进入设置页或关闭开关时不会弹出提示。

### 常用快捷键与指令

| 功能 | 默认快捷键与指令 |
| --- | --- |
| 快速搜索 | `⌥Space` 唤起，`app` 应用，`file` 文件，`menu` 菜单 |
| 剪贴板历史 | `⌃⇧C` 或 `cb` |
| AI 对话 | `⌃⇧A` 打开，`⌘↵` 转向 |
| 对话思考强度 | `⌃⇧↑` 提升一档，`⌃⇧↓` 降低一档。仅限支持调节的模型。到达上限或下限后再按，档位文字会轻轻回弹（开启「减少动态效果」时除外） |
| 记事本 | `⌥N` 或 `note` 打开，`nc` 新建，`ns` 搜索 |
| 菜单与搜索结果 | 按 `↑`、`↓` 移动，长按也会停在首项或末项 |
| 快速预览 | `⌘Y` 预览，`⌘K` 更多操作 |
| 截图 | `cap` 后单击高亮窗口选中整窗，或拖动自由框选。用 `capl` 截长图，`capf` 截全屏 |
| 截图取色 | 放大镜读数和选区尺寸会随背景明暗自动切换深浅底色。放大镜显示时按 `C` 复制中心像素的色值并退出截图，桌面会显示已复制的色值 |
| 截图处理 | `capo` 取字，`capp` 贴图，`capa` 截图问 AI |
| 贴图 | 滚动或双指捏合可缩放，手指离开触控板即停止缩放。按住 `⌥` 向上滚动更不透明，向下更透明（20%–100%）。右键菜单和「更多」同步显示当前值 |
| 文本片段 | `sn` 搜索，`snc` 新建，`snm` 管理 |
| 快速链接 | `ql` 搜索，`qlc` 新建 |
| 日历 | `cal` 日程，`cals` 搜索，`caln` 新建 |
| 联系人 | `contact` 搜索，`newcontact` 新建 |
| 窗口 | `⌃⇧W` 或 `sw` 搜索，`wm` 分屏与场景 |
| 系统 | `sa` 系统动作，`ss` 系统设置 |
| 浏览器 | `bm` 书签，`st` 标签页，`hy` 历史 |
| 计算与取色 | `calc` 计算历史，`co` 取色，`coh` 取色历史 |
| 终端与网页 | `> pwd` 终端命令，`go Swift` 网页搜索 |

<details><summary><b>URL Scheme（<code>asky://</code>）</b></summary>

在启动器用 `⇧⌘C` 复制深层链接，供 Apple 快捷指令或终端 `open` 调用。`q` 可省略，最多 512 个字符。分享前请检查参数。

| 链接 | 用途 |
| --- | --- |
| `asky://search?q=swift` | 快速搜索 |
| `asky://clipboard?q=hello` | 搜索剪贴板 |
| `asky://windows?q=Xcode` | 搜索打开的窗口 |
| `asky://note/<UUID>` | 打开笔记 |
| `asky://chat?prompt=Hello&new=1` | 新建对话并预填草稿，不自动发送 |
| `asky://settings/<tab>` | 打开[设置页](Packages/KulaCore/Sources/Router/AskyURLRoute.swift)，如 `iCloudSync` 或 `mcp` |
| `asky://color-picker` | 启动屏幕取色 |
| `asky://command/files?q=PDF` 或 `asky://command/go?q=Swift` | 搜索文件或网页 |
| `asky://contact/<id>` | 在 Asky 中定位联系人 |
| `asky://window-command/left-half` | 将窗口移到左半屏 |
| `asky://window-room/<UUID>` | 恢复窗口场景 |
| `asky://system-action/lock-screen` | 锁定屏幕 |
| `asky://system-setting/trackpad` | 打开触控板设置 |
| `asky://quicklink/<UUID>?q=Asky` | 带参数打开快速链接 |
| `asky://script/<UUID>?q=Asky` | 向已保存的快捷脚本传入一个参数 |
| `asky://command/script-search` | 搜索快捷脚本 |
| `asky://command/script-create` | 新建快捷脚本 |
| `asky://command/script-history` | 打开脚本运行历史 |
| `asky://settings/scriptCommands` | 打开快捷脚本设置 |
| `asky://quick-action/<id>` | 对选中文字执行快速操作 |
| `asky://snippet/<id>` | 展开文本片段 |
| `asky://shortcut/<name>` | 按名称运行 Apple 快捷指令 |
| `asky://plugin/<plugin-id>/<command>?q=swift` | 运行已启用的插件指令 |

在启动器中按 `⇧⌘C` 或从「更多」复制深层链接。外部链接不能直接提交终端命令或退出 Asky。运行已保存的脚本、携带参数的指令或系统操作时，首次使用需要确认。

</details>

### 开发与项目结构

构建需要 **Xcode（Swift 6.2+）** 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。默认 Debug 构建需要项目指定的 Developer ID 证书。

```sh
brew install xcodegen && xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

运行 `./scripts/check.sh` 检查仓库规则、代码健康和变更，构建 MCPBridge 并运行 KulaCore 测试。Debug 构建后可用 `./scripts/run-stress.sh --tier quick --suite all` 进行[压测](App/Tests/Stress/README.md)。

先在同一 DerivedData 目录构建 Release，再运行 `./scripts/run-stress.sh --suite ui --app-configuration Release`，可离屏测量截图美化、设置切页、开关和滚动。

Debug 构建后，运行 `python3 App/Tests/run-settings-regression.py --status-menu` 可离屏验证菜单栏的菜单项、快捷键和勾选状态，并测量主菜单构建、刷新和布局耗时。

Debug 构建后，运行 `python3 App/Tests/run-settings-regression.py --form-polish` 可离屏检查九种语言的表单布局，并验证滚动边缘的渐进模糊与透明渐变。测试用 Metal 导出浅深色 2× 对照图，展示启动器与快捷脚本表单的穿栏效果，以及表单置顶、滚动中和到底时的状态。

用 `python3 App/Tests/run-settings-regression.py --settings-interactions` 离屏点击设置侧栏、搜索结果、二级页和欢迎引导。用 `python3 App/Tests/run-configuration-backup-regression.py` 验证全部和部分配置恢复。两项测试都使用隔离的内存凭据。

运行 `./scripts/check.sh --app` 可追加 Debug 构建、验签和离屏测试，覆盖八种语言、表单键盘导航、快捷脚本、操作菜单的对齐与配色、「更多」菜单滚动、回复协议、表情角标与 AI 卡片。资源紧张时可用 `ASKY_BUILD_JOBS=3 ASKY_SERIAL_TESTS=1 ./scripts/check.sh --app` 限制构建并发并串行运行 KulaCore 测试。

Debug 构建后，运行 `python3 App/Tests/run-agent-reply-regression.py --composer-model` 可离屏检查八种语言下思考强度按钮是否贴合当前文字，以及切换档位时输入框能否自动展开和收回。将 `ASKY_COMPOSER_EXPORT` 设为已有目录可导出浅色和深色 2× 对照图。

Debug 构建后，运行 `python3 App/Tests/run-agent-reply-regression.py --share-preview` 可离屏检查「分享回复」的窗口对齐与高度。短回复在来源窗口内居中，长回复的预览高度上限跟随独立 AI 窗口，从启动器打开或没有可见来源时上限为 680 pt。两种情况下，预览高度都不超过屏幕可用高度减去 16 pt，居中后仅在越界时调整位置。

测试还会验证长文滚动和主题切换，逐字节、逐像素比对复制与保存的完整 PNG，并将 2× 预览图写入 `build/share-preview/`。

已有 Debug 构建时，单独运行 `python3 App/Tests/run-agent-reply-regression.py --card-catalog`，可在 `build/` 下生成浅色和深色的 AI 对话卡片图鉴，并生成图标与改动统计特写 `ai-card-logos-diff-fixed.png` 和模板总图 `ai-card-system-spec-sheet.png`。总图展示顶栏图标组、标题、底部按钮和五种正文布局。

`ai-card-form-padding-fixed.png` 以 2× 分辨率并排展示浅色和深色下的单选、多选、日期时间和只读表单。

| 目录 | 职责 |
| --- | --- |
| [`App/`](App/) | SwiftUI 与 AppKit 界面及交互 |
| [`Packages/KulaCore/`](Packages/KulaCore/) | 搜索、存储、AI 与系统集成 |
| [`MCPBridge/`](MCPBridge/) | 本地 `asky-mcp` 桥接服务 |
| [`PluginSupport/`](PluginSupport/) | API v1 JavaScript 插件兼容脚本 |
| [`examples/plugins/`](examples/plugins/) | API v4 界面与 API v2 原生插件示例 |
| [`docs/films/pulse/`](docs/films/pulse/) | 宣传片动画、原创配乐与渲染说明 |

使用统计及其分享图中的数字采用 [DINish Bold 4.007](https://github.com/playbeing/dinish/releases/tag/v4.007)，字体随应用分发，遵循 [SIL Open Font License 1.1](App/Resources/ThirdParty/DINish/OFL.txt)。

[使用指南](https://asky.work/docs) · [开发与发布](docs/development.md) · [参与贡献](CONTRIBUTING.md) · [MIT 许可证](LICENSE) · [返回顶部 ↑](#top)

---

<a id="english"></a>
## English

[Features](#core-features) · [Plugins](#plugins-skills--mcp) · [Install](#installation--setup) · [Shortcuts](#shortcuts--commands) · [Development](#development--project-structure)

### Core Features

#### Quick Search and Quicklinks

Press `⌥Space` to find apps, files, contacts, open windows, and menu commands in the active app. Search by name or Pinyin, filter by category, or browse folders. Suggestions adapt to what you open most often.

The local index respects `.gitignore`. When you save a new revision, Asky weighs modification dates and recent use so the latest file can take the old favorite’s place. Build Quicklinks with `{query}` and `{clipboard}` to send a search term or copied text straight to a website.

When a search in Script Commands (`scr`), Snippets (`sn`), or Quicklinks (`ql`) returns no matches, Asky shows an illustration and a short title. Press Return or click **Create** in the lower-right corner to open a form with your search text in the name field. For Quicklinks, text starting with `http://` or `https://` goes into the URL field instead. Press Esc or save to return to your search.

In **Settings › Features › Browser Search**, open **Built-in Web Searches** to enable or disable individual web and AI searches and set their aliases and shortcuts. For example, type `gh SwiftUI` to search GitHub.

On the main **Browser Search** page, use **Open Searches With** to choose the system default or a browser installed on this Mac. If you uninstall that browser, Asky falls back to the system default.

#### Script Commands

Type `scrc` in the launcher to create a script. Creating or editing a script in **Settings › Launcher › Script Commands** opens the same launcher form. Use ⌥Tab to indent code on the left. Fill in **Argument Hint** to show **Test Argument** below **Working directory** on the right. Click **Test Run** at the bottom of that column to see output or errors. Press ⌘↵ to save the script without the test argument.

In two-column forms such as Script Commands and Snippets, the editor stays in place as you scroll the fields on the right. The scrollbar appears at the right edge of the window. When the text exceeds the editor’s height, scroll inside the editor to read it independently.

Press Tab or ⇧Tab to move between fields, menus, the folder button, and **Test Run**. Press Space, Return, ↑ or ↓ to open a menu and Esc to close it. Type a working directory or click the folder icon to choose one. The script form and its Settings row share one alias. Record a keyboard shortcut in Settings.

In Settings, you can change the aliases, assign global hotkeys, or disable the search, creation, and history commands individually. You can also import shell, Python, AppleScript, and Node.js scripts. Imports recognize Raycast titles, output modes, first argument placeholders, and working directories.

In Settings, double-click a saved script, snippet, or custom Quicklink to edit it. The **More** menu at the end of the row offers only **Edit** and **Delete**. Previously disabled scripts and snippets become available again, including their assigned hotkeys.

In the launcher, enter **Search Script Commands** or the default alias `scr` to filter the list and preview the selected script. The script and snippet (`sn`) lists show configured aliases to the right of each name. Press Return to run it, ⌘N to create a script, ⌘E to edit it, or ⌘↵ to copy its source. You can also run a script by name, alias, or global hotkey.

If you set a placeholder, the launcher asks for text and passes it as a single argument. On success, show a brief notification, open the output panel, stay silent, or copy standard output to the clipboard.

Running a script from the main search or `scr` closes the launcher immediately. Reopen it within the configured reset interval (five minutes by default) to return to the list.

If a script runs for more than 180 ms, a status message appears at the bottom of the screen without taking keyboard focus or intercepting clicks. Global hotkeys and `asky://` links work the same way. The message updates in place with the result or error. Single-line messages keep the same height as the width adjusts. On success, silent mode clears the message and preview mode opens the output panel.

If a script fails, click the **View Details** button to open run history with that run selected. The right pane shows its argument, exit code, and logged output. Clicks elsewhere on the message pass through to the window underneath.

From **View Details**, press Esc or click the back arrow to return to the main search. If you’ve filtered the history, the first Esc clears the filter. Press Esc again in the empty main search to close the launcher.

Enter `scrh` in the launcher or press ⌘H in the script list to search run history by name, argument, output, or error. Search for `scrh` in Settings to change the command’s alias or shortcut, or to enable or disable it.

Press Return or ⌘R to run the current script with the original argument, ⌘E to edit, ⌘C to copy output, or ⌃⌫ to delete a record. The output panel also supports ⌘R to rerun in place and a button to copy the full text. Reruns in history and the output panel show progress and results in place.

Asky stores the last 200 runs on this Mac, including arguments and up to 64 KiB of output per run. Test runs stay out of history. Configuration backups and iCloud sync exclude history. Deleting a script leaves its records available. Use **More** to clear them.

Scripts run with your account’s permissions. Review the source before running one. The in-app AI needs your approval each time it creates, edits, or runs a script, even with full access. Saving a script does not run it. Script backups include the source code, so keep secrets out of your scripts.

#### Clipboard, Quick Preview, and calculations

- **Clipboard history** keeps text, images, and files on your Mac. Find a screenshot by a phrase inside it with offline OCR, then paste it as PNG or TIFF.
- **Quick Preview** works across the launcher, clipboard, Notepad, and AI chat. Press `⌘Y` to preview files, links, snippets, or notes. The same shortcut closes expanded tables and diagrams in chat.
- **Calculator and color picker** work from the search field. Enter an expression or convert units, currencies, and time zones with `2 km to m`, `1 USD in JPY`, or `UTC 8 in Tokyo`. Pick a screen color in HEX, RGB, or HSL and revisit your last 200 colors.
- **Unix timestamps** work in both directions from January 1, 2000 through January 1, 2100. Enter 10 digits for seconds or 13 for milliseconds (for example, `1798444800000`) to see local time. Enter local time as `YYYY-MM-DD HH:mm:ss` to get Unix seconds. Press Return to copy the result.

#### Native AI assistant

Connect a local CLI such as Codex, Claude Code, Cursor, or OpenCode 2, or use an OpenAI-compatible service. Drop in a screenshot or PDF, or link the active app to share its window and context.

- **Check images before sending.** Click a thumbnail or press `⌘Y` to preview the image under the pointer. With no thumbnail under the pointer, the newest image opens first. Browse with `←` / `→`, then press `⌘Y` or `Esc` to return to your draft with the cursor or selection intact. To remove an image, a file, or a block of pasted text, hover over its card and click the × in the upper-right corner.
- **Run up to three tasks in one window.** Each reply streams independently. Steer or stop one task without interrupting the others. An unanswered form frees up its task slot. Scroll back and fill it in to resume.
- **Research in parallel.** Web search works without a separate API key. The assistant can investigate up to four questions at once with read-only tasks that cannot spawn further tasks.
- **Memory and persona.** In Settings › Agent, open Persona to edit `SOUL.md` or Memory to edit `MEMORY.md`. You can also ask Asky to adjust its persona in chat. Asky keeps your original wording and can search across languages in memory, local monthly journals and past conversations you allow it to use.
- **Review changes.** When a result card offers View Changes, inspect edits within a line or compare added and removed lines. Copy the full updated text from the comparison.
- **Reuse an answer.** Zoom into native vector Mermaid diagrams and export PNGs. Copy a table in one click or export CSV. Save a reply as a Skill or hand it off to a coding assistant.
- **Work across apps.** Use global Quick Actions to translate, rewrite, or summarize selected text. Chat connects to Apple Calendar, Reminders, Notes, Contacts, and Maps, and can draft texts in Messages.

#### Built-in tools

- **[Notepad](docs/notepad.md)** opens a floating live Markdown editor with `⌥N`. Add highlighted code blocks, task lists, and images, then search with `⌘P` or use `ns` for a two-pane preview.
- **[Snippets](docs/snippets.md)** combines a rich-text editor with tags and dynamic placeholders. Filter by tag or type an alias to expand a snippet in another app.
- **Screenshots and Ask AI** bring the active window into a chat draft with `capa`. Freeze all displays, snap to windows, magnify pixels, or capture a scrolling page with fixed header and footer detection (`capl`). Pin (`capp`), extract text offline (`capo`), or add arrows, numbered steps, and blur over a choice of 25 gradients, wallpapers, or custom backgrounds.
- **Calendar** shows events from today onward, counts down to the next one, and lets you add events. Use **Window Management** to tile windows and save a layout as a Window Room to restore it in one action.
- **System Actions** put appearance, volume, and playback controls in a native Liquid Glass menu bar panel.
- **Browser Search** finds tabs, bookmarks, and the last 90 days of history locally in Chrome, Safari, Dia, and ego(lite) with read-only access and no extensions.

#### iCloud sync, backup, and privacy

Opt in to incremental, two-way sync over CloudKit or iCloud Drive for notes and images, snippets, AI memory and persona, and shared settings. Conflicting notes get separate copies.

JSON backups cover 14 categories, including scripts, the browser selected for web searches, and names, paths and identifiers for custom MCP apps. Newly restored MCP apps start disabled and require fresh authorization.

In **Settings → Backup → Import from Raycast**, select a Raycast 2.x `.rayconfig` file and enter its export password to unlock it locally. Standalone snippet and quicklink JSON exports open directly in the preview.

Choose snippets, quicklinks, and aliases and hotkeys for apps and built-in commands. Clipboard text is unchecked by default. The default merge keeps existing aliases and hotkeys when they conflict, or you can choose to replace selected items.

Settings → Usage and shared images use K, M, B, and T for counts of 10,000 or more in every language. In Settings, hover over a count such as `123M` to see the exact number. Hover over a day on the 20-week heatmap to see how often you opened the launcher and how many questions you asked AI that day.

Built with SwiftUI and AppKit, Asky supports eight interface languages and Liquid Glass on macOS 26+. Local search and clipboard history work offline. API keys are stored only in the local Keychain. Asky sends no user data to the developer’s servers. AI requests may reach your configured provider. See the [privacy policy](PRIVACY.md).

### Plugins, Skills & MCP

- **Plugins** install and update locally or from GitHub Releases with SHA-256 verification. [API v4](docs/plugin-ui.md) renders TSX components as native views. [API v2](docs/plugins.md) runs native executables. Explore [all examples](examples/plugins/), including a [static list](examples/plugins/symbols/symbols.json), [interactive forms](examples/plugins/studio/src/index.tsx), and a [Swift plugin](examples/plugins/native-echo/asky-plugin.json).
- **Local Skills.** Asky scans `~/.agents/skills`, `~/.codex/skills`, and `~/.claude/skills`, reading each `SKILL.md` on demand. Manage folders and enable skills in Settings › AI Capabilities. Enabled skills can run their own scripts or local commands under the agent’s approval settings. The skill folder is the default working directory. Asky finds programs in your login shell’s PATH and common installation folders.
- **Connect external MCP servers** over stdio, Streamable HTTP, or SSE. Remote servers support OAuth with tokens stored in Keychain. When more than 24 tools are enabled, Asky looks them up on demand.
- **Expose Asky to other clients** through `asky-mcp`. Connect Claude Code, Claude Desktop, Cursor, Codex, or OpenCode in one click. Grant each client access across five groups covering productivity, controls and status, sensitive data, extensions and web access, and Apple apps and system services. Every external write requires confirmation in a native Asky dialog.

### Installation & Setup

Requires **macOS 14 Sonoma or later** on **Apple Silicon**. Install with Homebrew.

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

Or download the DMG from [Releases](https://github.com/Niall-Young/Asky/releases) and drag Asky into Applications. The developer signs each release and Apple notarizes it. The built-in updater verifies the SHA-256 checksum and developer signature before installation.

1. **Launch** from the menu bar or press `⌥Space`, type an app name, and press `Return`.
2. **Grant permissions** in Settings › System Permissions, where permissions are grouped by status. Click Grant Access as needed. Accessibility enables auto-paste and window management. Screen Recording enables capture.
3. **Set shortcuts** in Settings › Shortcuts. Click the magnifying glass in the upper right to search by action name, command alias, or assigned keys. The query stays in place when you switch between global and in-app shortcuts. Record a key combination, double-tap a modifier, or customize command aliases.
4. **Connect AI (optional)** in Settings › Intelligence › Model Configuration with a signed-in CLI or a model provider.

In Settings, the red button closes the window and the yellow button minimizes it to the Dock. Click the green button to fill the available height of the current display without changing the width or entering full screen. Click again to restore the previous height and top edge. If you move the expanded window sideways, it keeps its new horizontal position.

If macOS asks for approval when you turn on **Launch at login** in Settings › General, click **Open Login Items Settings** in the toast to allow Asky to start automatically. Opening a settings page or turning a switch off shows no toast.

### Shortcuts & Commands

| Feature | Default shortcuts and aliases |
| --- | --- |
| Quick Search | `⌥Space` open, `app` apps, `file` files, `menu` menu commands |
| Clipboard history | `⌃⇧C` or `cb` |
| AI chat | `⌃⇧A` open, `⌘↵` steer |
| Chat reasoning effort | On supported models, `⌃⇧↑` raises the level and `⌃⇧↓` lowers it. At either limit, pressing again makes the label bounce slightly unless Reduce Motion is on |
| Notepad | `⌥N` or `note` open, `nc` create, `ns` search |
| Menus and search results | Use `↑` and `↓` to move. Holding either key stops at the first or last item. |
| Quick Preview | `⌘Y` preview, `⌘K` more actions |
| Screenshots | With `cap`, click a highlighted window to select it or drag to select a region. Use `capl` for scrolling captures and `capf` for the full screen. |
| Pick a color during capture | The loupe readout and selection dimensions switch between light and dark backgrounds for contrast. With the loupe visible, press `C` to copy the center pixel’s color and exit capture. A desktop confirmation shows the copied value. |
| Screenshot tools | `capo` OCR, `capp` pin, `capa` ask AI |
| Pinned screenshots | Scroll or pinch to zoom. Zoom stops when you lift your fingers from the trackpad. Hold `⌥` and scroll up to increase opacity or down to decrease it (20%–100%). The context menu and More menu show the current setting. |
| Snippets | `sn` search, `snc` create, `snm` manage |
| Quicklinks | `ql` search, `qlc` create |
| Calendar | `cal` agenda, `cals` search, `caln` create |
| Contacts | `contact` search, `newcontact` create |
| Windows | `⌃⇧W` or `sw` search, `wm` tiling and rooms |
| System | `sa` actions, `ss` settings |
| Browsers | `bm` bookmarks, `st` tabs, `hy` history |
| Math and colors | `calc` calculation history, `co` pick color, `coh` color history |
| Terminal and web | `> pwd` terminal command, `go Swift` web search |

<details><summary><b>URL Scheme (<code>asky://</code>)</b></summary>

Press `⇧⌘C` in the launcher to copy a deep link for Apple Shortcuts or `open` in Terminal. The optional `q` parameter accepts up to 512 characters. Review arguments before sharing.

| Link | Action |
| --- | --- |
| `asky://search?q=swift` | Search the launcher |
| `asky://clipboard?q=hello` | Search clipboard history |
| `asky://windows?q=Xcode` | Find open windows |
| `asky://note/<UUID>` | Open a note |
| `asky://chat?prompt=Hello&new=1` | Start a new chat with an unsent draft |
| `asky://settings/<tab>` | Open a [settings tab](Packages/KulaCore/Sources/Router/AskyURLRoute.swift) such as `iCloudSync` or `mcp` |
| `asky://color-picker` | Pick a screen color |
| `asky://command/files?q=PDF` or `asky://command/go?q=Swift` | Search files or the web |
| `asky://contact/<id>` | Find a contact |
| `asky://window-command/left-half` | Tile a window to the left |
| `asky://window-room/<UUID>` | Restore a Window Room |
| `asky://system-action/lock-screen` | Lock the screen |
| `asky://system-setting/trackpad` | Open Trackpad settings |
| `asky://quicklink/<UUID>?q=Asky` | Open a Quicklink with a query |
| `asky://script/<UUID>?q=Asky` | Pass an argument to a saved Script Command |
| `asky://command/script-search` | Search Script Commands |
| `asky://command/script-create` | Create a Script Command |
| `asky://command/script-history` | Open Script Run History |
| `asky://settings/scriptCommands` | Open Script Commands settings |
| `asky://quick-action/<id>` | Run a Quick Action on selected text |
| `asky://snippet/<id>` | Expand a snippet |
| `asky://shortcut/<name>` | Run an Apple shortcut by name |
| `asky://plugin/<plugin-id>/<command>?q=swift` | Run an enabled plugin command |

Press `⇧⌘C` in the launcher or choose Copy Deep Link from More. External links cannot submit arbitrary terminal commands or quit Asky. Running saved scripts, commands with arguments, or system actions requires consent on first use.

</details>

### Development & Project Structure

Build with **Xcode (Swift 6.2+)** and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The default Debug build requires the project’s Developer ID certificate.

```sh
brew install xcodegen && xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

Run `./scripts/check.sh` for repository rules, code health, diff review, the MCPBridge build, and KulaCore tests. After a Debug build, run `./scripts/run-stress.sh --tier quick --suite all` for [stress tests](App/Tests/Stress/README.md).

Build Release in the same DerivedData directory, then run `./scripts/run-stress.sh --suite ui --app-configuration Release` to measure screenshot beautification, Settings navigation, toggles and scrolling offscreen.

After a Debug build, run `python3 App/Tests/run-settings-regression.py --status-menu` to check menu bar items, shortcuts, and checkmarks offscreen and measure how long the main status menu takes to build, refresh, and lay out.

After a Debug build, run `python3 App/Tests/run-settings-regression.py --form-polish` to check form layout in nine languages offscreen. It checks progressive blur and opacity at scroll edges. Metal renders 2× light and dark comparisons of content scrolling beneath the Launcher and Script Commands controls, plus the form at the top, middle and bottom.

Run `python3 App/Tests/run-settings-regression.py --settings-interactions` to exercise the Settings sidebar, search results, subpages and onboarding offscreen. Run `python3 App/Tests/run-configuration-backup-regression.py` to check full and selective restores. Both tests use isolated in-memory credentials.

Run `./scripts/check.sh --app` to also build and verify the signed Debug app and test localization, form navigation, Script Commands, action menu alignment and colors, More menu scrolling, reply protocols, reaction badges and AI cards offscreen. On busy machines, use `ASKY_BUILD_JOBS=3 ASKY_SERIAL_TESTS=1 ./scripts/check.sh --app` to limit build concurrency and run KulaCore tests serially.

After a Debug build, run `python3 App/Tests/run-agent-reply-regression.py --composer-model` to check that the reasoning button fits the selected label in eight languages and the composer expands and collapses as levels change. Set `ASKY_COMPOSER_EXPORT` to an existing directory to save 2× light and dark comparisons.

After a Debug build, run `python3 App/Tests/run-agent-reply-regression.py --share-preview` to check reply preview alignment and sizing offscreen. Short replies center on the source window. Long previews are capped at the current AI window height, or 680 pt when opened from the launcher or without a visible source. Both caps are limited to the available screen height minus 16 pt. The preview shifts only when centering would put it outside the visible area.

The test also checks scrolling and theme switching, compares the full copied and saved PNGs byte by byte and pixel by pixel, and writes 2× previews to `build/share-preview/`.

With a Debug build available, run `python3 App/Tests/run-agent-reply-regression.py --card-catalog` to render light and dark AI chat card catalogs in `build/`. The same command saves a close-up of source icons and line change counts as `ai-card-logos-diff-fixed.png`. The template sheet `ai-card-system-spec-sheet.png` shows header icons, titles, footer actions and the five body layouts.

The 2× close-up `ai-card-form-padding-fixed.png` compares single-choice, multiple-choice, date and time, and read-only forms in light and dark mode.

| Directory | Responsibility |
| --- | --- |
| [`App/`](App/) | SwiftUI and AppKit interface and interactions |
| [`Packages/KulaCore/`](Packages/KulaCore/) | Search, storage, AI, and system integrations |
| [`MCPBridge/`](MCPBridge/) | Local `asky-mcp` bridge |
| [`PluginSupport/`](PluginSupport/) | Compatibility scripts for API v1 JavaScript plugins |
| [`examples/plugins/`](examples/plugins/) | API v4 UI and API v2 native plugin examples |
| [`docs/films/pulse/`](docs/films/pulse/) | Product film animation, original score, and rendering guide |

Counts in Usage and its shared images appear in [DINish Bold 4.007](https://github.com/playbeing/dinish/releases/tag/v4.007), bundled under the [SIL Open Font License 1.1](App/Resources/ThirdParty/DINish/OFL.txt).

[User guide](https://asky.work/docs) · [Development and releases](docs/development.md#english) · [Contributing](CONTRIBUTING.md#english) · [MIT License](LICENSE) · [Back to top ↑](#top)
