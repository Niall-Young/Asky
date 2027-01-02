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

[核心功能](#核心功能) · [插件与生态](#插件skills-与双向-mcp) · [安装](#安装与快速上手) · [快捷键](#常用快捷键与指令) · [开发](#开发与项目结构)

### 核心功能

#### 快速搜索与日常计算

- **全局检索**：按 `⌥Space` 用名称或拼音查找应用、文件、联系人、打开的窗口及前台菜单命令；本地索引遵循 `.gitignore` 并结合修改时间与使用频率排序，支持逐层浏览文件夹。
- **快速链接与网页搜索**：用 `{query}`、`{clipboard}` 创建 Quicklinks；内置多引擎网页与 AI 搜索（如 `gh SwiftUI`），可自定义别名、快捷键与打开浏览器。
- **计算、换算与取色**：在搜索框内直接计算算式、换算单位/汇率/时区（如 `2 km to m`、`1 USD in JPY`、`UTC 8 in Tokyo`）及双向转换 Unix 时间戳；屏幕取色器支持 HEX、RGB、RGBA、HSL 和 HSLA，保留最近 200 色。
- **快速预览**：在启动器、剪贴板或记事本中按 `⌘Y` 预览选中项，在 AI 对话中点击附件卡或展开按钮查看原图、表格与图表。

#### 原生 AI 助手

Asky 支持 Codex、Claude Code、Cursor、OpenCode 2 和 Antigravity（`agy`）。先在对应的命令行工具中登录，再到「设置 › 模型配置 › 本机 AI」连接。安装后仍显示「未安装」时，点旁边的「刷新」重新检测。也可以使用兼容 OpenAI 的模型服务。

可以拖入截图、PDF，也可以关联当前窗口。Antigravity 目前仅接收文本。你也可以直接让内置助手截图、贴图、识别剪贴板图片中的文字或查询取色历史。每次截屏或将识别文字交给模型前都需确认。

- **单窗并行与调研**：同一窗口最多并行 3 路独立流式对话，支持随时补充转向、内联表单接续，以及免额外密钥的并行联网调研（最多 4 路只读子任务）。
- **对话中的桌面操作**让你在启动器的搜索范围内查找并打开文件、切换应用或给指定窗口分屏。退出、强退或重启应用、批量隐藏应用和关闭窗口每次都要确认。
- **从对话继续操作**。助手可按已授权的浏览器来源查询书签和历史、切换 Chrome 和 ego 的普通标签页，也能展开片段、复制记录、从历史结果续算，或换算时区与时间戳。夏令时切换导致本地时间重复或不存在时，助手会标出歧义。停止记录剪贴板后，仍能查看已授权的历史。
- **逐次确认**。即使已开启完全访问，运行插件和快捷指令、修改命令配置、跨应用粘贴、清理记录、修改通讯录或向终端交付命令前仍需确认。助手只把你明确提供的命令交给偏好终端，无法确认它是否执行成功。附件只加入当前草稿，联系操作只交给相应应用，不会自动发送。
- 记事本等功能尚未启用时，你可以**在对话内确认开启**，让内置助手随即打开它。每次开启都需要确认。外部 MCP 客户端无法开启功能，macOS 权限仍需单独授权。
- **记忆与人设**：在「设置 › 智能体」编辑 `SOUL.md`（人设）和 `MEMORY.md`（记忆），支持跨语言检索长期记忆、本机月志与允许引用的过往对话。
- **结构化结果与跨应用联动**：原生矢量 Mermaid 图表（支持缩放与导出 PNG）、表格导出 CSV、改动逐行对比，回复可保存为 Skill 或移交编程助手；支持全局「快速操作」划词处理，并可联动 Apple 日历、提醒事项、备忘录、通讯录、地图与信息。

#### 内置效率工具

- **[记事本](docs/notepad.md)**：实时 Markdown 浮窗，支持代码高亮、任务列表、插图与全文检索。
- **[文本片段](docs/snippets.md)**：富文本模板编辑器，支持标签筛选、动态占位符与全局别名自动展开。
- **剪贴板历史**：本机保存文本、图片与文件。通过离线 OCR 找回截图，按 PNG 或 TIFF 粘贴，或在「更多」中选择「贴图」置顶原图。
- **截图与「截图问 AI」**：冻结多屏、窗口吸附与像素取色；支持长截图（`capl`）、贴图置顶（`capp`）、离线取字（`capo`）、标注美化，以及 `capa` 直接截窗带入 AI 对话。
- **日历、窗口、系统与浏览器**：查看日程与会议倒计时；分屏与一键恢复窗口场景（Window Room）；原生液态玻璃菜单栏系统控制；免扩展本机只读搜索 Chrome、Safari、Dia 与 ego(lite) 的标签页、书签和近 90 天历史。

#### 同步、迁移与隐私

- **iCloud 同步**：支持通过 CloudKit 或 iCloud 云盘增量双向同步笔记与配图、文本片段、AI 记忆、人设及通用设置，冲突笔记自动保留副本。
- **备份与 Raycast 导入**：JSON 备份覆盖 14 类配置。支持在本机读取 Raycast Classic 和 2.x 的加密或未加密 `.rayconfig` 文件，以及单独导出的片段和快速链接 JSON。预览各类可导入和跳过的条数后，可选择合并或覆盖。
- [快捷脚本](docs/script-commands.md)已暂时下线，本地脚本、运行历史、别名和快捷键设置均保留。
- **原生与隐私**：基于 SwiftUI 与 AppKit 构建，支持 8 种界面语言。在 macOS 26+ 上，关闭液态玻璃只改变窗口背景，按钮与菜单仍保留原生玻璃效果。搜索与剪贴板历史离线可用，API Key 仅存本机钥匙串，不向作者服务器上传数据，详见[隐私政策](PRIVACY.md)。

全新安装后首次打开 Asky 会显示五步欢迎引导，老用户升级时会自动跳过。点击首屏的「导入配置」，可从 Asky 备份或上述 Raycast 文件中选择要恢复的项目。完成、关闭或成功导入后，引导不再自动弹出。仅 Debug 版可从菜单栏选择「预览欢迎引导」重新打开。

### 插件、Skills 与双向 MCP

- **插件系统**：支持从本地或 GitHub Release 安装与更新（SHA-256 校验）。[API v4](docs/plugin-ui.md) 将 TSX 渲染为原生界面，[API v2](docs/plugins.md) 支持原生可执行插件。查看[全部示例](examples/plugins/)（含[静态列表](examples/plugins/symbols/symbols.json)、[交互表单](examples/plugins/studio/src/index.tsx)与 [Swift 插件](examples/plugins/native-echo/asky-plugin.json)）。
- **本机 Skills**：自动发现 `~/.agents/skills`、`~/.codex/skills`、`~/.claude/skills` 并按需读取 `SKILL.md`，在「设置 › AI 能力」统一管理目录与开关。点击 [QuickBU](https://quickbu.pages.dev/) 旁的「安装」，Asky 会打开 Chrome 扩展商店并自动安装本机组件（需 Node.js 20+）。在商店添加扩展后，即可随时开关浏览器操控。
- **接入外部 MCP**：支持 stdio、Streamable HTTP 与 SSE（含 OAuth 钥匙串鉴权），工具超过 24 个时按需检索加载。
- **向外暴露能力（`asky-mcp`）**：一键连接 Claude Code、Claude Desktop、Cursor、Codex 或 OpenCode，按客户端划分五组权限，所有外部写操作均需原生弹窗确认。

### 安装与快速上手

需要搭载 **Apple Silicon** 且运行 **macOS 14 Sonoma 或更高版本** 的 Mac。

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

也可从 [GitHub Releases](https://github.com/Niall-Young/Asky/releases) 下载 DMG 拖入「应用程序」。发行版经开发者签名与 Apple 公证。在「设置 › 关于」中点「检查更新」，发现新版本后会直接下载，即使已关闭自动更新。Asky 校验 SHA-256 与签名后，点「重启并更新」即可安装。

1. **唤起**：从菜单栏或按 `⌥Space` 打开启动器，输入应用名并回车。
2. **授权**：在「设置 › 系统权限」按需授予辅助功能（自动粘贴、窗口管理）与屏幕录制（截图）权限。
3. **快捷键**：在「设置 › 快捷键」按类型多选筛选，再按名称、别名或按键搜索。展开分组即可修改别名和快捷键。带默认值的快捷键始终显示「↺」，改动后可点击恢复。无默认值的快捷键可悬停点击「×」解绑，也可在录制时按退格键。
4. **连接 AI（可选）**：在「设置 › 智能 › 模型配置」接入本机 CLI 或模型服务。

在设置中，使用文本片段、快速链接或快速操作的「更多」菜单即可停用或重新启用条目，保留原有内容和快捷键。点系统动作或插件命令名称旁的箭头，可在原位展开配置。

在「设置 › 文件搜索 › 本地索引」点「重建索引」可查看进度。点「取消重建」可继续使用原索引。重建完成后会显示更新时间。页面底部可查看索引统计，设置是否索引网络盘与外置磁盘、保留断卷条目或在空间不足时停止索引。

**应用快捷键**可在「设置 › 快捷键」按应用名搜索。在「启动器 › 应用」可添加其他位置的应用，设置别名和快捷键，选择「切换显隐」或「始终唤出窗口」。有辅助功能权限时可恢复最小化窗口，无窗口或无权限时会请求应用重新打开。

**窗口管理**启用后，可在「设置 › 窗口管理」分别调整屏幕边距和窗口间距。快捷键默认为「自定义」。选择 Rectangle / Magnet 或 Spectacle 即可套用，覆盖前会先确认。修改或清空分屏快捷键会自动切回「自定义」，手动切回时保留现有键位。

在设置或启动器 `wm` 的场景编辑器中，点「添加」可按应用名或窗口标题搜索，也可一次追加当前窗口。点九宫格选位置，右键可选三等分、六分屏等布局。左右拖动 W、H、X、Y 字母，或按住 `⌥` 拖动输入框，可按 1% 步进调整并实时预览。拖动时按 `Esc` 还原。在 `wm` 中按应用名或别名查找场景，按 `⇧⌘C` 复制所选场景或分屏指令的深链。在「设置 › 窗口管理」直接查看场景，点「更多」可恢复、编辑、复制、停用、启用或删除场景。连按半屏或四角快捷键可按 ½、⅔、⅓ 循环，也可搜索六分屏、四等列和居中 ¾。Spectacle 用 `⌃⌥C` 居中，保留 `⌥⌘C` 复制路径。

**桌面空间**指令可切换空间，或拖动当前窗口到相邻的普通桌面。请授权辅助功能并启用调度中心的左右切换空间快捷键，无需关闭 SIP。在「设置 › 窗口管理」展开「将窗口移到下一个空间」，可关闭默认开启的末尾自动新建。要在第一个空间左侧添加桌面，请在调度中心新建并拖到最左侧。

**拖拽分屏**在启用窗口分屏并授予辅助功能权限后默认生效，可在「设置 › 窗口管理」关闭「拖拽窗口贴边自动分屏」。拖动其他应用的窗口到屏幕边缘，看到预览后松手即可分屏。按 `Esc` 取消。将已分屏的窗口拖离边缘可恢复原尺寸。

- 左右边缘分左右半屏，靠近角落的侧边分上下半屏。四角分屏占 ¼，顶边中央最大化。
- 底边左、中、右三段各占 ⅓。从左段或右段沿底边滑到中段，可占对应一侧的 ⅔。
- 跨屏时，指针在两屏接缝停留 220 毫秒才会显示预览。

### 常用快捷键与指令

新安装时仅预设 `⌥Space` 唤起启动器。打开「设置 › 快捷键」，点「一键应用」即可配置下表中的剪贴板历史、AI 对话、记事本和搜索窗口快捷键，以及语音输入 `⌃⇧Space`。替换已有键位前会请求确认。应用成功后横幅随即收起。手动修改或清空任意快捷键后，横幅会保留到离开当前页，下次进入时不再显示。升级保留原配置，停用的功能仍保持关闭。

| 功能 | 快捷键与指令 |
| --- | --- |
| 快速搜索 | `⌥Space` 唤起，`app` 应用，`file` 文件，`menu` 菜单 |
| 快速预览与操作 | `⌘Y` 预览选中项，`⌘K` 或右键点击结果查看可用操作，右键点击搜索栏标志或点 AI 对话、记事本左上角的双横线打开 Asky 菜单 |
| 剪贴板历史 | `⌃⇧C` 或 `cb` |
| AI 对话 | `⌃⇧A` 打开，`⌘↵` 转向，`⌃⇧↑` / `⌃⇧↓` 调节思考强度 |
| 记事本 | `⌥N` 或 `note` 打开，`nc` 新建，`ns` 搜索 |
| 文本片段 | `sn` 搜索，`snc` 新建，`snm` 管理 |
| 快速链接 | `ql` 搜索，`qlc` 新建 |
| 截图工具 | `cap` 区域/窗口（放大镜按 `C` 取色），`capl` 长图，`capf` 全屏，`capo` 取字，`capp` 贴图（滚轮缩放、`⌥`+滚轮调透明），`capcb` 从剪贴板贴图，`capa` 截图问 AI |
| 日历与联系人 | `cal` 日程，`cals` 搜索，`caln` 新建；`contact` 搜索，`newcontact` 新建 |
| 窗口管理 | `⌃⇧W` 或 `sw` 搜索窗口，`wm` 分屏与场景 |
| 系统与浏览器 | `sa` 系统动作，`ss` 系统设置；`bm` 书签，`st` 标签页，`hy` 历史 |
| 计算、取色与网页 | `calc` 计算历史，`co` 取色，`coh` 取色历史，`> pwd` 终端命令，`go Swift` 网页搜索 |

<details><summary><b>URL Scheme（<code>asky://</code>）</b></summary>

在启动器按 `⇧⌘C` 或从「更多」复制深层链接，供 Apple 快捷指令或终端 `open` 调用。可选参数 `q` 最长 512 字符；外部链接不可直接提交终端命令或退出应用，带参指令与系统动作首次调用需确认。

| 链接 | 用途 |
| --- | --- |
| `asky://search?q=swift` | 快速搜索 |
| `asky://clipboard?q=hello` | 搜索剪贴板 |
| `asky://windows?q=Xcode` | 搜索打开的窗口 |
| `asky://note/<UUID>` | 打开笔记 |
| `asky://chat?prompt=Hello&new=1` | 新建对话并预填草稿（不自动发送） |
| `asky://settings/<tab>` | 打开[设置页](Packages/KulaCore/Sources/Router/AskyURLRoute.swift)（如 `iCloudSync`、`mcp`） |
| `asky://color-picker` | 启动屏幕取色 |
| `asky://command/files?q=PDF` / `asky://command/go?q=Swift` | 搜索文件或网页 |
| `asky://quicklink/<UUID>?q=Asky` | 带参数打开快速链接 |
| `asky://snippet/<id>` | 展开文本片段 |
| `asky://quick-action/<id>` | 对选中文字执行快速操作 |
| `asky://contact/<id>` | 定位联系人 |
| `asky://window-command/left-half` / `asky://window-room/<UUID>` | 分屏或恢复窗口场景 |
| `asky://system-action/lock-screen` / `asky://system-setting/trackpad` | 执行系统动作或打开系统设置 |
| `asky://shortcut/<name>` | 按名称运行 Apple 快捷指令 |
| `asky://plugin/<plugin-id>/<command>?q=swift` | 运行已启用的插件指令 |

</details>

### 开发与项目结构

构建需要 **Xcode（Swift 6.2+）** 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（默认 Debug 构建需要项目配置的 Developer ID 证书）：

```sh
brew install xcodegen && xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

常用检查命令（完整离屏回归、压测、首帧诊断与发布打包流程见 [`docs/development.md`](docs/development.md)）：

```sh
./scripts/check.sh        # 仓库规则、代码健康、变更审查、MCPBridge 构建与 KulaCore 测试
./scripts/check.sh --app  # 追加签名 Debug 构建、本地化及核心离屏回归
```

| 目录 | 职责 |
| --- | --- |
| [`App/`](App/) | SwiftUI 与 AppKit 界面及交互 |
| [`Packages/KulaCore/`](Packages/KulaCore/) | 搜索、存储、AI 与系统集成 |
| [`MCPBridge/`](MCPBridge/) | 本地 `asky-mcp` 桥接服务 |
| [`PluginSupport/`](PluginSupport/) | API v1 JavaScript 插件兼容脚本 |
| [`examples/plugins/`](examples/plugins/) | API v4 界面与 API v2 原生插件示例 |
| [`docs/films/pulse/`](docs/films/pulse/) | 宣传片动画、原创配乐与渲染说明 |

使用统计、分享图和更新进度中的数字采用 [DINish Bold 4.007](https://github.com/playbeing/dinish/releases/tag/v4.007)（[SIL OFL 1.1](App/Resources/ThirdParty/DINish/OFL.txt)）。

[使用指南](https://asky.work/docs) · [开发与发布](docs/development.md) · [参与贡献](CONTRIBUTING.md) · [MIT 许可证](LICENSE) · [English](#english) · [返回顶部 ↑](#top)

---

<a id="english"></a>
## English

[Features](#core-features) · [Plugins](#plugins-skills--mcp) · [Install](#installation--setup) · [Shortcuts](#shortcuts--commands) · [Development](#development--project-structure)

### Core Features

#### Quick Search & Daily Utilities

- **Global search**: Press `⌥Space` to find apps, files, contacts, open windows, and menu commands in the active app by name or Pinyin. Local indexing respects `.gitignore`, ranks newer revisions ahead of stale favorites, and supports folder browsing.
- **Quicklinks & web search**: Build Quicklinks with `{query}` and `{clipboard}`, or use built-in web and AI searches (such as `gh SwiftUI`) with custom aliases, shortcuts, and target browsers.
- **Calculator, conversions & color picker**: Evaluate math, convert units, currencies, and time zones (`2 km to m`, `1 USD in JPY`, `UTC 8 in Tokyo`), and convert Unix timestamps in both directions. Pick screen colors in HEX, RGB, RGBA, HSL, or HSLA with a 200-color history.
- **Quick Preview**: Press `⌘Y` in the launcher, clipboard history, or Notepad to preview the selected item, or click attachment cards and expand buttons in AI chat.

#### Native AI Assistant

Asky supports Codex, Claude Code, Cursor, OpenCode 2, and Antigravity (`agy`). Sign in through the CLI, then connect it in Settings › Model Configuration › Local AI. If the CLI still shows **Not installed**, click **Refresh** to check again. You can also use any OpenAI-compatible provider.

Drop in screenshots or PDFs, or link the active window. Antigravity currently accepts text only. Ask the built-in assistant to capture the screen, pin an image, read text from a clipboard image, or search your color history. Asky asks for approval each time it captures your screen or shares recognized text with the model.

- **Parallel tasks & web research**: Stream up to three independent tasks in one window with mid-run steering and inline forms, plus keyless parallel web research (up to four read-only sub-tasks).
- **Desktop actions in chat** let you find and open files in Launcher search folders, switch apps, and tile a specific window. Quitting, force quitting, restarting, hiding multiple apps, and closing a window always require approval.
- **Continue a task in chat.** Search authorized bookmarks and history, switch regular Chrome and ego tabs, fill in snippet variables, copy records, continue a calculation, or convert time zones and timestamps. Asky flags repeated or missing local times at daylight saving transitions. Pausing clipboard recording keeps authorized history available.
- **Approval for each action.** Even with full access, Asky asks before running plugins or Shortcuts, changing command settings, pasting into another app, clearing records, editing contacts or handing a command to your terminal. Only commands you explicitly supply go to your preferred terminal. Asky cannot verify their exit status. Attachments stay in the current draft and contact actions open the relevant app without sending anything.
- You can **enable features in chat** and have the built-in assistant open them immediately. Each activation requires your approval. External MCP clients cannot enable features. macOS permissions require separate consent.
- **Memory & persona**: Edit `SOUL.md` (Persona) and `MEMORY.md` (Memory) under **Settings › Agent**, with cross-language recall across long-term memory, local monthly journals, and opted-in chats.
- **Reusable outputs & cross-app actions**: Zoom native vector Mermaid diagrams and export PNGs, copy or export CSV tables, inspect line diffs, and save replies as Skills or hand them off to a coding assistant. Use global Quick Actions on selected text and integrate with Apple Calendar, Reminders, Notes, Contacts, Maps, and Messages.

#### Built-in Tools

- **[Notepad](docs/notepad.md)**: A floating live Markdown editor with syntax highlighting, task lists, embedded images, and full-text search.
- **[Snippets](docs/snippets.md)**: Rich-text template editor with tag filtering, dynamic placeholders, and global alias expansion.
- **Clipboard history**: Store text, images, and files locally. Find screenshots with offline OCR, paste as PNG or TIFF, or choose More → Pin Image to keep the original on top.
- **Screenshots & Ask AI**: Freeze all displays, snap to windows, and pick pixel colors; supports scrolling capture (`capl`), pinned overlays (`capp`), offline OCR (`capo`), annotations/backgrounds, and `capa` to send the active window straight into AI chat.
- **Calendar, windows, system & browsers**: View upcoming events and meeting countdowns; tile windows and restore Window Rooms; control system actions from a native Liquid Glass menu bar panel; search Chrome, Safari, Dia, and ego(lite) tabs, bookmarks, and 90-day history locally with no extensions.

#### Sync, Migration & Privacy

- **iCloud sync**: Incremental two-way sync via CloudKit or iCloud Drive for notes and images, snippets, AI memory, persona, and shared settings, keeping separate copies on note conflicts.
- **Backups & Raycast import**: JSON backups cover 14 categories. Open encrypted or unencrypted Raycast Classic and 2.x `.rayconfig` files locally, or import standalone snippet and quicklink JSON exports. Preview available and skipped counts by category before merging or replacing items.
- [Script Commands](docs/script-commands.md#english) is temporarily unavailable. Local scripts, run history, aliases and hotkey settings are preserved.
- **Native & private**: Built with SwiftUI and AppKit in 8 interface languages. On macOS 26+, turning off Liquid Glass changes window backgrounds while buttons and menus retain native glass. Local search and clipboard work offline, API keys stay in the macOS Keychain, and no user data is sent to the developer's servers—see [PRIVACY.md](PRIVACY.md).

Asky opens a five-step welcome tour on first launch after a fresh install. Upgrades skip the tour. Choose **Import Settings** on the first screen to select what to restore from an Asky backup or a Raycast file. Once you finish or close the tour or successfully import a backup, it won't open automatically again. Only Debug builds offer **Preview Welcome Tour** in the menu bar.

### Plugins, Skills & MCP

- **Plugins**: Install and update locally or from GitHub Releases with SHA-256 verification. [API v4](docs/plugin-ui.md) renders TSX components as native views and [API v2](docs/plugins.md) runs native executables. Browse [all examples](examples/plugins/), including a [static list](examples/plugins/symbols/symbols.json), [interactive forms](examples/plugins/studio/src/index.tsx), and a [Swift plugin](examples/plugins/native-echo/asky-plugin.json).
- **Local Skills**: Automatically discovers skills under `~/.agents/skills`, `~/.codex/skills`, and `~/.claude/skills`, reading `SKILL.md` on demand and managing folders/toggles in **Settings › AI Capabilities**. Click **Install** next to [QuickBU](https://quickbu.pages.dev/) to open the Chrome Web Store and install the local components automatically (requires Node.js 20+). Add the extension in Chrome, then toggle browser control anytime.
- **External MCP clients**: Connect MCP servers over stdio, Streamable HTTP, or SSE (with Keychain-backed OAuth); loads tools on demand when more than 24 are enabled.
- **Expose Asky (`asky-mcp`)**: Connect Claude Code, Claude Desktop, Cursor, Codex, or OpenCode in one click with per-client permissions across five groups; every external write requires confirmation in a native Asky dialog.

### Installation & Setup

Requires **macOS 14 Sonoma or later** on **Apple Silicon**.

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

Or download the notarized DMG from [GitHub Releases](https://github.com/Niall-Young/Asky/releases) and drag Asky into Applications. In **Settings › About**, **Check for Updates** downloads any newer release even when automatic updates are off. Once Asky verifies the SHA-256 checksum and developer signature, choose **Restart and Update**.

1. **Launch**: Open Asky from the menu bar or press `⌥Space`, type an app name, and press `Return`.
2. **Permissions**: Grant Accessibility (auto-paste, window management) and Screen Recording (capture) as needed in **Settings › System Permissions**.
3. **Shortcuts**: In **Settings › Shortcuts**, select one or more categories and search by name, alias, or key combination. Expand a group to edit aliases and configurable shortcuts. Shortcuts with defaults always show **↺**, which becomes available after a change. To remove an optional binding, hover and click **×** or press Delete while recording.
4. **AI (optional)**: Connect a signed-in local CLI or model provider in **Settings › Intelligence › Model Configuration**.

In Settings, use **More** to disable or re-enable a snippet, quicklink, or quick action while keeping its content and shortcuts. Click the arrow beside a system action or plugin command to edit its options inline.

In **Settings › File Search › Local Index**, click **Rebuild Index** to track progress. Click **Cancel Rebuild** to keep using the previous index. The row shows the last successful rebuild time. Scroll down to see index statistics and choose whether to index network and external drives, retain entries for disconnected volumes, or stop indexing when disk space runs low.

**App shortcuts** are searchable by app name in **Settings › Shortcuts**. In **Launcher › Application**, add an app from another location, assign an alias or shortcut, and choose **Toggle Visibility** or **Always Show**. Asky can restore minimized windows with Accessibility access and requests a reopen when there are no windows or no access.

In **Settings › Window Management**, set screen margins and window gaps separately. Shortcuts default to **Custom**. Select Rectangle / Magnet or Spectacle to apply a preset. Asky asks before replacing shortcuts. Editing or clearing a tiling shortcut switches back to **Custom**. Selecting **Custom** keeps your current bindings.

In the room editor in Settings or `wm`, choose **Add** to search by app name or window title, or add all open windows at once. Pick a position on the 3 × 3 grid or right-click for thirds, sixths, and other layouts. Drag W, H, X, or Y horizontally, or hold `⌥` and drag the field, to preview changes in 1% steps. Press `Esc` during a drag to undo it. In `wm`, find rooms by app name or alias and press `⇧⌘C` to copy a link to the selected room or tiling command. In **Settings › Window Management**, use each room’s **More** menu to restore, edit, duplicate, disable, enable, or delete it. Repeat a half-screen or corner shortcut to cycle through ½, ⅔, and ⅓, or search for sixths, quarter columns, and centered ¾. Spectacle uses `⌃⌥C` for Center to keep `⌥⌘C` available for Copy Path.

**Spaces** commands switch Spaces or drag the focused window to an adjacent desktop. Allow Accessibility access and enable the left and right Space shortcuts in Mission Control. SIP stays on. In **Settings › Window Management**, expand **Move Window to Next Space** to turn off automatic creation at the end (on by default). To add a desktop before the first Space, create it in Mission Control and drag it to the far left.

**Drag to snap** is on by default when window tiling is enabled and Asky has Accessibility access. To turn it off, go to **Settings › Window Management › Snap windows when dragged to screen edges**. Drag another app’s window to an edge and release when the preview appears. Press `Esc` to cancel. Drag a tiled window away from the edge to restore its original size.

- Use the sides for left and right halves, or the sides near the corners for top and bottom halves. Corners give you quarters. The top center maximizes the window.
- The bottom edge selects the left, middle, or right third. Slide from either outer third into the middle along the edge to take two thirds on that side.
- Between displays, pause at the shared edge for 220 ms to see the preview.

### Shortcuts & Commands

New installations bind only `⌥Space` globally to open the launcher. In **Settings › Shortcuts**, click **Apply** to set the shortcuts below for Clipboard History, AI Chat, Notepad and Window Search, plus `⌃⇧Space` for Voice Input. Asky asks before replacing existing bindings. The banner closes when you apply the preset. If you change or clear any shortcut manually, it stays in place until you leave the page and won’t appear again. Upgrades preserve your shortcuts, and disabled features stay off.

| Feature | Shortcuts and aliases |
| --- | --- |
| Quick Search | `⌥Space` open, `app` apps, `file` files, `menu` menu commands |
| Quick Preview & actions | `⌘Y` preview selected item, `⌘K` or right-click a result for available actions, open the Asky menu by right-clicking the search bar logo or clicking the two lines at the top left of AI chat or Notepad |
| Clipboard history | `⌃⇧C` or `cb` |
| AI chat | `⌃⇧A` open, `⌘↵` steer, `⌃⇧↑` / `⌃⇧↓` adjust reasoning effort |
| Notepad | `⌥N` or `note` open, `nc` create, `ns` search |
| Snippets | `sn` search, `snc` create, `snm` manage |
| Quicklinks | `ql` search, `qlc` create |
| Screenshots | `cap` region/window (`C` with loupe to pick color), `capl` scrolling, `capf` full screen, `capo` OCR, `capp` pin (scroll/pinch zoom, `⌥`+scroll opacity), `capcb` Pin from Clipboard, `capa` ask AI |
| Calendar & Contacts | `cal` agenda, `cals` search, `caln` create; `contact` search, `newcontact` create |
| Windows | `⌃⇧W` or `sw` search windows, `wm` tiling and Window Rooms |
| System & Browsers | `sa` actions, `ss` settings; `bm` bookmarks, `st` tabs, `hy` history |
| Math, colors & web | `calc` calculation history, `co` pick color, `coh` color history, `> pwd` terminal command, `go Swift` web search |

<details><summary><b>URL Scheme (<code>asky://</code>)</b></summary>

Press `⇧⌘C` in the launcher or choose **Copy Deep Link** from **More** for Apple Shortcuts or `open` in Terminal. The optional `q` parameter accepts up to 512 characters. External links cannot submit arbitrary terminal commands or quit Asky, and parameterized commands and system actions require consent on first use.

| Link | Action |
| --- | --- |
| `asky://search?q=swift` | Search the launcher |
| `asky://clipboard?q=hello` | Search clipboard history |
| `asky://windows?q=Xcode` | Find open windows |
| `asky://note/<UUID>` | Open a note |
| `asky://chat?prompt=Hello&new=1` | Start a new chat with an unsent draft |
| `asky://settings/<tab>` | Open a [settings tab](Packages/KulaCore/Sources/Router/AskyURLRoute.swift) (e.g. `iCloudSync`, `mcp`) |
| `asky://color-picker` | Pick a screen color |
| `asky://command/files?q=PDF` / `asky://command/go?q=Swift` | Search files or the web |
| `asky://quicklink/<UUID>?q=Asky` | Open a Quicklink with a query |
| `asky://snippet/<id>` | Expand a snippet |
| `asky://quick-action/<id>` | Run a Quick Action on selected text |
| `asky://contact/<id>` | Find a contact |
| `asky://window-command/left-half` / `asky://window-room/<UUID>` | Tile a window or restore a Window Room |
| `asky://system-action/lock-screen` / `asky://system-setting/trackpad` | Run a system action or open a system setting |
| `asky://shortcut/<name>` | Run an Apple shortcut by name |
| `asky://plugin/<plugin-id>/<command>?q=swift` | Run an enabled plugin command |

</details>

### Development & Project Structure

Build with **Xcode (Swift 6.2+)** and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (the default Debug build requires the project's Developer ID certificate):

```sh
brew install xcodegen && xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

Core verification commands (see [`docs/development.md`](docs/development.md#english) for offscreen regression suites, stress tests, first-presentation diagnostics, and release packaging):

```sh
./scripts/check.sh        # repo rules, code health, diff review, MCPBridge build, KulaCore tests
./scripts/check.sh --app  # also builds signed Debug app and runs localization + core offscreen regressions
```

| Directory | Responsibility |
| --- | --- |
| [`App/`](App/) | SwiftUI and AppKit interface and interactions |
| [`Packages/KulaCore/`](Packages/KulaCore/) | Search, storage, AI, and system integrations |
| [`MCPBridge/`](MCPBridge/) | Local `asky-mcp` bridge |
| [`PluginSupport/`](PluginSupport/) | Compatibility scripts for API v1 JavaScript plugins |
| [`examples/plugins/`](examples/plugins/) | API v4 UI and API v2 native plugin examples |
| [`docs/films/pulse/`](docs/films/pulse/) | Product film animation, original score, and rendering guide |

Usage counts, shared images, and update percentages use [DINish Bold 4.007](https://github.com/playbeing/dinish/releases/tag/v4.007) ([SIL OFL 1.1](App/Resources/ThirdParty/DINish/OFL.txt)).

[User guide](https://asky.work/docs) · [Development and releases](docs/development.md#english) · [Contributing](CONTRIBUTING.md#english) · [MIT License](LICENSE) · [中文](#中文) · [Back to top ↑](#top)
