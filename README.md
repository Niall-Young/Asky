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

Asky 是使用 SwiftUI 与 AppKit 构建的 macOS 原生效率入口。搜索与剪贴板历史完全在本地运行，离线可用；AI 助手按需唤起，零 Node.js 依赖。

[核心功能](#核心功能) · [插件与生态](#插件与生态) · [安装与配置](#安装与配置) · [常用快捷键](#常用快捷键) · [开发与构建](#开发与构建)

### 核心功能

- **快速搜索与 Quicklinks**：统一检索应用、本地文件、macOS 系统设置面板、应用窗口与前台菜单栏命令；支持中文拼音匹配、分类过滤、文件夹浏览、网页搜索、终端命令，以及带 `{query}` / `{clipboard}` / 时间占位符的自定义 Quicklinks。
  - 打开文件搜索即可看到最近使用的项目。如果没有使用记录，则显示最近修改的项目。搜索文件和浏览文件夹时，右侧会预览所选项目并显示文件信息。
  - 本地文件索引默认遵循仓库中的 `.gitignore`、`.ignore` 与 `.git/info/exclude`（可按需关闭），并可在「设置 › 文件搜索 › 忽略规则」中添加目录名、完整路径或 `*.tmp`、`**/[Cc]ache/**` 等通配符规则。
  - 应用、书签、标签页、快速链接和快捷指令使用全宽列表。应用按最近启动优先排列，启用浏览器搜索和对应数据来源后，书签按添加时间倒序排列，标签页显示当前打开的网页。
- **剪贴板历史与快速预览**：记录纯文本、图片与文件，支持本地图片 OCR 检索、按内容类型筛选、自动粘贴与拖拽。色值在列表中显示为色块，选中后可在右侧色卡查看原始写法。识别到目标应用时，粘贴按钮会显示它的图标和名称。选中图片、视频、PDF、DOCX、RTF、Markdown 或源码文件后按 `⌃Space` 即可快速预览。
- **计算、换算与取色** 在同一输入框内完成数学计算、单位、汇率和时区换算，还可以拾取颜色并搜索取色历史。在「设置 › 屏幕取色」中选择显示和复制格式，默认使用 HEX，也可选 RGB、RGBA、HSL 或 HSLA。
  - 复制数学计算、单位换算或汇率换算的结果或完整算式后，Asky 会将记录保存在本机。输入 `calc` 后按空格，可按算式、数值、单位或币种搜索。清空搜索词即可查看全部记录，右侧会显示选中记录的结果和详情。输入 `math`、`unit` 或 `fx` 后按空格，可分别查看对应的历史。
  - 在「设置 › 计算与换算」中可一键清空历史，或将保留时间设为 1 天、7 天、30 天、90 天。默认不限时间，始终最多保留 200 条。此设置独立于剪贴板和 AI 对话历史。
  - 在启动器主搜索栏输入 `12+1`，卡片左侧显示算式，右侧显示结果 `13`。计算和换算都默认选中结果卡片。按回车复制结果，按 ↓ 可选择下方的「询问 AI」或网页搜索指令。
  - 输入 `1美元` 或 `UTC 8`，只显示一个默认换算目标。用 `1美元 in 日元` 或 `UTC 8 in Tokyo` 指定其他目标。
- **Swift 原生 AI 助手**：支持本机 AI 命令行工具、兼容 OpenAI 的模型服务、免 Key 联网检索与本地 Markdown 记忆。可将截图、PDF 等文件拖入或粘贴到对话输入框作为附件，扫描件支持 OCR。支持网页链接预览卡、AI 生成文件卡片、原生交互表单，以及日历、提醒事项、备忘录、通讯录、地图、短信草稿等系统能力集成；同时与文本片段、浏览器搜索提供的书签、标签页与打开网页功能、快速链接、窗口管理与场景、系统动作、Asky 设置与计算换算及可选开启的剪贴板历史双向联动（可在「设置 › 数据来源」按需开关），支持在输入框用 `@` 关联能力标签并返回一键复制或打开网页的结果卡片。
  - **回复通知** 默认关闭。在「设置 › 智能体」打开「AI 回复完成时通知我」并允许 macOS 通知。切到其他窗口后，回复完成时只显示「AI 已完成回复」。点击通知可回到对应回复。
- **Asky 的伙伴** 点击 AI 聊天窗口顶部的头像，选中伙伴后点击「确认选择」即可切换。头像在浅色模式下用白底，深色模式下与聊天窗口同色。生成回复时，头像右上角会亮起小灯泡。
  - **快速切换** 在「设置 › 智能体 › 个性化」中点击「配置」左边的头像，选中伙伴后点击「确定」。每行显示四个头像，超过三行可上下滚动。
  - **添加** 在「配置」或聊天头像弹窗中点击「添加伙伴」，导入透明背景的静态 PNG（不超过 5 MB，宽高各 128–2048 像素）。拖动图片调整位置，用「−」「+」或直接输入百分比缩放。最小可缩至 25%，留白保持透明。点击「完成」将裁剪后的头像保存到本机。在「配置」中点击「保存」即可应用选中的头像。
  - **删除** 仅「配置」中的自定义伙伴显示减号。点击减号立即删除，无需再次确认。删除正在使用的头像后，会恢复为默认头像「宇航员」。
- **快速操作** 在「设置 › 智能 › 快速操作」添加自定义提示词、别名和全局快捷键。选中文字后，从启动器或快捷键执行修正语法、改写、翻译、总结或自定义操作。预览文字出现后，按一次回车即可置入。如果还在生成，Asky 会等结果完整后再替换选区。也可设置为自动替换。总结始终只提供预览和复制。
- **设置搜索** 侧栏常驻液态玻璃胶囊搜索框，按 `⌘F` 搜索全部设置。支持页内搜索的页面在关闭按钮左侧显示放大镜，点击即可展开同款搜索框。空框失焦时自动收起，有搜索词时保留筛选，按 `Esc` 清空并收起。弹出菜单中的搜索栏保持无边框。
- **外观** 设置和双栏表单使用 macOS 小号原生开关。启动器的单列表单使用复选框。开启时，开关会使用你在「设置 › 通用」选择的品牌色。自己发送的聊天气泡也使用该颜色。复选框和模型配置中的单选按钮采用中性色描边。多数设置页在顶部居中显示图标、标题和功能说明。「通用」直接显示启动设置。「快捷键」的分段控件随列表一起滚动，在顶部渐隐。设置侧栏采用系统磨砂玻璃，底部柔光跟随品牌色。滚动时，列表项在标题和搜索框后方逐渐模糊淡出。设置和 AI 对话的文字按钮采用中性色圆角矩形。聊天头像下方的「Asky」名牌采用液态玻璃胶囊样式。玻璃窗口中的按钮和设置导航栏的关闭、返回按钮均支持液态玻璃。
- **浮动提示** 采用胶囊形外观，支持液态玻璃。左侧实心圆形图标与首行文字居中对齐，顶部光晕与图标同色。绿色对勾表示成功，琥珀色叹号表示警告，红色叉号表示失败。启动器复制、剪贴板复制与系统动作触发后立即收起面板，并在屏幕底部独立弹出结果提示。
- **原生体验与隐私** Asky 使用 SwiftUI 和 AppKit，适配系统外观、减少动态效果与 macOS 26+ 液态玻璃，支持 8 种界面语言和配置备份。用户数据不上传到作者服务器，API Key 存于系统钥匙串（详见[隐私政策](PRIVACY.md)）。

#### 内置工具

- **[文本片段](docs/snippets.md)** 支持双栏编辑、分类搜索和动态占位符。全局关键词自动展开默认关闭。
- **窗口管理**支持分屏、快捷键预设和多窗口场景。
- **系统动作**可控制音量、外观和媒体播放，也可为单项动作设置快捷键与确认选项。
- **屏幕取色**按所选格式复制色值，在本机保留最近 200 种颜色。
- **浏览器搜索**支持 Chrome、Safari、Dia 和 ego(lite) 的标签页与书签。

全新安装默认开启这五项功能。从插件版升级时保留原有开关、关键词、快捷键和数据。未安装或已卸载的功能保持关闭，可在各自的设置页开启。

#### 浏览器搜索设置

在「设置 › 数据来源」开启「Chrome 标签与书签」，然后在「设置 › 功能 › 浏览器搜索」选择浏览器。默认只选中 Chrome。

点已启用浏览器的图标或名称展开设置。点「允许读取书签」选择书签文件夹。

Chrome、Safari 和 ego(lite) 的标签页搜索使用 macOS 自动化。打开 Safari，在 Asky 的 Safari 设置中单独开启「标签页搜索」并授权，无需安装浏览器扩展。

Safari 标签页搜索默认关闭，升级后也需要手动开启。搜索结果可能包含无痕窗口的标签页。Asky 仅在本机搜索时临时使用这些信息，不写入历史记录，也不提供给 AI 或 MCP。

Dia 点「显示扩展文件夹」，在扩展管理页开启开发者模式，加载访达中显示的 `DiaExtension` 文件夹。详见[浏览器搜索设置](docs/plugins.md#浏览器搜索)。

AI 和 MCP 的浏览器工具仍只访问 Chrome。停用浏览器搜索或关闭数据来源后，普通链接和 Quicklinks 仍可打开。

### 插件与生态

Asky 的官方功能随应用提供。需要其他功能时，可以[开发自己的插件](docs/plugins.md)。在 **设置 › 插件** 点击「添加」，选择本地文件夹或公开 GitHub 仓库。

GitHub 安装优先使用 Release ZIP，提供 SHA-256 校验文件时会验证下载内容。插件支持更新和回退。

还没安装插件时，点「添加」左侧的「开发指南」可打开 GitHub 上的[开发文档](docs/plugins.md)。安装后，用卡片右侧的开关启停插件，点开关左侧的圆形箭头更新插件。插件如有配置项，可从三点菜单打开「配置」。

#### AI 能力：技能与命令行工具

插件只负责扩展 Asky 自身的启动器命令和界面。想让 AI 使用本机已有的能力，不需要再写插件，在 **设置 › AI 能力** 里配置即可：

- **技能（Skill）**：默认扫描 `~/.agents/skills`、`~/.codex/skills` 和 `~/.claude/skills`，也可以添加其他目录。对话里只放技能名称和用途，AI 需要时才用 `skill_read` 读取完整的 `SKILL.md`
- **命令行工具（CLI）**：点击列表底部的「添加」，从本机已安装的工具中选择，或输入 `lark-cli`、`orca`、`gh` 等命令名。需要登录的工具请先登录。AI 按参数数组直接运行，不经过 shell。每个命令可以选择每次确认、明确要求时直接运行或始终直接运行

这两类能力只对 Asky 自己的 AI 开放，启动器和外部 MCP 客户端都调用不到。

#### 开发自定义插件

使用 [API v4](docs/plugin-ui.md) 编写本地工具时，Asky 统一渲染原生界面、设置和快捷键。简单工具只需提供 JSON，交互式工具可以用 TypeScript 和 TSX 组合组件。开发工具需要 Node.js，用户运行插件时无需安装。原生可执行插件继续使用 [API v2](docs/plugins.md)。

- [常用符号](examples/plugins/symbols/symbols.json) 用静态列表实现搜索和复制。
- [插件图标](docs/plugins.md#插件图标)支持一个 PNG 标志。命令和列表、网格条目可选用[内置 MingCute 图标](docs/plugin-icons.md)，命令还可指定底色。
- [创建表单](docs/plugin-ui.md#受控表单和事件) 默认使用启动器的单列布局，标签右对齐，与输入框一起居中。用 `Columns` 切换到文本片段式双栏。两种布局都能使用 AI 表单的日历、时间滚轮、时长和起止范围选择器。
- [海盐工作室](examples/plugins/studio/src/index.tsx) 用虚构的拍摄项目展示列表、网格、详情、两种表单布局和全部 17 种输入字段。在「设置 › 功能 › 海盐工作室」可配置目录和 10 个页面的关键词、快捷键及启用状态。右上角可配置工作室或新增项目。悬停项目行可从「更多操作」编辑或删除项目，改动会同步到启动器。启用后在启动器输入 `studio` 和空格打开目录。
- [本地收藏](examples/plugins/bookmarks/src/index.tsx) 演示双栏表单和实时预览。保存后可从启动器首页搜索单条收藏、设置快捷键或复制命令链接。
- [计数器](examples/plugins/counter/src/index.tsx) 演示无界面命令和菜单栏按钮。菜单栏和定时刷新默认关闭。

- [examples/plugins/text-tools](examples/plugins/text-tools/asky-plugin.json)：纯启动器功能插件示例（URL / Base64 / UUID，含构建脚本）
- [examples/plugins/native-echo](examples/plugins/native-echo/asky-plugin.json)：最小 Swift 单文件插件示例

### 安装与配置

需要 **macOS 14+（Sonoma）** 与 **Apple Silicon**。

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

也可从 [Releases](https://github.com/Niall-Young/Asky/releases) 下载 DMG 拖入「应用程序」。应用内置自动更新（安装前校验 SHA-256 与开发者签名），可在「设置 › 关于 › 软件更新」中管理。

首次启动后常驻菜单栏，按需完成以下配置：

1. **打开入口**：通过菜单栏图标或全局快捷键唤起快速搜索、剪贴板历史与 AI 助手（不配置模型即可使用全部本地功能）。
2. **系统权限**：自动粘贴、窗口搜索、应用菜单搜索与窗口分屏需要辅助功能权限；文件极速本地索引如需覆盖「桌面、文稿、下载」可授予完全磁盘访问权限，均可在「设置 › 系统权限」或「设置 › 文件搜索」点击授权并按引导拖入 `Asky.app` 开启。
3. **快捷键**：在「设置 › 快捷键」录制自定义组合键或双击修饰键（`⌃` / `⌥` / `⇧` / `⌘`）。录制时会提示冲突并保留原绑定。窗口管理预设会跳过冲突项并显示数量。
4. **AI 模型（可选）** 在「设置 › 智能 › 模型配置」中添加兼容 OpenAI 的 API 服务，或在「本机 AI」中连接已配置的 Codex、Claude Code、Cursor 或 OpenCode 2。「已配置供应商」按名称列出连接，点行末的「更多操作」可编辑 API 配置或移除连接。

添加或编辑 API 供应商时，填好 API 地址和 API Key，展开模型选择框即可从兼容 OpenAI 的 `/models` 接口拉取模型。拉取失败时，菜单会保留已选模型和供应商预设模型，不显示接口报错。

可以搜索并勾选多个模型，已选模型以标签显示，放不下的用 `+N` 表示。选择「完全自定义」时，还可以在搜索框输入模型名，点「添加」。

在任意供应商行末选择「更多操作 › 检查模型能力」，可检查文本、工具调用和图像输入，不会切换当前模型。三项能力均可用时，浮动提示只显示一句确认。否则，提示会指出不支持的能力或检查失败的原因。

刷新本机 AI 时，刷新图标会旋转，完成后会提示结果。

在聊天输入框点供应商或 Agent 图标，用滑杆调节思考强度。点滑杆上方的模型名，同一弹窗会切换到可搜索的模型列表。按 Esc 可返回滑杆。模型不支持调节强度时，点图标直接打开切换菜单。

列表显示各供应商配置的模型和已连接的本机 AI 提供的模型。可按供应商名称、模型简称或完整模型 ID 搜索。

快速操作默认使用「当前 AI 对话模型」，随聊天中的模型选择更新。也可以为所有快速操作或单个操作指定固定模型。

本机 AI 沿用命令行工具的账号和计费方式，请先在对应工具中完成登录或配置。Codex 与 Claude Code 可调用 Asky 工具，Cursor 与 OpenCode 目前仅接入文本。模型请求可能发往远程服务，详见[隐私说明](PRIVACY.md)。

用 Codex 聊天时，Asky 会在同一轮对话中连续处理多次工具调用。后台进程空闲 10 分钟后退出。继续纯文本对话时，如果历史、模型设置和工具权限都没变，Asky 可以沿用原来的线程。

批量创建或修改日程时，每核实一条，聊天中就会出现一张卡片。停止后，已核实的卡片会保留。如果提示有日程未能确认，请先查看日历，避免重复添加。

在「设置 › 高级 › 备份」中，可从 12 类内容中勾选需要的项目，导出为一个 JSON 文件。导入时可以预览内容，再选择合并或覆盖哪些项目。旧版完整备份也支持按项恢复。剪贴板历史、计算与换算历史、对话与记忆、已安装的插件、本机 AI 连接、授权和钥匙串密钥留在本机。

### 常用快捷键

`⌃` Control · `⌥` Option · `⇧` Shift · `⌘` Command

| 功能 | 触发方式 / 快捷键 |
| --- | --- |
| 快速搜索 | `⌥Space`（可自定义）呼出，`Return` 执行选中项。普通搜索优先显示精确匹配的指令词或别名。没有本地匹配时，默认选中「询问 AI」，按 `↓` 可选择下方的搜索指令 |
| 启动器输入法 | 在「设置 › 通用 › 启动」选择 ABC 等已启用的输入法，默认不切换。打开主搜索或带筛选的搜索时切换一次，关闭时恢复原输入法。中途手动切换过则保留你的选择。 |
| 剪贴板历史 | `⌃⇧C` 或输入 `cb` 后按空格（与快速搜索、窗口搜索、应用菜单搜索共用同一启动器面板原地切换）；`Return` 粘贴，`⌥Return` 粘贴并保持开启，`⌘Return` 仅复制 |
| 文本片段 | 输入「片段」或 `snippet` 查看搜索、询问文本片段（`@snippets`）、新建与管理指令。`sn` 后按空格搜索，`snc` 回车新建，`snm` 回车管理。片段列表中用 `⌘N` 新建、`⌘E` 编辑、`⌘↵` 保存、`⌘K` 查看更多操作 |
| AI 对话 | `⌃⇧A` 打开对话；在启动器主搜索输入功能名（如 `snippet`、`书签`、`设置`）、输入 `@` 浏览全部 AI 扩展，或直接输入 `@snippets 问题` 即可携带 `@标签` 进入对话；在文本片段（含搜索与新建/编辑）、书签、剪贴板、快速链接、窗口管理、系统动作与计算换算等二级页面按 `⇧⌘↵`（或 `⌘K` 选择「询问 AI」）可自动携带对应 `@标签` 与当前条目上下文跳入对话 |
| 聊天输入框 | 点 `+` 可上传文件。点「选择功能」可在光标处插入 `@`，也可以直接输入 `@`。启用浏览器搜索和对应数据来源后，「Chrome 标签页」和「书签」可以分别选择，也可以同时添加。选中功能后，`@` 和搜索词会变成行内标签。发送前，悬停后点 `×` 可移除标签。发送后，标签保留在正文原位 |
| 快速操作 | 跨应用需要辅助功能权限。选中文字后按操作全局快捷键，或在启动器中搜索操作名称与别名（微信等在打开启动器时会清除选区的应用请直接用全局快捷键）。Asky 仅在执行时读取选区，预览气泡会保留原应用输入框焦点；若应用无法直接提供或写回选区，会暂存剪贴板并借助复制/粘贴完成读取与核对置入，随后恢复剪贴板。macOS 26 及以上可用已安装的 Apple 翻译语言包在本机翻译，其余 AI 操作将选区和提示词发送给指定模型 |
| 编辑快速操作 | 在「设置 › 智能 › 快速操作」中添加或编辑操作，启动器会打开编辑器。按 `⌘↵` 保存，按 `Esc` 取消 |
| 快速操作预览 | `Return` 置入，`⌘C` 复制，`⌘R` 重试，`⌘D` 切换语法修正和改写的改动对比。这四项可在「设置 › 快捷键 › 应用内快捷键」修改。用 `Tab` 或左右键选择按钮，空格或回车执行，上下键滚动，`Esc` 取消或关闭 |
| 搜索窗口 | `⌃⇧W` 或输入 `sw`，可搜到已打开的 Asky AI 和设置窗口，包括已最小化的窗口。按 `⇧←` `⇧→` 跨屏移动 |
| 搜索应用菜单 | 输入 `menu` 后按空格，按菜单路径分组浏览。继续输入关键词，路径会显示在命令名旁，右侧保留快捷键 |
| 窗口分屏与场景 | 输入 `wm` 后按空格（或使用全局快捷键直达）集中浏览分屏与多窗口场景。在「设置 › 功能 › 窗口管理 › 多窗口场景」点击「从当前窗口创建」会打开启动器，选择「手动创建」则留在设置中 |
| 系统动作 | 输入 `sa` 后按空格（或使用全局快捷键直达）浏览所有已启用系统动作、实时开关状态与顶部正在播放小组件。支持内联指定音量（如 `设置音量 50`），并在设置中配置每条动作的独立全局快捷键、确认开关、音量步长、推出范围与应用排除名单 |
| 系统设置 | 在启动器直接搜索 macOS 系统设置项，或输入 `ss` 后按空格浏览。启动器和设置页优先显示 macOS 原生图标，缺失时使用 Asky 图标。在「设置 › 启动器 › 系统设置」可为单个面板配置关键词、全局快捷键与显隐 |
| 快速预览 | 选中支持的文件或剪贴板项按 `⌃Space`，再按或按 `Esc` 关闭 |
| 预览底栏 | 左侧「全屏」用 `⌃⌘F` 放大或还原窗口，右侧「更多」用 `⌘K` 打开。用上下键选择，回车执行，`Esc` 收起菜单。在「设置 › 快捷键 › 应用内快捷键 › 快速预览」修改快捷键 |
| 预览中的更多操作 | `⌘S` 另存为，`⌘O` 用默认应用打开，`⇧⌘C` 复制全部文本，`⌥⌘U` 切换 HTML 源码和网页预览 |
| 图片缩放 | 底栏中央显示当前倍率。点击「−」缩小（`⌘-`）或「+」放大（`⌘+`）。在「更多」中选择「重置缩放」或按 `⌘0` 恢复到 100% |
| 分类检索 / 文件夹浏览 | `app ` / `file ` / `ql ` / `sc ` · 主搜索默认由本地内存映射索引实时同步展示文件结果（可在「设置 › 文件搜索」关闭以切换为「搜索文件」二级入口，或手动重建索引）· 选中文件夹按 `Tab` |
| 网页搜索 / 终端命令 | `go 关键词`、`gh 关键词` / `> pwd` |
| 计算 / 单位换算 / 汇率 / 历史 | `math 12+1`、`unit 2 km to m`、`fx 10 USD`、`calc`。在「设置 › 计算与换算」中，每行可修改指令、绑定全局快捷键（默认留空）。 |
| 屏幕取色 | `co` 后回车取色，`coh` 打开历史，或输入 `coh ff9317` 搜索。选中后回车复制，在「更多」中可按其他格式复制或删除记录 |
| 浏览器搜索 | `bm` 加空格搜索书签，`st` 加空格搜索已打开的标签页。标签页右侧的图标表示它属于哪个浏览器 |
| 切屏 | `prev`、`next` 后回车 |
| 搜索栏 | 左侧默认显示单色 Asky 标志。输入 `go `、`> ` 或 `ai ` 等内联指令后，标志切换为当前指令的图标。浏览文件夹时，输入框占位符显示当前文件夹名称。 |
| 移动窗口 | 拖动启动器或设置窗口顶部的空白处，靠近虚线时窗口会自动对齐。对齐时，对应的虚线会以你选择的品牌色一起闪烁一下：顶部对齐时闪烁横向虚线，左右对齐时两条竖线一起闪烁，亮光随即淡出。沿线拖动可保持对齐，继续往外拖就能脱离。松开鼠标后虚线消失。 |
| 滚动位置 | 滚动启动器列表、预览、AI 聊天记录或设置窗口的任一栏时，右侧细条显示当前位置，停下后自动淡出。细条仅作提示，无法拖动。 |
| 筛选类型 | 在剪贴板、文件搜索或文件夹中，点搜索栏右侧的「全部类型」或按 `⌘P` 打开菜单。输入类型名称或用 `↑` `↓` 选择，按 `Return` 确认，按 `Esc` 取消。切换类型会保留搜索词。 |
| 返回启动器 | 在文件、应用、剪贴板历史、窗口搜索、标签页/书签及文件夹浏览等二级页面，点左侧箭头或按 `Esc` 逐级返回。按 `Esc` 会先收起「更多」菜单或类型筛选，在启动器首页按 `Esc` 隐藏面板。 |
| 启动器操作 | 只有一个附加操作时，右下角直接显示操作文字和快捷键。有多个时，点击「更多」或按 `⌘K` 展开分组操作菜单。每项左侧显示图标，已设置的快捷键显示在右侧 |
| 搜索更多操作 | 在启动器中打开「更多」，用底部搜索框筛选操作。启动器的二级页面（含剪贴板历史）和快速预览也支持搜索。用上下键选择，按 `Return` 执行，按 `Esc` 收起菜单 |
| 应用操作 | 选中应用后支持复制 Bundle ID（`⌃⌘C`）、显示包内容（`⌥⌘I`）、设置应用别名（`⇧⌘,`）与单应用全局快捷键（`⌥⌘,`）、运行态隐藏（`⌃⇧H`）/ 退出（`⌃⇧Q`）/ 强制退出（`⌃⌥⇧Q`）/ 重启应用（`⌘R`），以及在搜索中隐藏（`⌃⇧⌘D`，可在「设置 › 应用」恢复） |
| 设置 | `⌘,`（窗口获焦时） |

> 在应用 `app`、文件搜索 `file`、快速链接 `ql` 和快捷指令 `sc` 的设置页，点击指令词可直接编辑，点击「录制快捷键」可绑定全局快捷键（默认留空）。行尾的勾选框控制指令词是否启用。
>
> 多个命令可以共用一个指令词。例如，把应用和文件搜索都设为 `s`，输入 `s report` 后可以从列表中选择搜索应用或文件，搜索词 `report` 会保留。
>
> 剪贴板历史 `cb`、文本片段 `sn` / `snc` / `snm`、窗口管理 `wm` / `sw`、系统动作 `sa` 和系统设置 `ss` 都可在各自设置页的同一行编辑指令词和全局快捷键。搜索应用菜单 `menu` 在「设置 › 启动器 › 搜索指令」中配置。点击快捷键录制框后按 `Delete` 即可清空快捷键。

> 只有在「设置 › 快捷键」中才能重置指令词和快捷键。在「指令与快捷键」中，指令词和快捷键都可以留空。将指针移到该行，最右侧会显示重置按钮或「更多操作」，可分别恢复默认指令和默认快捷键，或清除没有默认值的快捷键。

> 在「设置 › 启动器」的「搜索指令」和「内置指令」中，每个指令词右侧都可以录制全局快捷键。默认输入 `ai` 进入提问模式，输入 `newchat` 打开新的 AI 对话。两者可以分别设置快捷键。「唤起启动器」只设置快捷键。

> 「设置 › 启动器」下的「应用」和「快捷指令」会自动列出已索引的应用和系统快捷指令。直接在行内输入别名、录制全局快捷键。取消勾选会停用该项的搜索、别名和快捷键，重新勾选可恢复原配置。
>
> 点击列表底部的「添加」可打开 macOS 快捷指令编辑器。返回 Asky 后列表会自动刷新。

> 终端、快速链接、快速操作、单个系统动作和多窗口场景也支持在各自的设置页同时配置指令词或别名与全局快捷键。终端快捷键只打开输入框，不会自动执行命令。
>
> 行内输入框放不下完整的别名或指令词时，末尾会显示省略号。聚焦输入框即可在提示框中看到全文，内容会随输入更新。
>
> 将指针停在系统动作的图标或名称上即可查看说明。只有可配置的动作才提供「动作设置」。
>
> 在设置中创建或编辑文本片段、快速操作、自定义快速链接和插件列表记录时，会直接打开启动器中的同一份表单。按 `⌘↵` 保存，按 `Esc` 取消。插件配置仍在设置中完成。
>
> 自定义快速链接行以名称和链接开头，行尾的勾选框控制该链接是否启用。取消勾选后，它不再参与关键词匹配、搜索、全局快捷键和 `asky://quicklink/` 深层链接，重新勾选即可恢复。
>
> 在「文本片段」列表中，展开关键词和快捷键都有常显边框，行尾的勾选框控制片段是否启用。将指针移到该行，点「更多操作」可编辑或删除片段。

更多示例见[使用指南](https://asky.work/docs)。配置模型后，也可以按 `⌃⇧A` 直接问 Asky「怎么把浏览器和笔记窗口一起保存为场景？」

<details>
<summary><b>URL Scheme（<code>asky://</code>）</b></summary>

可通过终端 `open`、Apple 快捷指令或外部链接直接唤起 Asky：

| 链接 | 行为 |
| --- | --- |
| `asky://search` / `asky://search?q=swift` | 打开快速搜索并可选预填查询词（禁止终端前缀 `>`） |
| `asky://clipboard` / `asky://clipboard?q=hello` | 打开剪贴板历史并可选预填搜索词 |
| `asky://windows` / `asky://windows?q=Xcode` | 打开窗口搜索并可选预填搜索词 |
| `asky://chat` / `asky://chat?prompt=你好&new=1` | 打开 AI 对话并预填输入框（`new=1` 开启新对话，不自动发送） |
| `asky://settings/<tab>` | 跳转到[设置页](Packages/KulaCore/Sources/Router/AskyURLRoute.swift)，例如 `apps`、`systemSettings`、`quicklinks`、`calculator`、`quickActions`、`sources`、`mcp` 或 `backup`。旧链接 `dataAndMCP` 仍可打开数据来源。 |
| `asky://color-picker` | 启动屏幕取色 |
| `asky://command/files?q=PDF` / `asky://command/go?q=Swift` | 进入文件搜索或内置网站指令，预填搜索词 |
| `asky://window-command/left-half` / `asky://window-room/<UUID>` | 将窗口移到左半屏或恢复窗口场景 |
| `asky://system-action/lock-screen` | 执行已启用的系统动作 |
| `asky://system-setting/trackpad` | 打开已启用的 macOS 系统设置面板 |
| `asky://quicklink/<UUID>?q=Asky` / `asky://quick-action/<ID>` | 打开快速链接或对选中文本运行快速操作 |
| `asky://snippet/<ID>` / `asky://shortcut/<名称>` | 展开文本片段或运行 Apple 快捷指令 |
| `asky://plugin/<插件 ID>/<指令名>?q=swift` | 调用已启用且配置完成的插件指令，保留插件自身的确认流程 |

在启动器选中指令，按 `⇧⌘C` 即可复制深层链接。「复制深层链接」按钮位于右下角或「更多」菜单中。也可以在设置中右键点击对应指令。修改触发词后，链接仍然有效。Apple 快捷指令按名称匹配，改名后需要重新复制。

支持输入的指令可用 `q` 传入最多 512 个字符。复制链接时会带上已输入的参数，分享前请检查内容。外部链接不能直接运行终端命令、退出 Asky 或自动发送聊天消息。

新指令链接携带参数或会操作其他应用或系统时，Asky 会先询问。选择「始终允许」后，任何应用或网页都能调用这条指令及相同参数。在「设置 → 通用 → 已允许的深层链接」可撤销授权。授权不随配置备份。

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

Debug 和 Release 均使用 Developer ID Application 签名。Release 版本在分发前完成公证。

启动脚本会核对主程序的 Developer ID 签名。只检查签名可运行 `./scripts/open-debug.sh --verify`。未签名或临时签名的测试构建请使用独立的 DerivedData 目录，避免覆盖日常使用的 Debug 应用。

运行仓库检查与单元测试（加 `--app` 同时构建 Debug 应用并验证签名；若网络拉取依赖失败，可在 `xcodebuild` 后加 `-skipPackageUpdates`）：

```sh
./scripts/check.sh
```

构建 Debug 版后，运行 `python3 App/Tests/run-launcher-window-regression.py --command-artwork` 可离屏检查命令、剪贴板类型筛选、设置侧栏及对应搜索结果的图标在浅色和深色模式下的 1×、2× 显示效果。将 `--command-artwork` 换成 `--forms` 可离屏检查文本片段、快速操作、快速链接和从当前窗口创建场景的表单，换成 `--snippets --commands-only` 可离屏检查文本片段指令。

使用 `--window-snap` 可离屏检查启动器和设置窗口的拖动区域、吸附和脱离。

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

Asky is a native macOS launcher built with SwiftUI and AppKit. Search and clipboard history run entirely on-device and work offline; the AI assistant starts only when you need it, with zero Node.js dependency.

[Features](#features) · [Plugins](#plugins) · [Install](#installation-and-setup) · [Shortcuts](#shortcuts) · [Development](#development)

### Features

- **Quick Search & Quicklinks**: Search apps, local files, macOS System Settings panes, open windows, and frontmost app menu commands — with Chinese Pinyin matching, category filters, folder browsing, web search, terminal commands, and custom Quicklinks supporting `{query}`, `{clipboard}`, and date/time placeholders.
  - File Search opens with recently used items. If no usage history is available, it shows recently modified items. When you search files or browse a folder, the right pane shows a preview and details for the selection.
  - Local file indexing respects `.gitignore`, `.ignore`, and `.git/info/exclude` in repositories by default (toggleable), and supports folder names, full paths, and glob patterns such as `*.tmp` or `**/[Cc]ache/**` in **Settings › File Search › Ignore Patterns**.
  - Apps, bookmarks, tabs, Quicklinks, and Shortcuts use full-width lists. Recently launched apps appear first. With Browser Search and its data source enabled, bookmarks appear newest first and tab search lists open pages.
- **Clipboard History & Quick Preview**: Track plain text, images, and files with on-device OCR search, content type filters, auto-paste, and drag-out. Select a color swatch in the list to see a larger preview with the original color notation. When Asky identifies the destination app, the Paste button shows its icon and name. Press `⌃Space` to preview images, videos, PDFs, DOCX, RTF, Markdown, or syntax-highlighted source files.
- **Calculations, Conversions & Color Picker** Use the same input bar for math, unit, currency and time-zone conversions. Pick Screen Color lets you sample colors and search your color history. In Settings › Pick Screen Color, choose the format for display and copying. HEX is the default, with RGB, RGBA, HSL and HSLA also available.
  - Copy a result or full equation to save a calculation, unit conversion or currency conversion. Asky stores these entries on your Mac. Type `calc` and press Space to search by expression, value, unit or currency. Clear the search to see all entries, with the selected result and details on the right. Type `math`, `unit`, or `fx` and press Space to see just that category’s history.
  - In **Settings › Calculations and Conversions**, clear the history or keep entries for 1, 7, 30, or 90 days. The default has no time limit. The 200-entry cap always applies. Clipboard and AI chat history have their own settings.
  - In the main launcher, type `12+1` to see the expression on the left and the result `13` on the right. For both calculations and conversions, the result card is selected by default. Press Return to copy the result or ↓ to select Ask AI or a web search command below the card.
  - Type `1 USD` or `UTC 8` to see one default target. Specify another with `1 USD in JPY` or `UTC 8 in Tokyo`.
- **Native Swift AI Assistant**: Connect locally installed AI command-line tools or OpenAI-compatible services. Includes keyless web research and local Markdown memory. Drag or paste screenshots, PDFs, and other files into the chat composer to attach them. Scanned documents support Vision OCR. Supports rich web link cards, AI-generated file cards, native forms, and system integrations for Calendar, Reminders, Notes, Contacts, Maps, and Messages drafts — plus integrations with Snippets, Browser Search (bookmarks, tabs and URL opening), Quicklinks, Window Management & Rooms, System Actions, Asky Settings & Calculator/Conversions, and opt-in Clipboard History (individually toggleable in **Settings › Data Sources**), `@` capability tags in the composer, and one-click Copy / Open in Browser result cards.
  - **Reply notifications** are off by default. Turn on **Notify me when the AI finishes replying** in **Settings › Agent** and allow macOS notifications. When you switch away from chat, the notification says “AI reply ready” without a message preview. Click it to return to the reply.
- **Asky’s Companions** Click the avatar in the AI chat header, choose a companion, then click **Confirm Selection**. The avatar has a white background in light mode and matches the chat window in dark mode. A light bulb appears at its top right while Asky generates a reply.
  - **Quick switch** In **Settings › Agent › Personalization**, click the avatar to the left of **Configure**, choose a companion, then click **OK**. The picker shows four avatars per row. Scroll vertically to see more than three rows.
  - **Add** Click **Add Companion** in **Configure** or the chat avatar picker to import a transparent, static PNG (up to 5 MB, 128–2048 pixels per side). Drag to reposition the image. Use **−** and **+** or enter a percentage to zoom. You can zoom out to 25% and keep the margins transparent. Click **Done** to save the cropped avatar on this Mac. In **Configure**, click **Save** to apply the selected avatar.
  - **Delete** Only custom companions in **Configure** have a minus sign. Click it to delete the companion immediately, without a confirmation prompt. Deleting the active avatar restores the default avatar, Astronaut.
- **Quick Actions** let you fix grammar, rewrite, translate, summarize, or apply a custom prompt to selected text. Set up prompts, aliases, and global shortcuts in Settings › Intelligence › Quick Actions. Run actions from the launcher or a shortcut. Once text appears in the preview, press Return once to replace the selection. If the result is still streaming, Asky waits for the full text before inserting it. You can also enable automatic replacement. You can preview and copy summaries, but they never replace the selection.
- **Settings search** Press `⌘F` to search all settings in the Liquid Glass capsule that stays visible in the sidebar. On searchable pages, click the magnifying glass next to Close to expand a matching field. An empty field collapses when it loses focus. A filter stays visible until you clear it. Press `Esc` in the field to clear it and collapse it. Search fields in pop-up menus remain borderless.
- **Appearance** Single-column launcher forms use checkboxes. Settings and two-column forms use small native macOS switches. When on, they use the brand color you choose in Settings › General. Your own chat bubbles also use this color. Checkboxes and model selection radio buttons have a neutral outline. Most Settings pages show a centered icon, title and description. General opens directly to Startup. In Shortcuts, the scope selector scrolls with the list and fades out at the top. The frosted Settings sidebar has a soft glow at the bottom that follows your brand color. As you scroll, items blur and fade behind the title and search field. Labeled buttons in Settings and AI chat use neutral rounded rectangles. The “Asky” nameplate below the chat avatar uses a Liquid Glass capsule. Buttons in glass windows and the Close and Back buttons in the Settings navigation bar support Liquid Glass.
- **Toasts** have a capsule shape and support Liquid Glass. The filled circular icon on the left is centered on the first line of text and matches the glow along the top. A green checkmark means success, an amber exclamation mark signals a warning, and a red cross indicates failure. Copy actions in the launcher and Clipboard History, as well as system actions, dismiss the panel immediately and show their completion toast independently at the bottom of the screen.
- **Native Experience & Privacy** Asky uses SwiftUI and AppKit and supports system appearance, Reduce Motion, macOS 26+ Liquid Glass, 8 interface languages, and versioned JSON config backups. User data never goes to author servers, and API keys stay in Keychain (see [Privacy Policy](PRIVACY.md)).

#### Built-in tools

- **[Snippets](docs/snippets.md)** supports a two-column editor, category search, and dynamic placeholders. Global keyword expansion is off by default.
- **Window Management** includes tiling, shortcut presets, and multi-window scenes.
- **System Actions** controls volume, appearance, and media playback. Each action has its own shortcut and confirmation settings.
- **Pick Screen Color** copies colors in your preferred format and keeps the last 200 distinct colors on this Mac.
- **Browser Search** finds tabs and bookmarks in Chrome, Safari, Dia and ego(lite).

All five features are on for new installations. Upgrades preserve the previous switches, keywords, shortcuts and data. Features you removed or never installed stay off until you enable them in Settings.

#### Browser Search setup

Enable **Settings › Data Sources › Chrome tabs and bookmarks**, then choose browsers in **Settings › Features › Browser Search**. Only Chrome is selected by default.

Click an enabled browser’s icon or name to expand its settings. Select **Allow Bookmarks** to choose its bookmark folder.

Chrome, Safari and ego(lite) use macOS Automation for tabs. Open Safari, turn on **Tab Search** under Safari in Asky and grant access. No Safari extension is required.

Safari tab search is off by default, including after an upgrade. Results may include tabs from Private Browsing. Asky uses these details temporarily for local search only. It never saves them to history or shares them with AI or MCP.

For Dia, select **Show Folder in Finder**, enable developer mode in Dia’s extensions page and load the revealed **DiaExtension** folder as an unpacked extension. See [Browser Search settings](docs/plugins.md#浏览器搜索).

AI and MCP browser tools still access Chrome only. Regular links and Quicklinks still work when Browser Search or its data source is off.

### Plugins

Asky includes all its own features in the app. To add more, [build your own plugin](docs/plugins.md). In **Settings › Plugins**, click **Add** to install from a local folder or public GitHub repository.

For GitHub installs, Asky prefers release ZIPs and verifies the SHA-256 checksum when available. You can update plugins or roll back to the previous version.

Before you install your first plugin, click **Developer Guide** next to **Add** to open the [guide on GitHub](docs/plugins.md). Once installed, each plugin has a switch on the right of its card. Click the circular arrow beside the switch to update the plugin. If the plugin has settings, choose **Configure** from the three-dot menu.

#### AI Capabilities: Skills and Command-Line Tools

Plugins extend Asky itself with launcher commands and UI. To let the AI use what is already on your Mac, configure **Settings › AI Capabilities** instead of writing a plugin:

- **Skills**: Asky scans `~/.agents/skills`, `~/.codex/skills` and `~/.claude/skills` by default, and you can add other folders. Chats only include each skill's name and purpose; the AI reads the full `SKILL.md` with `skill_read` when it needs it.
- **Command-line tools**: Click **Add** at the bottom of the list, then choose an installed tool or enter a command name such as `lark-cli`, `orca` or `gh`. Sign in to the tool first if required. The AI runs them directly with an argument list, without a shell. Each command can ask every time, run when explicitly asked, or always run.

Both are only available to Asky's own AI, never to the launcher or external MCP clients.

#### Building Custom Plugins

With [API v4](docs/plugin-ui.md), Asky renders native views, settings and shortcuts for local tools. Supply JSON for simple tools or compose components in TypeScript and TSX for interactive tools. Only the developer tools require Node.js. Native executable plugins continue to use [API v2](docs/plugins.md).

- [Symbols](examples/plugins/symbols/symbols.json) uses a static list for search and copy.
- [Plugin icons](docs/plugins.md#插件图标) support one PNG logo per plugin. Choose [bundled MingCute icons](docs/plugin-icons.md) for commands and list or grid items, and a background color for each command.
- [Forms](docs/plugin-ui.md#受控表单和事件) use a single column by default. The right-aligned labels and inputs are centered together. Use `Columns` for the two-column Snippets layout. Both layouts support the calendar, time wheels, duration and range pickers used in AI forms.
- [Sea Salt Studio](examples/plugins/studio/src/index.tsx) uses fictional photo shoots to showcase lists, grids, detail views, both form layouts and all 17 input types. In Settings › Features › 海盐工作室, set keywords, record shortcuts or toggle individual commands for the directory and its 10 pages. Use the top-right buttons to configure the studio or add a project. Hover over a project and open the More menu to edit or delete it. The launcher shows the same projects. Once enabled, type `studio` followed by a space in the launcher to open the directory.
- [Local Bookmarks](examples/plugins/bookmarks/src/index.tsx) demonstrates a two-column form and live preview. Search saved entries in the launcher, assign shortcuts or copy individual command links.
- [Counter](examples/plugins/counter/src/index.tsx) demonstrates headless commands and a menu bar button. Menu bar display and scheduled refresh are off by default.

- [examples/plugins/text-tools](examples/plugins/text-tools/asky-plugin.json): Launcher-only function plugin (URL / Base64 / UUID, with build script)
- [examples/plugins/native-echo](examples/plugins/native-echo/asky-plugin.json): Minimal single-file Swift plugin

### Installation and Setup

Requires **macOS 14+ (Sonoma)** and **Apple Silicon**.

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

Or download the DMG from [Releases](https://github.com/Niall-Young/Asky/releases) and drag `Asky.app` into Applications. In-app automatic updates verify SHA-256 checksums and code signatures, and can be configured in Settings › About › Software Update.

Once launched, Asky lives in the menu bar:

1. **Open Surfaces**: Launch Quick Search, Clipboard History, or AI Assistant from the menu bar or global shortcuts (all local features work without an AI model).
2. **System Permissions**: Auto-paste, window search, app menu search, and window tiling require Accessibility permission; grant Full Disk Access if you want the local file index to include Desktop, Documents, and Downloads. Grant either in Settings › System Permissions (or Settings › File Search) by dragging `Asky.app` into System Settings.
3. **Shortcuts**: Customize key combinations or modifier double-taps (`⌃` / `⌥` / `⇧` / `⌘`) in Settings › Shortcuts. If a shortcut conflicts, Asky shows which action uses it and keeps the previous binding. Window Management presets skip conflicting shortcuts and report how many were skipped.
4. **AI model (optional)** In Settings › Intelligence › Model Configuration, add an OpenAI-compatible API service or connect Codex, Claude Code, Cursor, or OpenCode 2 under Local AI. Configured Providers lists each connection by name. Open More Actions at the end of a row to edit an API configuration or remove the connection.

When adding or editing an API provider, enter the API URL and key. Opening the model picker automatically fetches models from the provider’s OpenAI-compatible `/models` endpoint. If the request fails, the picker keeps your selections and the provider’s preset models without showing the API error.

Search and select multiple models to see them as tags, with `+N` showing how many more are selected. With **Fully custom**, you can also type a model name in the search field and click **Add**.

Choose **More Actions › Check Model Capabilities** on any provider row to check text, tool calls, and image input without switching the active model. A toast confirms that all three checks passed, lists unsupported capabilities, or explains why the check failed.

When you refresh a Local AI provider, the refresh icon spins and Asky shows the result.

In the chat composer, click the provider or agent icon to adjust reasoning effort with the slider. Click the model name above the slider to search models in the same popover. Press Esc to return to the slider. If the model has no adjustable effort, the icon opens the model menu directly.

The list includes models configured for each API provider and models available from connected Local AI tools. Search by provider name, short model name, or full model ID.

Quick Actions defaults to **Current AI Chat Model** and follows model changes in chat. You can also pin a model for all Quick Actions or for an individual action.

Sign in to or configure the command-line tool first. Local AI uses that tool’s account and billing settings. Codex and Claude Code can call Asky tools. Cursor and OpenCode currently support text only. Requests may reach remote services. See the [privacy policy](PRIVACY.md).

When you chat with Codex, Asky handles multiple tool calls in the same turn. The background process exits after 10 minutes of inactivity. Text-only conversations can reuse a thread when the history, model settings and tool permissions are unchanged.

When you create or update several calendar events, each verified event appears as a card in the chat. Stopping keeps those cards in place. If Asky could not verify some events, check Calendar before adding them again.

In **Settings › Advanced › Backup**, choose from 12 categories to export a single JSON file. Preview a backup and select which categories to merge or replace, even when restoring an older full backup. Clipboard history, calculation and conversion history, chats and memories, installed plugins, Local AI connections, permissions, and Keychain secrets stay on the Mac.

### Shortcuts

`⌃` Control · `⌥` Option · `⇧` Shift · `⌘` Command

| Feature | Trigger / Shortcut |
| --- | --- |
| Quick Search | Press `⌥Space` (customizable) to open and `Return` to run the selected action. General search puts exact keyword and alias matches first. If there are no local matches, Asky selects Ask AI. Press `↓` to choose a search command below it. |
| Launcher input source | In Settings › General › Startup, choose an enabled input source such as ABC. The default is Don’t switch. Asky switches once when you open Quick Search with or without a filter. Closing the launcher restores the previous input source unless you switched manually. |
| Clipboard History | `⌃⇧C` or type `cb` then Space (switches in-place within the same launcher panel as Quick Search, Window Search, and Menu Search); `Return` paste, `⌥Return` paste & stay open, `⌘Return` copy |
| Snippets | Type `snippet` to see Search Snippets, Ask Snippets (`@snippets`), Create Snippet, and Manage Snippets. Use `sn` then Space to search, `snc` then Return to create, or `snm` then Return to manage snippets. In the list, use `⌘N` to create, `⌘E` to edit, `⌘↵` to save and `⌘K` for more actions |
| AI Conversation | `⌃⇧A` opens chat; search a module name (such as `snippet`, `bookmark`, or `settings`), type `@` to browse all AI Extensions, or enter `@snippets prompt` directly in Quick Search to open chat with that `@` tag attached; press `⇧⌘↵` (or choose **Ask AI** from `⌘K`) inside secondary launcher pages — including Snippets search and Create/Edit, Bookmarks, Clipboard History, Quicklinks, Window Management, System Actions, and Calculator — to jump into chat carrying the matching `@` tag and selected item context |
| Chat composer | Click `+` to upload files or use **Choose a Feature** to insert `@` at the cursor. You can also type `@` directly. With Browser Search and its data source enabled, select **Chrome Tabs** and **Bookmarks** individually or add both to the same message. Picking a feature replaces the mention with an inline tag. Before sending, hover over the tag and click `×` to remove it. Sent messages keep each tag where you inserted it. |
| Quick Actions | Cross-app use requires Accessibility access. Select text and press the action’s global shortcut, or search by action name or alias in the launcher (use a global shortcut directly in apps like WeChat that clear selection when the launcher opens). Asky reads text only when the action runs, and the preview bubble keeps the original editor focused. When direct Accessibility read or writeback is unavailable, Asky snapshots the clipboard, reads or verifies and pastes the replacement via Copy/Paste, and restores the clipboard. On macOS 26 or later, installed Apple Translate languages support on-device translation; AI actions send the selection and prompt to the chosen model. |
| Edit a Quick Action | Add or edit an action in Settings › Intelligence › Quick Actions to open the launcher editor. Press `⌘↵` to save or `Esc` to cancel. |
| Quick Action Preview | `Return` inserts, `⌘C` copies, `⌘R` retries and `⌘D` toggles changes for Fix Grammar and Rewrite. Customize these four shortcuts in Settings › Shortcuts › In-App Shortcuts. Use `Tab` or Left/Right to select a button, Space or Return to activate it, Up/Down to scroll and `Esc` to cancel or close. |
| Search Windows | Press `⌃⇧W` or type `sw` to find windows, including open Asky AI and Settings windows even when minimized. Use `⇧←` or `⇧→` to move windows across displays. |
| Search App Menus | Type `menu` and press Space to browse commands grouped by menu path. Start typing to search. Each result shows its path beside the command and its shortcut on the right. |
| Window Tiling & Scenes | Type `wm` then Space (or press its global shortcut) to browse tiling actions and Window Rooms. In Settings › Features › Window Management › Window Rooms, From Open Windows opens the launcher. Create Manually stays in Settings. |
| System Actions | Type `sa` then Space (or press its global shortcut) to browse enabled system actions, live toggle states, and the Now Playing widget. You can use inline volume arguments (such as `Set Volume 50`) plus per-action global hotkeys, confirmation overrides, volume step, eject scope, and excluded apps in Settings. |
| System Settings | Search for a macOS settings pane or type `ss` then Space to browse. The launcher and settings page show native macOS icons when available and Asky icons otherwise. Set keywords, global hotkeys, and visibility for each pane in Settings › Launcher › System Settings. |
| Quick Preview | Press `⌃Space` on a supported file or clipboard item. Press it again or use `Esc` to close. |
| Preview Bar | Use `⌃⌘F` to expand or restore the window with Fullscreen on the left. Press `⌘K` for More on the right. Use Up/Down to choose an action, Return to run it and `Esc` to dismiss the menu. Customize shortcuts in Settings › Shortcuts › In-App Shortcuts › Quick Preview. |
| More Preview Actions | `⌘S` saves a copy, `⌘O` opens the file in the default app, `⇧⌘C` copies all text and `⌥⌘U` toggles between HTML source and the rendered page. |
| Image Zoom | The center of the preview bar shows the current zoom level. Click − (`⌘-`) to zoom out or + (`⌘+`) to zoom in. Choose More › Reset Zoom or press `⌘0` to return to 100%. |
| Category Filters / Folder Browsing | `app ` / `file ` / `ql ` / `sc ` · Root search shows live memory-mapped local file results inline by default (toggle off for a **Search Files** entry row or rebuild the index in Settings › File Search) · `Tab` on a selected folder |
| Web Search / Terminal Command | `go keyword`, `gh keyword` / `> pwd` |
| Calculator / Units / Currency / History | Try `math 12+1`, `unit 2 km to m`, `fx 10 USD` or `calc`. In Settings › Calculations and Conversions, each row pairs a keyword with a global shortcut (unset by default). |
| Pick Screen Color | Type `co` and press Return to pick a color. Use `coh` to browse history or `coh ff9317` to search. Press Return to copy the selection or use More to copy in another format or delete the entry. |
| Browser Search | `bm` then Space for bookmarks, `st` then Space for open tabs. The icon on the right shows which browser has the tab open |
| Switch displays | `prev` or `next`, then `Return` |
| Search Bar | The monochrome Asky logo appears on the left by default. Type an inline command such as `go `, `> `, or `ai ` to switch to the command’s icon. When you browse a folder, the search placeholder shows its name. |
| Move a Window | Drag an empty part of the launcher or Settings header. The window snaps to nearby dashed guides. When it aligns, the snapped guides flash together once in your selected brand color and the highlight fades out: the horizontal guide for top alignment, both vertical guides together for horizontal alignment. Drag along a guide to stay aligned or pull away to move freely. The guides disappear when you release the mouse. |
| Scroll Position | A thin line on the right shows your position as you scroll through a launcher list, a preview, an AI conversation, or either pane in Settings. It fades out when you stop and can’t be dragged. |
| Filter by Type | In Clipboard History, File Search, or a folder, click **All Types** on the right of the search bar or press `⌘P`. Type a filter name or use `↑` `↓`, then press `Return` to apply or `Esc` to cancel. Switching filters keeps your search text. |
| Return to Launcher | In secondary pages—including Files, Applications, Clipboard History, Window Search, Tabs/Bookmarks, and folder browsing—click the left arrow or press `Esc` to step back. `Esc` closes the More or type menu and clears active filters first; in Quick Search, `Esc` hides the panel. |
| Launcher Actions | A single additional action shows its label and any assigned shortcut at the bottom right. For multiple actions, click More or press `⌘K` to open the grouped actions menu. Each row shows an icon on the left and any assigned shortcut on the right. |
| Search More Actions | Filter actions with the search field at the bottom of the launcher’s More menu. Search is also available on secondary pages such as Clipboard History and in Quick Preview opened from the launcher. Use the arrow keys to select an action, `Return` to run it, or `Esc` to close the menu. |
| App Actions | On a selected app, copy Bundle ID (`⌃⌘C`), show package contents (`⌥⌘I`), set an app alias (`⇧⌘,`) or per-app global hotkey (`⌥⌘,`), hide (`⌃⇧H`), quit (`⌃⇧Q`), force quit (`⌃⌥⇧Q`), or restart (`⌘R`) running apps, or hide an app from search (`⌃⇧⌘D`, restorable in Settings › Apps). |
| Settings | `⌘,` (when focused) |

> In Apps `app`, File Search `file`, Quicklinks `ql`, and Shortcuts `sc`, click the keyword to edit it or click Record shortcut to assign a global shortcut (unset by default). The checkbox on the right enables or disables the keyword.
>
> Commands can share a keyword. For example, assign `s` to both Apps and File Search, then type `s report`. Choose either command from the list to search for `report`.
>
> Edit the keyword and global shortcut in the same row on the settings page for Clipboard History `cb`, Snippets `sn` / `snc` / `snm`, Window Management `wm` / `sw`, System Actions `sa`, or System Settings `ss`. Configure Search App Menus `menu` in Settings › Launcher › Search Commands. To clear a shortcut, click its recorder and press `Delete`.

> Only Settings › Shortcuts offers resets for keywords and shortcuts. Under Commands and Shortcuts, you can leave either field blank. Hover over a row to reveal the reset button or More Actions on the right. You can restore the keyword and shortcut independently, or clear a shortcut that has no default.

> In Settings › Launcher, both Search Commands and Built-in Commands let you record a global shortcut beside each keyword. By default, `ai` opens Ask AI and `newchat` starts a new AI chat. You can assign each its own shortcut. Open Launcher takes only a shortcut.

> In Settings › Launcher, Apps and Shortcuts automatically list indexed apps and Apple shortcuts. Enter an alias and record a global shortcut directly in each row. Uncheck a row to hide it from search and disable both bindings. Check it again to restore them.
>
> Click Add at the bottom of the list to open the macOS Shortcuts editor. The list refreshes when you return to Asky.

> You can also pair a keyword or alias with a global shortcut in the settings for Terminal, Quicklinks, Quick Actions, individual system actions, and Window Rooms. The Terminal shortcut opens the input field without running a command.
>
> Long aliases and keywords end in an ellipsis when they don’t fit in the inline field. Focus the field to see the full text in a tooltip that updates as you type.
>
> Hover over a system action’s icon or name to see its description. Action Settings is available only for actions with configurable options.
>
> When you add or edit snippets, Quick Actions, custom Quicklinks or plugin list items from Settings, Asky opens the same form you use in the launcher. Press `⌘↵` to save or `Esc` to cancel. Plugin configuration stays in Settings.
>
> A custom Quicklink row starts with its name and link, and the checkbox on the right enables or disables it. Uncheck a row to stop it from keyword matching, search, its global shortcut, and `asky://quicklink/` deep links; check it again to restore them.
>
> In Snippets, the expansion keyword and shortcut fields keep their borders visible. Use the checkbox on the right to enable or disable the snippet. Hover over the row and open More Actions to edit or delete the snippet.

See the [user guide (Chinese)](https://asky.work/docs) for examples. After configuring a model, press `⌃⇧A` and ask Asky “How do I save my browser and notes windows together as a window layout?”

<details>
<summary><b>URL Scheme (<code>asky://</code>)</b></summary>

Invoke Asky from `open`, Apple Shortcuts, or external links:

| URL | Behavior |
| --- | --- |
| `asky://search` / `asky://search?q=swift` | Open Quick Search with an optional query (terminal prefix `>` is blocked) |
| `asky://clipboard` / `asky://clipboard?q=hello` | Open Clipboard History with an optional search term |
| `asky://windows` / `asky://windows?q=Xcode` | Open Window Search with an optional search term |
| `asky://chat` / `asky://chat?prompt=hello&new=1` | Open AI Chat with a prefilled prompt (`new=1` starts a new chat; never auto-sends) |
| `asky://settings/<tab>` | Open a [settings page](Packages/KulaCore/Sources/Router/AskyURLRoute.swift), e.g. `apps`, `systemSettings`, `quicklinks`, `calculator`, `quickActions`, `sources`, `mcp` or `backup`. `dataAndMCP` still opens Data Sources. |
| `asky://color-picker` | Launch the screen color picker |
| `asky://command/files?q=PDF` / `asky://command/go?q=Swift` | Prefill file search or a built-in website command |
| `asky://window-command/left-half` / `asky://window-room/<UUID>` | Tile a window or restore a window room |
| `asky://system-action/lock-screen` | Run an enabled system action |
| `asky://system-setting/trackpad` | Open an enabled macOS System Settings pane |
| `asky://quicklink/<UUID>?q=Asky` / `asky://quick-action/<ID>` | Open a quicklink or run a quick action on selected text |
| `asky://snippet/<ID>` / `asky://shortcut/<name>` | Expand a snippet or run an Apple Shortcut |
| `asky://plugin/<plugin ID>/<command name>?q=swift` | Invoke a configured, enabled plugin command with its usual approval checks |

Select a command in the launcher and press `⇧⌘C` to copy its deep link. You’ll find **Copy Deep Link** at the bottom right or in the **More** menu. You can also right-click the command in Settings. Changing a trigger keyword preserves the link. Apple Shortcuts use names, so copy a new link after renaming one.

Commands with input accept up to 512 characters in `q`. Copied links include typed arguments, so check them before sharing. Links cannot directly run terminal commands, quit Asky, or send chat messages automatically.

Asky asks before running new command links that carry input or act outside the app. **Always Allow** lets any app or website repeat that command with the same input. Revoke access in **Settings → General → Allowed Deep Links**. Grants stay out of configuration backups.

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

Both Debug and Release builds use Developer ID Application signing. Release builds are notarized before distribution.

The launch script checks the app’s Developer ID signature. Run `./scripts/open-debug.sh --verify` to check without launching. Use a separate DerivedData directory for unsigned or ad-hoc test builds to avoid replacing your regular Debug app.

Run repository rule checks and unit tests (pass `--app` to also build the Debug app and verify its signature; add `-skipPackageUpdates` to `xcodebuild` if package resolution fails on your network):

```sh
./scripts/check.sh
```

After a Debug build, run `python3 App/Tests/run-launcher-window-regression.py --command-artwork` to check icons for commands, clipboard filters, Settings sidebar items and their search results offscreen at 1× and 2× in light and dark modes. Replace `--command-artwork` with `--forms` to check the forms for Snippets, Quick Actions, Quicklinks and creating Window Rooms from open windows or `--snippets --commands-only` to test snippet commands offscreen.

Use `--window-snap` to check the draggable areas, snapping and release behavior of the launcher and Settings windows offscreen.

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
