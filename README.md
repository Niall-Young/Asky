<a id="top"></a>

<div align="center">

<img src="docs/assets/icon.png" alt="Asky" width="128" height="128" />

# Asky

搜索、剪贴板与 AI，一个快捷键呼出。<br />
Search, clipboard, and AI in one native macOS launcher.

[![macOS](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](project.yml)
[![Swift](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)](Packages/KulaCore/Package.swift)
[![MCP](https://img.shields.io/badge/MCP-Bridge-6A1B9A)](MCPBridge/)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/Niall-Young/Asky?display_name=tag&color=6A1B9A)](https://github.com/Niall-Young/Asky/releases)

[🌐 官网 / Website](https://asky.work/) · [📦 下载 / Download](https://github.com/Niall-Young/Asky/releases) · [🧩 插件文档 / Plugins](docs/plugins.md) · [📖 开发文档 / Docs](docs/development.md) · [💬 Issues](https://github.com/Niall-Young/Asky/issues)

**[中文](#中文) · [English](#english)**

<img src="docs/assets/launcher.png" alt="Asky 快速搜索" width="800" />

</div>

---

<a id="中文"></a>
## 中文

Asky 是使用 SwiftUI 与 AppKit 构建的 macOS 原生效率入口。搜索、剪贴板历史与本地文件索引完全在本地运行，离线可用；AI 助手按需唤起，零 Node.js 依赖。

[核心功能](#核心功能) · [插件与生态](#插件与生态) · [安装与配置](#安装与配置) · [常用快捷键](#常用快捷键) · [开发与构建](#开发与构建)

### 核心功能

- **快速搜索与 Quicklinks**：统一检索应用、本地文件、已授权的联系人、macOS 系统设置、应用窗口与前台菜单栏命令，支持拼音匹配、分类过滤、文件夹浏览、网页搜索、终端命令，以及带 `{query}`、`{clipboard}` 和时间占位符的自定义 Quicklinks。展开空态按置顶、常用推荐与最近文件组织动态列表（存在挂起确认请求时顶部自动呈现轻量「待处理」入口，无待办时不占位），可在「更多（`⌘K`）」中置顶条目或重置排序权重；多版本同名文件综合修改时间与近期使用频次排序，新版本自动接力旧版本。文件搜索默认列出最近使用或最近修改的项目，选中即可在右侧预览；索引遵循 `.gitignore` 等忽略规则，并支持自定义通配符。
- **剪贴板历史与快速预览**：记录文本、图片与文件，支持图片 OCR 检索、内容类型筛选、自动粘贴与拖拽。有可粘贴的目标时，可在「更多」中将图片粘贴为 PNG 或 TIFF。选中图片、视频、PDF、DOCX、RTF、Markdown 或源码文件，按 `⌘Y` 即可快速预览。
- **计算、换算与取色**：在同一输入框完成数学计算、单位、汇率与时区换算（如 `12+1`、`1美元 in 日元`、`UTC 8 in Tokyo`），并保留本机历史供搜索；也可拾取屏幕颜色，按 HEX、RGB、RGBA、HSL 或 HSLA 格式显示和复制。
- **原生 AI 助手**：支持本机 AI 命令行工具（Codex、Claude Code、Cursor、OpenCode 2）与兼容 OpenAI 的模型服务，内置免 Key 联网检索和本地 Markdown 记忆（支持跨语种召回与记忆健康状态诊断）。可拖入截图、PDF 等附件并支持 OCR，也能在快速预览与记事本中按行号引用片段、通过「链接应用」附带来源应用角标与窗口语义上下文；回复支持原生矢量 Mermaid 图表与宽表横向滚动、修改类工具改动对比、非抢焦内联结构化审批卡，以及生成期追问排队与 `⌘↵` 即时转向。助手回复菜单支持「保存为技能」与「移交编程助手」，并全面联动日历、提醒事项、备忘录、通讯录、地图、短信草稿、文本片段、浏览器书签与标签页、Quicklinks、窗口场景、系统动作、系统设置、计算换算及剪贴板历史。
- **快速操作**：选中文字后按全局快捷键或搜索操作名，执行修正语法、改写、翻译、总结或自定义提示词，可选择预览确认后置入或自动替换。
- 在**设置 › 高级 › 使用情况**查看启动器呼出次数、AI 提问次数和活跃天数。热力图每次展示 20 周，颜色越深表示当天使用次数越多。悬停在方格上可查看当天的总数、启动器呼出次数和 AI 提问次数。点击右上角的分享按钮即可复制、保存或分享当前统计图片。
- **原生体验与隐私**：SwiftUI 与 AppKit 原生构建，适配系统外观、减少动态效果与 macOS 26+ 液态玻璃，支持 8 种界面语言与配置备份。数据不会上传到作者服务器，API Key 存于系统钥匙串（详见[隐私政策](PRIVACY.md)）。

#### 内置工具

新安装时，记事本、窗口管理、系统动作和系统设置默认关闭。可在「设置 › 功能」中开启记事本和窗口管理，在「设置 › 启动器」中开启系统动作和系统设置。记事本和系统动作的菜单栏图标需分别开启。

- **[文本片段](docs/snippets.md)**：居中等宽的双栏编辑器，左侧编辑富文本，右侧填写属性并勾选是否启用。支持分类搜索、标签多选筛选、动态占位符和全局关键词展开
- **[记事本](docs/notepad.md)** 用 `⌥N` 呼出浮窗，边写边看 Markdown 排版。行首输入 1 至 6 个 `#` 再按空格，标题字号随级别逐级减小。
  - 代码块自动高亮语法。点击左上角的 `Auto` 可搜索并选择语言，右上角按钮可单独复制代码。
  - 底部工具栏分为文字格式、插入内容和列表三组。展开右侧菜单可选择无序、有序或任务列表，点击复选框即可勾选任务。列表自动续行和缩进。可从中间一组插入图片，也可直接拖入图片或粘贴截图。
  - 按 `⌘P` 搜索标题或正文。蓝点标记当前笔记，其他笔记显示上次打开或编辑时间。用上下键选择笔记，也可置顶或删除。按 `⇧⌘K` 搜索操作，可创建副本、复制笔记链接或将内容添加到 AI 对话草稿。内容自动保存在本机
  - 可在「设置 › 功能 › 记事本」开启专属菜单栏图标（点击直接切换浮窗，右键可快速新建或搜索笔记）；启动器中的「搜索笔记」（`ns`）会进入双栏二级页，左侧按置顶与时间分组展示笔记，右侧实时渲染 Markdown 预览与元信息
- **日历** 仅显示和搜索今天及以后的日程。今天已结束的日程显示为灰色，下一项会显示开始时间和倒计时。滚动或使用方向键可加载更多日程。可按关键词搜索，也可同时筛选多个日历；主动提醒卡片的「创建日程」也直接复用启动器新建日程表单。启动器失焦或快捷键收起后会保留当前搜索和未提交表单状态（可在「设置 › 通用 › 自动返回首页」配置立即 / 1 分钟 / 5 分钟 / 10 分钟 / 永不，默认 5 分钟），按 `Esc`、取消或提交完成后立即重置。在「设置 › 功能 › 日历」授予完全访问权限，启用开关与「数据来源」同步
- **窗口管理**：分屏、快捷键预设与多窗口场景
- **系统动作**可控制音量、外观与媒体播放，支持单独配置快捷键与确认选项。在「设置 › 启动器 › 系统动作」开启「显示菜单栏图标」后，下方会出现「菜单栏开关项」，可选择开关并调整顺序。点击菜单栏图标即可打开原生液态玻璃开关浮层。
- **屏幕取色**：按所选格式复制色值，保留最近 200 种颜色
- **截图**：支持区域与智能窗口吸附截图、多显示器冻结选区、像素放大镜（按 `C` 复制色值）、滚动截长图、全屏截图、贴图置顶、OCR 取字、可拖拽预览浮窗（支持 PNG / JPEG / HEIC），以及与 AI 对话的双向联动（选区/预览卡「问 Asky」与对话 `+` 号菜单「链接 {应用名}」静默直截上一活跃窗口）；在「设置 › 功能 › 截图」统一配置导出格式、保存位置、浮窗与各命令快捷键
  - 将截图保存为文件时，默认存到「下载」文件夹。点击「保存位置」右侧的「更多操作」可更换目录、在访达中打开目录或恢复默认位置。
  - 在选区工具栏点击「滚动截长图」图标，或直接用 `capl` 框选区域，即可实时拼接长图。支持手动滚动与「自动滚动」，自动识别固定顶栏/底栏与侧边滚动条，并在侧边浮窗实时预览，完成后可直接复制、保存、贴图或进入标注编辑。
  - 预览浮窗默认显示在左下角，可选屏幕四角或关闭。把截图拖入其他应用或 Asky 对话后，浮窗会在对方接收时自动关闭。取消拖放则保留浮窗，按原设置计时。
  - 用 `capo` 截图取字，或从选区、预览卡、贴图或编辑器打开「提取文字」。在左侧点选或框选文字块，也可在右侧划选文字，按 `⌘C` 复制选中内容。点「复制全部」可复制整张截图的文字。在已启用「美化」时切换到「提取文字」会保留左侧美化预览，两者之间可无缝切换。
  - 在选区直接画形状、尾部渐细的直箭头、笔迹（`B`）和荧光线，也可添加文字、步骤序号、马赛克、模糊、聚光灯和放大镜。选中标注后可拖移或缩放。圆角矩形可选预设圆角，也可拖动左上角内侧的圆点微调。主工具栏支持撤销（`⌘Z`）、重做（`⇧⌘Z`）和贴图置顶（`P`）。
  - 按 `T` 后点击输入文字，或拖出文本框。文字会自动换行，按 `Shift + Return` 手动换行，按 `Return` 确认。双击文字可重新编辑，拖动四角可调整文本框大小。
  - 从选区、预览卡或贴图进入「编辑标注」或「美化」可继续调整原图上的标注和背景，并在工具栏直接开关美化（从选区进入美化时，关闭美化会带动画返回原选区并保留标注与参数）。下次打开「美化」会沿用上次的样式，普通截图默认不启用美化。重新编辑已美化的预览卡或贴图时，会保留原来的样式。
  - 贴图默认带有品牌色边框。将指针移到贴图上，可直接复制或保存图片。点击右侧独立的「更多」按钮，菜单会从按钮处展开并覆盖工具栏。小贴图的工具栏会浮在图外。点右上角的 × 关闭当前贴图，或在「更多」中选择「关闭全部贴图」。
  - 在「更多」中点击或悬停在「透明度」或「缩放比例」上，即可从侧边子菜单选择预设值。缩放选回 100% 可恢复原始大小。右键菜单也提供全部操作。
  - 从贴图打开「编辑标注」「美化」或「提取文字」时，原贴图会暂时隐藏；在工具栏直接关闭刚进入的「美化」或「提取文字」（以及关闭编辑器）会带动画回到原贴图位置。在编辑器里再次按 `P` 置顶，会用编辑后的图片替换原贴图。
  - 可选 25 套渐变、纯色、亮暗网格、6 张内置图片、10 款艺术壁纸、当前桌面壁纸和本机已有的 macOS 系统壁纸。在「自定义」中可一次导入多张 PNG、JPEG、HEIC、WebP 或 TIFF 图片，保存在本机。
  - 调整位置、内边距、圆角、阴影和背景柔焦。画布可自动适配或选用 16:9、4:3、1:1、3:2、4:5、9:16，按原图像素向外扩展。复制、保存和「问 Asky」使用合成图。可编辑状态仅随编辑窗口、预览卡和贴图保留。
- **浏览器搜索**：搜索 Chrome、Safari、Dia 与 ego(lite) 的标签页、书签和浏览历史

全新安装默认开启以上功能；升级会保留原有开关、关键词、快捷键和数据，未安装或已停用的功能可在各自设置页开启。

#### 浏览器搜索设置

在「设置 › 数据来源」开启「Chrome 标签与书签」，再到「设置 › 功能 › 浏览器搜索」选择浏览器（默认只选中 Chrome）。点浏览器名称，分别开启书签、标签页或历史记录搜索。

全新安装时，三项搜索默认关闭。打开开关时，Asky 会检查已有权限，缺少权限时自动弹出授权窗口。授权成功后开关才会打开，取消或拒绝则保持关闭。

开启「历史记录搜索」后，输入 `hy` 并按空格，在本机只读搜索最近 90 天的网页。Asky 不保存浏览记录，也不将其用于主搜索、链接补全或提供给 AI、MCP 和插件。

浏览器搜索结果显示网页标题，无标题时显示域名。将鼠标悬停在标题或快速链接名称上即可查看完整地址。

四款浏览器均通过 macOS 自动化读取标签页，无需安装扩展。开启标签页搜索前，请先打开对应浏览器。Safari 和 Dia 还需分别确认无痕浏览提示。详见[浏览器搜索设置](docs/plugins.md#浏览器搜索)。

AI 和 MCP 的浏览器工具仅访问 Chrome；停用浏览器搜索后，普通链接与 Quicklinks 仍可打开。

### 插件与生态

Asky 的官方功能随应用提供，需要更多功能时可以[开发自己的插件](docs/plugins.md)，或在 **设置 › 插件** 点击列表首行的「添加」，安装本地文件夹或公开 GitHub 仓库中的插件。GitHub 安装优先使用 Release ZIP 并校验 SHA-256，支持更新与回退。

#### AI 能力：技能与命令行工具

在 **设置 › AI 能力** 中配置即可让 AI 使用本机已有的能力，无需编写插件：

- **技能（Skill）**：默认扫描 `~/.agents/skills`、`~/.codex/skills` 和 `~/.claude/skills`，也可添加其他目录。对话只加载技能名称与用途，需要时再通过 `skill_read` 读取完整 `SKILL.md`
- **命令行工具（CLI）**：从本机已安装的工具中选择或输入命令名（如 `lark-cli`、`orca`、`gh`），AI 按参数数组直接运行，不经过 shell。每个命令可设置为每次确认、明确要求时运行或始终直接运行

这两类能力默认仅对 Asky 自己的 AI 开放，也可在 **设置 › MCP › Asky MCP** 中按实例单独开启。

#### 外部 MCP 服务

在 **设置 › MCP › 添加 MCP 服务** 中填写本地命令与参数（stdio），或输入远程地址（Streamable HTTP 或 SSE）。也可点击 **添加** 左侧的 **编辑 JSON**，在弹窗中粘贴 `mcpServers` 配置，一次添加多个本地或远程服务。

服务列表显示名称和当前状态（如已启用、未启用、需授权或连接失败）。点击服务后，可用 **启用** 开关控制连接，或点击 **配置** 在弹窗中修改表单或编辑 JSON。要删除服务，点击详情页右上角的垃圾桶并确认。

添加需要 OAuth 的远程服务后，Asky 会自动进入该服务详情并打开浏览器。详情页的 **授权登录** 行显示授权状态，点击可登录、取消正在进行的授权、重新授权或退出授权。

支持动态注册的服务（如 Figma、Cloudflare）无需填写客户端信息。其他服务可在 **编辑 JSON** 中配置 `oauth.clientId` 与 `scopes`。OAuth 令牌保存在钥匙串中，不会显示在 JSON 编辑器里。

启用的服务会在启动时自动连接。点击服务可查看各工具的权限，勾选或取消勾选即可启用或停用工具。点击「工具」右侧的刷新按钮可重新连接服务并更新列表。

启用的工具超过 24 个时，Asky 会按需检索和加载。只有 Asky 内置 AI 能调用这些工具。

仅添加可信服务。本地命令会以当前用户身份运行。请将密钥放在环境变量或请求头中，避免写入参数和 URL。环境变量值和请求头值保存在钥匙串中，JSON 编辑器会显示明文。配置备份不包含外部 MCP 服务。

#### Asky MCP

在 **设置 › MCP › Asky MCP** 中开启服务，点击「连接应用」。在 **常用应用** 中一键连接 Claude Code、Claude Desktop、Cursor、Codex 或 OpenCode，Asky 会把配置合并到对应的配置文件中。也可以切换到 **自定义应用**，为其他支持 MCP 的应用创建独立凭据，默认只读。

关闭弹窗前，按 **JSON / 字段 / TOML** 复制所需配置。预览会遮住部分凭据，复制时会包含完整值。要调整「允许写操作」、重新生成凭据、断开连接或复制示例提示词，请点已连接应用右侧的 **更多操作 › 查看详情**。

外部 Agent 通过本地 `asky-mcp` 桥接服务使用 MCP `tools` 与 `resources` 查询和操控 Asky。`tools/list` 采用渐进式暴露，默认仅下发 `asky_discover_tools` 与 `asky_call_tool` 两个元工具以节省客户端上下文（同时兼容直接 `tools/call` 调用已授权工具）。可按以下 5 组管理权限：

- **Asky 内容与效率**：记事本（列出/读取/创建/更新/追加/删除）、文本片段、快速链接、窗口管理与多窗口场景、系统动作
- **Asky 操控与状态**：启动器统一搜索、界面与 `asky://` 路由打开、运行状态、设置快照与计算换算
- **个人敏感数据（默认关闭，按实例显式开启）**：个人记忆、剪贴板历史、对话历史与打开 AI 对话
- **扩展、联网与命令行**：已安装插件工具、Skills、联网搜索、地图路线与已授权命令行工具
- **Apple 与系统原生**：日历、提醒事项、备忘录、通讯录、信息、Chrome 与快捷指令

外部 MCP 发起的所有写入操作始终走 Asky 原生确认弹窗；同时提供按能力授权过滤的只读 MCP Resources（如 `asky://status`、`asky://settings`、`asky://notepad`、`asky://snippets`、`asky://quicklinks`、`asky://conversations`、`asky://memory/index`）。

#### 开发自定义插件

使用 [API v4](docs/plugin-ui.md) 编写本地工具：简单工具只需提供 JSON，交互式工具可用 TypeScript 和 TSX 组合组件，由 Asky 统一渲染原生界面、设置与快捷键。开发需要 Node.js，用户运行插件时无需安装；原生可执行插件继续使用 [API v2](docs/plugins.md)。

- [常用符号](examples/plugins/symbols/symbols.json)：静态列表实现搜索与复制
- [海盐工作室](examples/plugins/studio/src/index.tsx)：展示列表、网格、详情、两种表单布局与全部 17 种输入字段
- [本地收藏](examples/plugins/bookmarks/src/index.tsx)：双栏表单与实时预览
- [计数器](examples/plugins/counter/src/index.tsx)：无界面命令与菜单栏按钮
- [text-tools](examples/plugins/text-tools/asky-plugin.json) 与 [native-echo](examples/plugins/native-echo/asky-plugin.json)：启动器功能插件与最小 Swift 插件示例

### 安装与配置

需要 **macOS 14+（Sonoma）** 与 **Apple Silicon**。

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

也可从 [Releases](https://github.com/Niall-Young/Asky/releases) 下载并打开 DMG，将 `Asky.app` 拖到「应用程序」文件夹图标上。应用内置自动更新，安装前会校验 SHA-256 与开发者签名，可在「设置 › 关于 › 软件更新」中管理。

首次启动后常驻菜单栏，按需完成以下配置：

1. **打开入口**：通过菜单栏图标或全局快捷键唤起快速搜索、剪贴板历史与 AI 助手
2. **系统权限**：自动粘贴、窗口搜索、应用菜单搜索与窗口分屏需要辅助功能权限；文件索引需覆盖「桌面、文稿、下载」时授予完全磁盘访问权限。语音输入需要麦克风和语音识别权限。可在「设置 › 系统权限」或日历、联系人、文件搜索、窗口管理等功能的设置页查看和管理授权
3. **快捷键**：在「设置 › 快捷键」录制组合键或双击修饰键（`⌃` / `⌥` / `⇧` / `⌘`），冲突时会提示并保留原绑定
4. **AI 模型（可选）**：在「设置 › 智能 › 模型配置」中，点击「已配置供应商」首行的「添加」来配置兼容 OpenAI 的 API 服务，或在「本机 AI」中连接 Codex、Claude Code、Cursor 或 OpenCode 2。未配置模型也可使用全部本地功能

本机 AI 沿用对应命令行工具的账号与计费方式，请先在工具中完成登录或配置；模型请求可能发往远程服务，详见[隐私说明](PRIVACY.md)。

在「设置 › 高级 › 备份」中可将 12 类内容导出为一个 JSON 文件，导入时可预览并选择合并或覆盖；剪贴板历史、计算与换算历史、对话与记忆、已安装的插件、本机 AI 连接、授权和钥匙串密钥仅保留在本机。

在「设置 › 通用 › iCloud 同步」中可按需开启基于 CloudKit（`CKSyncEngine`）的记录级增量双向同步，支持记事本与本地配图（并发冲突自动保留冲突副本）、文本片段、AI 长期记忆与人设（覆盖前自动归档至 `.previous/`，绝不上传 `.previous/`）以及跨设备白名单通用偏好与无密钥模型端点；终端工作目录、本地索引路径、窗口位置、系统权限、剪贴板历史与钥匙串 API 密钥仅留在本机，未具备 CloudKit 签名权限的本地构建会自动静默停留在纯本地模式。

使用 iCloud 云盘同步时，点击同步状态右侧的「更多操作」（⋮），可选择「打开目录」或「立即同步」。

### 常用快捷键

`⌃` Control · `⌥` Option · `⇧` Shift · `⌘` Command

| 功能 | 触发方式 / 快捷键 |
| --- | --- |
| 快速搜索 | `⌥Space`（可自定义）呼出，`Return` 执行；无本地匹配时默认选中「询问 AI」，按 `↓` 选择搜索指令 |
| 剪贴板历史 | `⌃⇧C` 或 `cb` 后按空格；`Return` 粘贴，`⌥Return` 粘贴并保持开启，`⌘Return` 仅复制 |
| AI 对话 | `⌃⇧A` 打开；在启动器输入 `@` 关联能力，或直接输入 `@snippets 问题` 等带标签提问；在二级页面按 `⇧⌘↵` 可携带当前上下文跳入对话 |
| 语音输入 | 按住 `⌃⇧ Space` 说话，松开发送给 AI。轻按开始，再按发送。对话窗未聚焦时，屏幕底部显示实时字幕，停顿后自动发送。点输入框声纹按钮可追加语音，再点一次保留草稿。按 `Esc` 取消 |
| 阅读 AI 回复 | 新回复的文字在气泡内逐步显示，链接和来源标记会完整出现。分成多条时，上一条写完才出现下一条。重新打开对话时，历史回复直接完整显示 |
| 复制 AI 回复 | 同一轮回复可以跨气泡拖选，再按 `⌘C` 复制。点击回复正文后按 `⌘A` 可全选。多气泡回复也可在任一正文气泡的「更多」或右键菜单中选择「复制整轮回复」 |
| 快速操作 | 选中文字后按操作的全局快捷键，或在启动器搜索操作名；`Return` 置入，`⌘C` 复制，`⌘R` 重试，`⌘D` 查看改动 |
| 快速预览 | 选中文件或剪贴板项按 `⌘Y`；`⌃⌘F` 全屏，`⌘K` 打开「更多」（含 `⌘S` 另存为、`⌘O` 打开、`⇧⌘C` 复制全部文本） |
| 搜索窗口 | `⌃⇧W` 或 `sw` 后按空格；`⇧←` / `⇧→` 跨屏移动 |
| 搜索联系人 | 输入 `contact` 后按空格，首次进入时按提示授权。可按姓名、昵称、单位、拼音、电话或邮箱搜索。系统指定的「我的名片」在浏览时置顶，搜索时仅在匹配后置顶。右侧名片显示所有电话、邮箱，以及通讯录中保存的 Telegram 等社交账号、网址、地址和生日等信息。`Return` 打开通讯录，`⌘K` 可编辑、新建、确认删除、复制姓名或深层链接，也可逐项复制、指定号码拨号，或选择收件人发邮件、发信息或进行 FaceTime 通话 |
| 新建联系人 | 输入 `newcontact`，或在联系人搜索页按 `⌘N`。填写姓、名、昵称或公司中的至少一项。用各组顶部的按钮添加电话或邮箱，点输入框右侧的垃圾桶图标移除该行。点右下角「完成」或按 `⌘Return` 保存到 macOS 通讯录，点左下角「退出」或按 `Esc` 放弃填写 |
| 管理联系人 | 输入 `contacts` 打开「设置 → 联系人」，可在此请求通讯录授权或打开系统设置管理权限，也可启用或停用联系人功能、设置三条指令的关键词和快捷键 |
| 搜索应用菜单 | `menu` 后按空格，按菜单路径分组浏览 |
| 打开链接 | 输入 `link example.com` 后按回车，用系统默认浏览器打开网址 |
| 快速链接 | 在「设置 → 快速链接」中分别设置搜索和创建快速链接的触发词与快捷键。输入 `ql` 后按空格搜索已保存的链接，可按标签筛选、在右侧预览或按 `⌘K` 选择编辑。在 Launcher 输入 `@quicklinks` 加上问题，按回车将问题和快速链接标签带入 AI 对话 |
| 创建与管理快速链接 | 输入 `qlc` 后按回车新建，填写链接或路径和名称，可选图标和一个分类标签。在「打开方式」中搜索并指定应用，或选「默认」跟随系统设置。所选图标以白色显示在紫色渐变背景上。点击链接框右下角的按钮或按 `⌘P` 插入占位符。按 `⌘↵` 保存或 `Esc` 取消。在设置中悬停于链接行，打开右侧「更多操作」可编辑、创建副本、复制原始链接、复制深层链接或删除 |
| 文本片段 | `sn` 后按空格搜索，`snc` 新建，`snm` 管理；列表中 `⌘N` 新建、`⌘E` 编辑、`⌘↵` 保存、`⌘K` 更多操作、`⌘P` 按标签筛选 |
| 记事本 | `⌥N` 或 `note` 打开，`nc` 新建，`ns` 搜索。窗内 `⌘N` 新建、`⌘P` 浏览笔记、`⇧⌘K` 搜索操作、`⌘W` 隐藏 |
| 日历 | 用 `cal` 查看日程，`cals` 搜索，`caln` 新建。按 `⌘P` 筛选日历，按 `Return` 打开系统日历。按 `⌘K` 可新建日程、复制详情，或编辑和删除可写日历中的日程。删除前需确认，重复日程只改动选中的这一次。表单中按 `⌘Return` 保存或 `Esc` 取消 |
| 窗口管理 | `wm` 后按空格（或全局快捷键）浏览分屏与多窗口场景 |
| 系统动作 | `sa` 后按空格（或全局快捷键）浏览开关与正在播放；支持内联音量，如 `设置音量 50` |
| 系统设置 | `ss` 后按空格浏览，或直接搜索系统设置项 |
| 分类检索 / 文件夹浏览 | `app ` / `file ` / `ql ` / `sc `；选中文件夹按 `Tab` |
| 网页搜索 / 终端命令 | `go 关键词`、`gh 关键词` / `> pwd` |
| 计算与换算 | `math 12+1`、`unit 2 km to m`、`fx 10 USD`、`calc` |
| 屏幕取色 | `co` 后回车取色，`coh` 查看历史，`coh ff9317` 搜索 |
| 截图 | `cap` 区域/窗口截图，`capl` 滚动截长图，`capf` 全屏截图，`capo` 截图取字，`capp` 贴图；对话输入框 `+` 号支持「链接 {应用名}」直截上一活跃窗口 |
| 浏览器搜索 | `bm` 后按空格搜索书签，`st` 后按空格搜索已打开的标签页，`hy` 后按空格搜索浏览历史。选中一条历史记录后按 `⌘C` 复制链接 |
| 切屏 | `prev` / `next` 后回车 |
| 通用 | `⌘,` 打开设置；`⌘K` 展开「更多」操作；`⌘P` 筛选内容类型；`Esc` 逐级返回或隐藏面板 |

> 指令词与全局快捷键可在各自的设置页修改，在「设置 › 快捷键 › 指令与快捷键」中可重置或清除。多个命令可共用一个指令词，例如把应用与文件搜索都设为 `s`，输入 `s report` 后选择搜索方式。剪贴板 `cb`、文本片段 `sn` / `snc` / `snm`、记事本 `note` / `nc` / `ns`、窗口管理 `wm` / `sw`、系统动作 `sa`、系统设置 `ss` 可在对应设置页同一行配置；搜索应用菜单 `menu` 在「设置 › 启动器 › 搜索指令」中配置。终端快捷键只打开输入框，不会自动执行命令。

更多示例见[使用指南](https://asky.work/docs)。

<details>
<summary><b>URL Scheme（<code>asky://</code>）</b></summary>

可通过终端 `open`、Apple 快捷指令或外部链接直接唤起 Asky：

| 链接 | 行为 |
| --- | --- |
| `asky://search` / `asky://search?q=swift` | 打开快速搜索并可选预填查询词（禁止终端前缀 `>`） |
| `asky://clipboard` / `asky://clipboard?q=hello` | 打开剪贴板历史并可选预填搜索词 |
| `asky://windows` / `asky://windows?q=Xcode` | 打开窗口搜索并可选预填搜索词 |
| `asky://note/<UUID>` | 在本机打开对应笔记（需启用记事本） |
| `asky://chat` / `asky://chat?prompt=你好&new=1` | 打开 AI 对话并预填输入框（`new=1` 开启新对话，不自动发送） |
| `asky://settings/<tab>` | 跳转到[设置页](Packages/KulaCore/Sources/Router/AskyURLRoute.swift)，如 `iCloudSync`、`apps`、`quicklinks`、`calculator`、`quickActions`、`sources`、`mcp`、`usage`、`backup`；旧链接 `dataAndMCP` 仍可打开数据来源 |
| `asky://color-picker` | 启动屏幕取色 |
| `asky://command/files?q=PDF` / `asky://command/go?q=Swift` | 进入文件搜索或内置网站指令并预填搜索词 |
| `asky://contact/<id>` | 在 Asky 中定位本机通讯录中的指定联系人。需要通讯录权限，链接只包含联系人标识符 |
| `asky://window-command/left-half` / `asky://window-room/<UUID>` | 将窗口移到左半屏或恢复窗口场景 |
| `asky://system-action/lock-screen` | 执行已启用的系统动作 |
| `asky://system-setting/trackpad` | 打开已启用的 macOS 系统设置面板 |
| `asky://quicklink/<UUID>?q=Asky` / `asky://quick-action/<ID>` | 打开快速链接或对选中文本运行快速操作 |
| `asky://snippet/<ID>` / `asky://shortcut/<名称>` | 展开文本片段或运行 Apple 快捷指令 |
| `asky://plugin/<插件 ID>/<指令名>?q=swift` | 调用已启用且配置完成的插件指令，保留插件自身的确认流程 |

在启动器中选中指令按 `⇧⌘C` 可复制深层链接，修改触发词后链接仍然有效；Apple 快捷指令按名称匹配，改名后需重新复制。

带输入的指令可用 `q` 传入最多 512 个字符，复制的链接会包含已输入的参数，分享前请检查内容。外部链接不能直接运行终端命令、退出 Asky 或自动发送聊天消息。新指令链接携带参数或会操作其他应用、系统时，Asky 会先询问；选择「始终允许」后可在「设置 › 通用 › 已允许的深层链接」撤销，授权不随配置备份。

</details>

### 开发与构建

需要 **Xcode（Swift 6.2+）** 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）：

```sh
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

**Asky Debug** 使用独立的应用标识 `app.kulahere.KulaHere.Debug`，点击它发出的 AI 回复通知会回到 Debug 版。首次使用时，可能需要为 Debug 版单独授权通知和钥匙串访问。

仅在 Debug 版中，点击菜单栏的 Asky 图标，选择[「预览欢迎引导」](docs/development.md#欢迎引导预览)。点击右上角的关闭按钮可随时退出引导，已更改的设置会保留。

Debug 和 Release 均使用 Developer ID Application 签名，Release 分发前会完成公证。打包 DMG 时，请按[发布打包指南](docs/development.md#发布打包)安装 Python 依赖。`./scripts/open-debug.sh --verify` 只核对签名；未签名或临时签名的测试构建请使用独立的 DerivedData 目录。

运行仓库规则检查（E1–E35）、代码健康棘轮与单元测试（加 `--app` 同时构建 Debug 应用并验证签名；若网络拉取依赖失败，可在 `xcodebuild` 后加 `-skipPackageUpdates`）：

```sh
./scripts/check.sh
python3 App/Tests/check-localization.py
python3 scripts/run-agent-eval.py --self-test
python3 scripts/verify-release.py --dry-run
```

完成 Debug 构建后，运行 `scripts/run-stress.sh --tier quick --suite all` 可压测剪贴板、启动器搜索、AI 对话与表情、文件索引、存储、截图、插件及多窗口内存与空闲唤醒。使用 `--suite p0` 可只跑前三项。报告保存在 `build/stress-reports/`。全量测试、预算和基线对比见[压测指南](App/Tests/Stress/README.md)。

Debug 构建后可用 `python3 App/Tests/run-launcher-window-regression.py --command-artwork` 离屏检查图标，`--forms` 检查表单，`--calendar` 检查日程筛选、操作菜单和深浅色日程列表，`--pop-to-root` 检查失焦状态保留与自动返回首页，`--snippets --commands-only` 检查片段指令，`--window-snap` 检查窗口拖动、吸附与脱离。

| 目录 | 职责 |
| --- | --- |
| `App/` | SwiftUI / AppKit 界面与交互 |
| `Packages/KulaCore/` | 核心逻辑、原生 Agent 与统一系统访问层 `ToolService` |
| `MCPBridge/` | 原生 MCP 桥接服务 |
| `PluginSupport/` | 旧版 JavaScript 插件（API v1）兼容脚本 |
| `examples/plugins/` | API v4 界面插件与 API v2 原生插件示例 |
| [`docs/films/pulse/`](docs/films/pulse/README.md) | Asky 宣传片的动画、原创配乐与渲染说明 |

延伸阅读：[开发与发布指南](docs/development.md) · [插件开发与使用指南](docs/plugins.md) · [贡献指南](CONTRIBUTING.md)

### 参与贡献与许可证

欢迎提交 Issue 和 Pull Request（提交前请阅读[贡献指南](CONTRIBUTING.md)）。本项目采用 [MIT 许可证](LICENSE)，第三方依赖遵循各自的许可证。

[English](#english) · [返回顶部 ↑](#top)

---

<a id="english"></a>
## English

Asky is a native macOS launcher built with SwiftUI and AppKit. Search, clipboard history, and local file indexing run entirely on-device and work offline; the AI assistant starts only when you need it, with zero Node.js dependency.

[Features](#features) · [Plugins](#plugins) · [Install](#installation-and-setup) · [Shortcuts](#shortcuts) · [Development](#development)

### Features

- **Quick Search & Quicklinks**: Search apps, local files, contacts (with permission), macOS System Settings panes, open windows, and frontmost app menu commands — with Chinese Pinyin matching, category filters, folder browsing, web search, terminal commands, and custom Quicklinks supporting `{query}`, `{clipboard}`, and date/time placeholders. The expanded empty state organizes pinned items, frecency-ranked suggestions, and recent files (showing a compact **Pending** section at the top only when approval requests await action), with Pin/Unpin and Reset Ranking actions in **More (`⌘K`)**; multi-version files rank by modification recency and short-horizon frecency so newly saved revisions supersede stale older ones. File Search opens with recently used or recently modified items, with a preview pane for the selection; indexing respects `.gitignore` and supports custom glob patterns.
- **Clipboard History & Quick Preview**: Track plain text, images, and files with on-device OCR search, content type filters, auto-paste, and drag-out. When a paste target is available, open **More** to paste an image as PNG or TIFF. Press `⌘Y` to preview images, videos, PDFs, DOCX, RTF, Markdown, or source files.
- **Calculations, Conversions & Color Picker**: Do math, unit, currency, and time-zone conversions in the same input bar (e.g. `12+1`, `1 USD in JPY`, `UTC 8 in Tokyo`), with searchable local history; or pick a screen color and display or copy it as HEX, RGB, RGBA, HSL, or HSLA.
- **Native AI Assistant**: Connect locally installed AI command-line tools (Codex, Claude Code, Cursor, OpenCode 2) or OpenAI-compatible model services, with keyless web research and local Markdown memory (with cross-lingual recall and maintenance health diagnostics) built in. Attach screenshots, PDFs, and more (with OCR), quote line ranges directly from Quick Preview or Notepad, or use **Link App** to capture the previous window with a source app badge and accessibility outline. Replies render native vector Mermaid diagrams, scrollable wide tables, modification diffs, non-activating structured inline approval cards, and queued follow-ups with `⌘↵` live steering. Reply menus support **Save as Skill** and **Hand off to Coding Agent**, and built-in tools integrate with Calendar, Reminders, Notes, Contacts, Maps, Messages drafts, Snippets, browser bookmarks and tabs, Quicklinks, Window Rooms, System Actions, Asky Settings, Calculator/Conversions, and Clipboard History.
- **Quick Actions**: Select text and press a global shortcut or search for an action to fix grammar, rewrite, translate, summarize, or run a custom prompt — preview before inserting, or replace automatically.
- Open **Settings › Advanced › Usage** to see Launcher opens, AI prompts, and active days. Darker squares in the 20-week heatmap indicate higher daily totals. Hover over a square to see the day's total, Launcher opens, and AI prompts. Use the share button at the top right to copy, save, or share the current view as an image.
- **Native Experience & Privacy**: Built with SwiftUI and AppKit, adapting to system appearance, Reduce Motion, and macOS 26+ Liquid Glass, with 8 interface languages and JSON config backups. User data never goes to author servers, and API keys stay in Keychain (see [Privacy Policy](PRIVACY.md)).

#### Built-in tools

New installations start with four tools turned off. Enable Notepad and Window Management under **Settings › Features**, and System Actions and System Settings under **Settings › Launcher**. The menu bar icons for Notepad and System Actions each have a separate switch and are off by default.

- **[Snippets](docs/snippets.md)**: edit rich text on the left and set properties or enable the snippet on the right in a centered layout with equal columns. Includes category search, multi-select tag filtering, dynamic placeholders, and global keyword expansion
- **[Notepad](docs/notepad.md)** opens with `⌥N` and renders Markdown as you type in a floating window. Start a line with one to six `#` characters followed by a space. Each heading level has a distinct size, with H1 the largest.
  - Code blocks highlight syntax automatically. Click `Auto` in the top left to search for and select a language, or the copy button in the top right to copy just the code.
  - The bottom toolbar groups tools for formatting text, inserting content, and creating lists. Open the menu on the right for bulleted, numbered, or task lists. Click a checkbox to mark a task complete. Lists continue and indent automatically. Use the middle group to insert an image, drag it into a note, or paste a screenshot.
  - Press `⌘P` to search by title or content. A blue dot marks the current note. Other notes show when you last opened or edited them. Use the arrow keys to select a note, or pin or delete it from the list. Press `⇧⌘K` to search actions such as duplicating a note, copying its link, or adding its contents to an AI chat draft. Notes autosave locally.
  - Enable an optional dedicated Notepad menu bar icon in **Settings › Features › Notepad** (click to toggle the panel, right-click for quick actions). **Search Notes** (`ns`) opens a split Launcher view with pinned/date-grouped notes on the left and a live Markdown preview with metadata on the right.
- **Calendar** shows and searches events from today onward. Events that ended today appear dimmed. The next event shows its start time and a countdown. Scroll or use the arrow keys to load more events. Search by keyword and filter by one or more calendars; proactive reminder cards also reuse the Launcher event creation form. Dismissing the Launcher by blurring or toggling retains your active search or in-progress form until the **Settings › General › Pop to root search** timeout (Immediately / 1 min / 5 min / 10 min / Never; defaults to 5 minutes), while Escape, Cancel, or submission resets immediately. Grant full access in **Settings › Features › Calendar**. Its switch is shared with **Data Sources**
- **Window Management**: tiling, shortcut presets, and multi-window scenes
- **System Actions** let you control volume, appearance, and media playback, each with its own shortcut and confirmation options. Turn on **Show menu bar icon** in **Settings › Launcher › System Actions**. Use **Menu Bar Switches** directly below it to choose and reorder switches. Click the menu bar icon to open the native Liquid Glass popover.
- **Pick Screen Color**: copy colors in your preferred format and keep the last 200 distinct colors
- **Screenshot**: multi-display frozen area and smart window capture with a live pixel loupe (press `C` to copy color), scrolling long screenshots, full-screen capture, floating pin windows, OCR text extraction, draggable preview cards (PNG / JPEG / HEIC), and two-way AI chat integration (**Ask Asky** actions plus **Link {App}** in the chat `+` menu to silently capture the previous active app window); configure export format, folder, overlay, and shortcuts in **Settings › Features › Screenshot**
  - When you save a screenshot to disk, it goes to Downloads by default. Use **More Actions** next to **Save Location** to change the folder, open it in Finder, or restore the default.
  - Click **Scrolling Screenshot** in the selection toolbar or use `capl` to select a region and stitch a tall screenshot live. Scroll manually or toggle **Auto-Scroll**, with automatic sticky header/footer and scrollbar handling plus a live side preview; finish directly to copy, save, pin, or edit.
  - Previews appear at the bottom left by default. Choose any screen corner or turn previews off. When another app or Asky chat accepts a drop, the preview closes automatically. Canceling a drag keeps the preview and resumes its usual timer.
  - Use `capo` or open **Extract Text** from a selection, preview card, pin, or editor. Click a text block or drag over the image on the left, or select text on the right. Press `⌘C` to copy the selection or choose **Copy All** for the entire screenshot. Opening **Extract Text** while **Beautify** is active keeps the beautified preview on the left, and you can switch seamlessly between both panels.
  - Draw shapes, straight arrows with tapered tails, pen strokes (`B`), and highlights directly on the selection. Add text, step numbers, pixelation, blur, spotlights, or magnifiers. Select an annotation to move or resize it. For rounded rectangles, choose a radius preset or drag the dot inside the top-left corner. The main toolbar includes Undo (`⌘Z`), Redo (`⇧⌘Z`), and Pin (`P`).
  - Press `T`, then click to type or drag to draw a text box. Text wraps automatically. Press `Shift + Return` for a new line and `Return` to finish. Double-click text to edit it or drag a corner to resize the box.
  - Open **Edit annotations** or **Beautify** from the selection, a preview card, or a pin to keep editing the original screenshot and toggle Beautify directly from the toolbar (turning Beautify off after entering from a selection animates back to the original selection while preserving annotations and settings). Beautify remembers your last style and stays off for ordinary captures. Reopening a beautified preview or pin preserves its own style.
  - Pinned screenshots have a brand-colored border. Hover over a pin to copy or save the image. Click the separate **More** button on the right to expand the menu over the toolbar. The toolbar floats outside small pins. Click × in the top-right corner to close the current pin, or choose **Close All Pins** under **More**.
  - Under **More**, click or hover over **Opacity** or **Zoom** to choose a preset from a submenu that opens alongside it. Choose **100%** under **Zoom** to restore the original size. Right-click a pin for the full list of actions.
  - Opening **Edit annotations**, **Beautify**, or **Extract Text** from a pin hides that pin until you close the editor. Turning off **Beautify** or **Extract Text** from the toolbar after entering that mode (or closing the editor) animates back to the pin’s original position, unless you press `P` in the editor to replace it with the edited image.
  - Choose from 25 gradients, solid colors, light and dark grids, six built-in images, ten artistic wallpapers, your current desktop, and macOS wallpapers available on your Mac. Under **Custom**, import multiple PNG, JPEG, HEIC, WebP, or TIFF images at once and keep them locally.
  - Adjust position, padding, corner radius, shadow, and background blur. The canvas expands around the original pixels using Auto, 16:9, 4:3, 1:1, 3:2, 4:5, or 9:16. Copy, Save, and **Ask Asky** use a flattened image. Editable layers stay with the editor, preview card, and pin.
- **Browser Search**: find tabs, bookmarks, and browsing history in Chrome, Safari, Dia, and ego(lite)

These features are on for new installations. Upgrades preserve previous switches, keywords, shortcuts, and data; removed or previously uninstalled features stay off until enabled in their settings.

#### Browser Search setup

Enable **Settings › Data Sources › Chrome tabs and bookmarks**, then choose browsers in **Settings › Features › Browser Search** (only Chrome is selected by default). Click a browser’s name to turn on bookmark, tab, or history search independently.

All three switches start off on a fresh install. When you turn one on, Asky checks for existing access and prompts for any missing permission. The switch turns on only after access is granted. Cancelling or denying access leaves it off.

With **History search** enabled, type `hy` and press Space to search the last 90 days locally with read-only access. Asky never saves visits, includes them in root search or link suggestions, or shares them with AI, MCP, or plugins.

Browser results show the page title or, for untitled pages, the domain. Hover over a title or Quicklink name to see the full address.

All four browsers use macOS Automation for tab search. No browser extension is required. Open the browser before turning on tab search. Safari and Dia each require a separate confirmation about private tabs. See [Browser Search settings](docs/plugins.md#浏览器搜索).

AI and MCP browser tools still access Chrome only. Regular links and Quicklinks keep working when Browser Search is off.

### Plugins

Asky’s official features ship with the app. To add more, [build your own plugin](docs/plugins.md) or click the **Add** row at the top of the list in **Settings › Plugins** to install from a local folder or public GitHub repository. GitHub installs prefer release ZIPs, verify the SHA-256 checksum when available, and support updates and rollback.

#### AI Capabilities: Skills and Command-Line Tools

Configure **Settings › AI Capabilities** to let the AI use what’s already on your Mac without writing a plugin:

- **Skills**: scans `~/.agents/skills`, `~/.codex/skills`, and `~/.claude/skills` by default; add other folders as needed. Chats only include each skill’s name and purpose, and the AI reads the full `SKILL.md` with `skill_read` when needed.
- **Command-line tools**: choose an installed tool or enter a command name such as `lark-cli`, `orca`, or `gh`. The AI runs them directly with an argument list, without a shell; each command can ask every time, run when explicitly asked, or always run.

Both are available to Asky’s own AI by default and can also be explicitly enabled per instance in **Settings › MCP › Asky MCP**.

#### External MCP Servers

In **Settings › MCP › Add MCP Server**, enter a local command and arguments (stdio) or a remote URL (Streamable HTTP or SSE). To add multiple local or remote servers at once, select **Edit JSON** to the left of **Add** and paste a `mcpServers` configuration into the dialog.

The list shows each server’s name and current status (such as On, Off, Authorization required, or Connection failed). Select a server to turn it on or off with **Enable**. Choose **Configure** to edit the form or JSON in a dialog. To remove the server, click the trash icon in the top-right corner and confirm.

When you add a remote server that requires OAuth, Asky opens its details and launches your browser for sign-in. The **Sign in** row shows the authorization status. Select it to sign in, cancel a pending request, renew access, or sign out.

Servers that support dynamic registration (such as Figma and Cloudflare) need no client details. For other servers, configure `oauth.clientId` and `scopes` in **Edit JSON**. OAuth tokens stay in Keychain and never appear in the JSON editor.

Enabled servers connect at startup. Select a server to review each tool’s permissions and use the checkboxes to enable or disable individual tools. Use the refresh button next to **Tools** to reconnect to the server and update the list.

When more than 24 tools are enabled, Asky searches for and loads them on demand. Only Asky’s built-in AI can use these tools.

Only add servers you trust. Local commands run as your user. Put secrets in environment variables or request headers and keep them out of arguments and URLs. Asky stores environment and header values in Keychain and shows them in plain text in the JSON editor. Configuration backups exclude external MCP servers.

#### Asky MCP

Enable the server in **Settings › MCP › Asky MCP** and click **Connect App**. Under **Popular Apps**, connect Claude Code, Claude Desktop, Cursor, Codex, or OpenCode in one click. Asky merges the settings into the app’s configuration file. For other MCP clients, choose **Custom App** to create a separate credential with read-only access by default.

Before closing the dialog, copy the configuration as **JSON** or **TOML**, or copy individual values under **Fields**. The preview masks part of the credential. Copying includes the full value. Choose **More Actions › View Details** beside a connected app to toggle **Allow Writes**, regenerate credentials, disconnect, or copy example prompts.

External agents use MCP `tools` and `resources` through the local `asky-mcp` stdio bridge. `tools/list` uses progressive disclosure, exposing only `asky_discover_tools` and `asky_call_tool` to keep client context compact (while remaining compatible with direct `tools/call` invocations of authorized tools). You can manage access in five groups:

- **Asky Content & Productivity**: Notepad (list/read/create/update/append/delete), Snippets, Quicklinks, Window Management & Rooms, System Actions
- **Asky Control & Status**: Unified launcher search, surface & `asky://` route navigation, runtime status, settings snapshot, calculator/conversions
- **Sensitive Personal Data (off by default, opt-in per instance)**: Personal Memory, Clipboard History, Conversations & AI Chat
- **Extensions, Web & CLI**: Installed plugin tools, Skills, Web Search & Page Reader, Maps & Routes, Authorized CLI tools
- **Apple & Native Apps**: Calendar, Reminders, Apple Notes, Contacts, Messages, Chrome, Shortcuts

Every external MCP write always requires Asky’s native confirmation dialog. Authorized read-only MCP Resources (`asky://status`, `asky://settings`, `asky://notepad`, `asky://snippets`, `asky://quicklinks`, `asky://conversations`, `asky://memory/index`) follow the same per-instance capability toggles.

#### Building Custom Plugins

With [API v4](docs/plugin-ui.md), simple tools need only JSON, while interactive tools compose components in TypeScript and TSX; Asky renders native views, settings, and shortcuts. Development requires Node.js, while running a plugin does not. Native executable plugins continue to use [API v2](docs/plugins.md).

- [Symbols](examples/plugins/symbols/symbols.json): a static list for search and copy
- [Sea Salt Studio](examples/plugins/studio/src/index.tsx): lists, grids, detail views, both form layouts, and all 17 input types
- [Local Bookmarks](examples/plugins/bookmarks/src/index.tsx): two-column form and live preview
- [Counter](examples/plugins/counter/src/index.tsx): headless commands and a menu bar button
- [text-tools](examples/plugins/text-tools/asky-plugin.json) and [native-echo](examples/plugins/native-echo/asky-plugin.json): launcher-only function plugin and minimal Swift plugin

### Installation and Setup

Requires **macOS 14+ (Sonoma)** and **Apple Silicon**.

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

Or download the DMG from [Releases](https://github.com/Niall-Young/Asky/releases), open it, and drag `Asky.app` onto the Applications folder icon. In-app automatic updates verify SHA-256 checksums and developer signatures, and can be managed in **Settings › About › Software Update**.

Once launched, Asky lives in the menu bar. Set up what you need:

1. **Open Surfaces**: Launch Quick Search, Clipboard History, and AI Assistant from the menu bar or global shortcuts.
2. **System Permissions**: Auto-paste, window search, app menu search, and window tiling require Accessibility access; Full Disk Access lets the local file index include Desktop, Documents, and Downloads. Voice input requires Microphone and Speech Recognition access. Review and manage access in **Settings › System Permissions** or on individual settings pages such as Calendar, Contacts, File Search, and Window Management.
3. **Shortcuts**: Record key combinations or modifier double-taps (`⌃` / `⌥` / `⇧` / `⌘`) in **Settings › Shortcuts**. Conflicts are flagged and the previous binding is kept.
4. **AI model (optional)**: In **Settings › Intelligence › Model Configuration**, click **Add** at the top of **Configured Providers** to set up an OpenAI-compatible API service, or connect Codex, Claude Code, Cursor, or OpenCode 2 under **Local AI**. All local features work without a model.

Local AI uses each command-line tool’s account and billing settings; sign in or configure the tool first. Requests may reach remote services — see the [privacy policy](PRIVACY.md).

In **Settings › Advanced › Backup**, export 12 categories to a single JSON file, then preview and merge or replace categories on import. Clipboard history, calculation and conversion history, chats and memories, installed plugins, Local AI connections, permissions, and Keychain secrets stay on the Mac.

In **Settings › General › iCloud Sync**, opt in to CloudKit (`CKSyncEngine`) record-level incremental sync across Notepad & local images (with zero-data-loss conflict copies), Snippets, AI long-term memory & persona (`SOUL.md`, `MEMORY.md`, and topic files, archiving overwritten local versions to `.previous/` while excluding `.previous/` from upload), and strictly whitelisted general preferences & secret-free model provider endpoints. Machine-local paths, window frames, system permissions, clipboard history, and Keychain API keys stay on the Mac, and unsigned or unentitled builds degrade silently to local-only mode.

When syncing via iCloud Drive, choose **Open Folder** or **Sync Now** from **More Actions** (⋮) next to the sync status.

### Shortcuts

`⌃` Control · `⌥` Option · `⇧` Shift · `⌘` Command

| Feature | Trigger / Shortcut |
| --- | --- |
| Quick Search | Press `⌥Space` (customizable) to open and `Return` to run; with no local matches Asky selects Ask AI, and `↓` picks a search command |
| Clipboard History | `⌃⇧C` or type `cb` then Space; `Return` paste, `⌥Return` paste & stay open, `⌘Return` copy |
| AI Conversation | `⌃⇧A` opens chat; type `@` in the launcher to attach capabilities, or `@snippets prompt` directly; press `⇧⌘↵` on secondary pages to jump into chat with the current context |
| Voice input | Hold `⌃⇧ Space` to speak and release to send to AI, or tap once to start and again to send. Outside chat, live captions appear at the bottom of the screen and a pause sends the message. In chat, click the waveform to dictate and click again to keep the draft. Press `Esc` to cancel. |
| Read an AI reply | Text appears progressively inside each bubble. Links and source badges appear in full. When a reply spans several bubbles, each one finishes before the next appears. Reopened conversations show past replies in full. |
| Copy an AI reply | Drag across bubbles in the same reply and press `⌘C` to copy. Click the reply text and press `⌘A` to select it all. For replies split across bubbles, choose **Copy Full Reply** from any reply bubble’s More menu or context menu. |
| Quick Actions | Press an action’s global shortcut over selected text, or search for it; `Return` inserts, `⌘C` copies, `⌘R` retries, `⌘D` toggles changes |
| Quick Preview | Press `⌘Y` on a supported file or clipboard item; `⌃⌘F` toggles fullscreen, `⌘K` opens More (`⌘S` save copy, `⌘O` open, `⇧⌘C` copy all text) |
| Search Windows | Press `⌃⇧W` or type `sw` then Space; `⇧←` / `⇧→` move across displays |
| Search Contacts | Type `contact` then Space and grant access when prompted. Search by name, nickname, organization, Pinyin, phone number, or email. The contact marked “My Card” in macOS appears first when browsing or when it matches your search. The card on the right shows all numbers and emails, plus social accounts such as Telegram, websites, addresses, and birthdays saved in Contacts. Press `Return` to open Contacts. Use `⌘K` to edit, create, confirm deletion, copy a name, field, or deep link, or choose a recipient for a call, email, message, or FaceTime call. |
| Create Contact | Type `newcontact` or press `⌘N` in Search Contacts. Enter at least a first name, last name, nickname, or company. Use the button at the top of each group to add a phone number or email address. Click the trash icon beside an input to remove that row. Click Done at the bottom right or press `⌘Return` to save to macOS Contacts. Click Quit at the bottom left or press `Esc` to discard the draft. |
| Manage Contacts | Type `contacts` to open Settings → Contacts. Request access to Contacts or open System Settings to manage access. You can also enable or disable the feature and customize keywords and shortcuts for all three commands. |
| Search App Menus | Type `menu` then Space to browse commands grouped by menu path |
| Open Link | Type `link example.com` and press Return to open the URL in your default browser |
| Quicklinks | Set separate keywords and shortcuts for Search and Create in Settings → Quicklinks. Type `ql` then Space to search saved links, filter by tag and preview the selection on the right. Choose Edit from `⌘K`. In the Launcher, type `@quicklinks` followed by a question and press Return to open a chat with the question and the Quicklinks tag |
| Create and manage Quicklinks | Type `qlc` then Return to name a link or path. Optionally choose an icon and one tag. In Open With, search for a specific app or choose Default to follow the system setting. Your icon appears in white on a purple gradient. In the link field, click the placeholder button at the bottom right or press `⌘P` to insert a placeholder. Press `⌘↵` to save or `Esc` to cancel. In Settings, hover over a link and open More Actions on the right to edit, duplicate, copy the original link, copy its deep link or delete it |
| Snippets | `sn` then Space to search, `snc` to create, `snm` to manage; in the list `⌘N` create, `⌘E` edit, `⌘↵` save, `⌘K` more actions, `⌘P` filter by tag |
| Notepad | `⌥N` or `note` to open, `nc` to create, `ns` to search. Inside the panel `⌘N` new note, `⌘P` browse notes, `⇧⌘K` search actions, `⌘W` hide |
| Calendar | Use `cal` to browse, `cals` to search and `caln` to create. Press `⌘P` to filter calendars or `Return` to open Calendar. Press `⌘K` to create an event or copy its details. For writable calendars, the menu also offers Edit and Delete. Deletion requires confirmation. Edits and deletions affect only the selected occurrence. In the form, press `⌘Return` to save or `Esc` to cancel |
| Window Management | Type `wm` then Space (or use its global shortcut) for tiling and Window Rooms |
| System Actions | Type `sa` then Space (or use its global shortcut) for enabled actions and Now Playing; inline volume works, e.g. `Set Volume 50` |
| System Settings | Type `ss` then Space to browse, or search for a macOS settings pane directly |
| Category Filters / Folder Browsing | `app ` / `file ` / `ql ` / `sc `; press `Tab` on a selected folder |
| Web Search / Terminal Command | `go keyword`, `gh keyword` / `> pwd` |
| Calculator / Units / Currency | `math 12+1`, `unit 2 km to m`, `fx 10 USD`, `calc` |
| Pick Screen Color | Type `co` then Return to pick, `coh` for history, `coh ff9317` to search |
| Screenshot | `cap` for area/window capture, `capl` for scrolling capture, `capf` for full screen, `capo` for OCR, `capp` to pin; use **Link {App}** in the AI chat `+` menu to capture the previous active window |
| Browser Search | `bm` then Space for bookmarks, `st` then Space for open tabs, `hy` then Space for history. Press `⌘C` to copy the selected history entry’s URL |
| Switch displays | `prev` / `next`, then `Return` |
| General | `⌘,` opens Settings; `⌘K` opens More; `⌘P` filters by type; `Esc` steps back or hides the panel |

> Edit keywords and global shortcuts on each feature’s settings page; reset or clear them in **Settings › Shortcuts › Commands and Shortcuts**. Commands can share a keyword — set both Apps and File Search to `s`, then type `s report` and choose how to search. Configure `cb`, `sn` / `snc` / `snm`, `note` / `nc` / `ns`, `wm` / `sw`, `sa`, and `ss` in the same row on their settings pages, and `menu` in **Settings › Launcher › Search Commands**. Terminal shortcuts only open the input field without running a command.

See the [user guide](https://asky.work/docs) (Chinese) for more examples.

<details>
<summary><b>URL Scheme (<code>asky://</code>)</b></summary>

Invoke Asky from `open`, Apple Shortcuts, or external links:

| URL | Behavior |
| --- | --- |
| `asky://search` / `asky://search?q=swift` | Open Quick Search with an optional query (terminal prefix `>` is blocked) |
| `asky://clipboard` / `asky://clipboard?q=hello` | Open Clipboard History with an optional search term |
| `asky://windows` / `asky://windows?q=Xcode` | Open Window Search with an optional search term |
| `asky://note/<UUID>` | Open the matching local note with Notepad enabled |
| `asky://chat` / `asky://chat?prompt=hello&new=1` | Open AI Chat with a prefilled prompt (`new=1` starts a new chat; never auto-sends) |
| `asky://settings/<tab>` | Open a [settings page](Packages/KulaCore/Sources/Router/AskyURLRoute.swift), e.g. `iCloudSync`, `apps`, `quicklinks`, `calculator`, `quickActions`, `sources`, `mcp`, `usage`, or `backup`; `dataAndMCP` still opens Data Sources |
| `asky://color-picker` | Launch the screen color picker |
| `asky://command/files?q=PDF` / `asky://command/go?q=Swift` | Prefill file search or a built-in website command |
| `asky://contact/<id>` | Show a specific local contact in Asky. Requires Contacts access. The link contains only the contact identifier. |
| `asky://window-command/left-half` / `asky://window-room/<UUID>` | Tile a window or restore a window room |
| `asky://system-action/lock-screen` | Run an enabled system action |
| `asky://system-setting/trackpad` | Open an enabled macOS System Settings pane |
| `asky://quicklink/<UUID>?q=Asky` / `asky://quick-action/<ID>` | Open a quicklink or run a quick action on selected text |
| `asky://snippet/<ID>` / `asky://shortcut/<name>` | Expand a snippet or run an Apple Shortcut |
| `asky://plugin/<plugin ID>/<command name>?q=swift` | Invoke a configured, enabled plugin command with its usual approval checks |

Select a command in the launcher and press `⇧⌘C` to copy its deep link; the link stays valid if you change its trigger keyword. Apple Shortcuts match by name, so copy a new link after renaming one.

Commands with input accept up to 512 characters in `q`, and copied links include typed arguments. Links cannot directly run terminal commands, quit Asky, or send chat messages automatically. Asky asks before running new command links that carry input or act outside the app; **Always Allow** can be revoked in **Settings → General → Allowed Deep Links**, and grants are excluded from config backups.

</details>

### Development

Requires **Xcode (Swift 6.2+)** and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`):

```sh
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

**Asky Debug** uses its own bundle ID (`app.kulahere.KulaHere.Debug`) so clicking an AI reply notification from Debug opens the Debug app. You may need to authorize notifications and Keychain access separately for Debug on first use.

In Debug only, click the Asky menu bar icon and choose [Preview Welcome Tour](docs/development.md#welcome-tour-preview). Use the close button in the top-right corner to exit the tour at any time. Asky keeps any settings you changed.

Both Debug and Release use Developer ID Application signing; releases are notarized before distribution. To build a DMG, install the Python dependencies in the [release packaging guide](docs/development.md#release-packaging). `./scripts/open-debug.sh --verify` checks the signature without launching. Use a separate DerivedData directory for unsigned or ad-hoc test builds.

Run repository rule checks (E1–E35), strict code-health ratchets, and unit tests (pass `--app` to also build the Debug app and verify its signature; add `-skipPackageUpdates` to `xcodebuild` if package resolution fails):

```sh
./scripts/check.sh
python3 App/Tests/check-localization.py
python3 scripts/run-agent-eval.py --self-test
python3 scripts/verify-release.py --dry-run
```

After building Debug, run `scripts/run-stress.sh --tier quick --suite all` to benchmark clipboard, launcher search, AI chat and emoji, file indexing, storage, screenshots, plugins and multi-window memory and wakeups. Use `--suite p0` for the first three. Reports go to `build/stress-reports/`. See the [benchmark guide](App/Tests/Stress/README.md) for full runs, budgets and baseline comparisons.

After a Debug build, use `python3 App/Tests/run-launcher-window-regression.py --command-artwork` to check icons offscreen. The flag `--forms` checks forms, `--calendar` checks calendar filters, actions and schedule views in light and dark modes, `--pop-to-root` checks blur state retention and pop-to-root timeouts, `--snippets --commands-only` checks snippet commands, and `--window-snap` checks window dragging, snapping, and release.

| Directory | Responsibility |
| --- | --- |
| `App/` | SwiftUI / AppKit interface and interactions |
| `Packages/KulaCore/` | Core logic, native Agent, and `ToolService` system boundary |
| `MCPBridge/` | Native MCP bridge |
| `PluginSupport/` | Legacy JavaScript plugin (API v1) compatibility runner |
| `examples/plugins/` | API v4 UI plugins and API v2 native plugin examples |
| [`docs/films/pulse/`](docs/films/pulse/README.md#english) | Animation, original score and rendering instructions for the Asky film |

Further reading: [Development & Release Guide](docs/development.md) · [Plugin Guide](docs/plugins.md) · [Contributing](CONTRIBUTING.md)

### Contributing & License

Issues and pull requests are welcome — please read [CONTRIBUTING.md](CONTRIBUTING.md) first. Released under the [MIT License](LICENSE); third-party dependencies retain their respective licenses.

[中文](#中文) · [Back to top ↑](#top)
