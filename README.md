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

[🌐 官网 / Website](https://asky.work/) · [📦 下载 / Download](https://github.com/Niall-Young/Asky/releases) · [📖 文档 / Docs](docs/development.md) · [💬 Issues](https://github.com/Niall-Young/Asky/issues)

**[中文](#中文) · [English](#english)**

<img src="docs/assets/launcher.png" alt="Asky 快速搜索：输入 codex 后显示别名、应用与文件结果" width="800" />

</div>

---

<a id="中文"></a>
## 中文

Asky 是用 SwiftUI 与 AppKit 构建的 macOS 原生效率入口。搜索与剪贴板历史完全在本地运行，不联网也能用；AI 助手只在需要时唤起。

[功能](#核心功能) · [安装](#安装与配置) · [快捷键](#常用入口) · [开发](#开发与构建)

### 核心功能

- **快速搜索与快速链接（Quicklinks）**：应用、文件、Chrome 标签页与书签、应用窗口与前台应用菜单栏项，支持中文拼音（全拼、首字母与混合）检索、分类过滤、文件夹浏览、网页搜索、终端命令，以及自定义 Quicklinks（URL、本地路径、应用 Deeplink 与 `{query}` / `{clipboard}` / 日期时间等占位符模板，可在“设置 › 指令与别名”中管理）。
- **按需安装的系统插件**。打开“设置 › 插件”，安装并启用[文本片段](https://github.com/Niall-Young/asky-plugin-snippets)、[窗口管理](https://github.com/Niall-Young/asky-plugin-window-management)或[系统动作](https://github.com/Niall-Young/asky-plugin-system-actions)。升级后需手动安装，之前保存的配置和片段会保留。
  - 手动勾选「蓝牙耳机」或首次执行该动作时，Asky 会按需申请蓝牙权限。仅搜索时不会弹窗。若之前拒绝过，可按提示前往系统设置重新授权。
- **窗口分屏与多窗口场景（Rooms）**。窗口管理插件提供 37 项单窗口分屏操作（二分屏、四分屏、四分之三、三分屏、最大化/居中/缩放、边缘微调、跨屏移动、切换全屏与恢复窗口），支持窗口间距（0–64 pt）、重复按键循环（`½ / ⅓ / ⅔` 或跨屏循环）及 Rectangle / Magnet、Spectacle 快捷键预设；同时支持将当前桌面多个应用窗口的位置与屏幕分布保存为命名场景（Rooms），通过启动器名称/拼音检索或全局快捷键一键启动缺失应用并批量归位（外接屏断开时自动回退主屏）。
- **计算、换算与取色**：单位、汇率与时区换算（可设置默认目标）、计算历史和屏幕取色，都在同一个输入框完成。
- **剪贴板历史**：记录文本、富文本、图片与文件，支持本地 OCR 识别图片内文字，默认按名称/内容与 OCR 检索，并支持独立的 `txt` / `img` / `file` / `vid` / `src` 快捷指令筛选（可在“设置 › 剪贴板”中自定义）；支持颜色预览、自动粘贴、拖拽和自定义保留期限。
- **AI 助手**：Swift 原生 Agent，支持兼容 OpenAI 的模型服务、联网检索、本地 Markdown 记忆（含用户可编辑的 `SOUL.md` 灵魂设定、`MEMORY.md` 索引与主题预召回）和持续对话。对话中可继续发送消息（先完成当前回复，再承接下一条）、添加附件（支持文本、图片与原生 PDF 读取，含文件头格式嗅探及扫描件/乱码文字层自动本地 Vision OCR 降级）、回复与引用、自然分条回复、填写原生表单，并展示 macOS 原生能力结果卡片（可一键跳转对应应用）、AI 生成的文件卡片（支持 PDF、DOCX、RTF、HTML、CSV、Markdown 与代码文件，默认保存在 `~/Documents/Asky` 并可在设置中自定义目录，卡片内嵌内容预览，支持在访达中显示、打开、点击预览、另存为、复制内容或直接拖出，并与原生结果卡片、AI 链接预览卡片一样支持贴表情、回复引用、复制与分享）或磨砂玻璃分享卡片；对话窗口左上角菜单可直达模型配置、人设、记忆和清空历史对话。消息里的第一条网页链接会生成预览卡片（X 帖子/Thread、微博动态渲染为含作者头像、平台标识与底部渐隐正文的内嵌帖子卡，文章/视频/小红书图文展示封面图，无封面但含摘要的网页展示内嵌摘录卡，无法解析或无摘要时退化为标题加域名的紧凑卡片，点击即可打开）；AI 回复只为刻意给出的直达链接生成卡片并支持复制链接，来源引用仍显示为来源标签。
- **系统与扩展**：按授权访问日历、提醒事项、备忘录、通讯录和地图；短信以草稿交给用户发送。支持 MCP 与插件（GitHub 仓库或本地文件夹，优先通过 GitHub Release 检查与更新，含可选 SHA-256 校验与回退），包括[飞书](https://github.com/Niall-Young/asky-plugin-lark)与[Orca](https://github.com/Niall-Young/asky-plugin-orca)。
- **原生体验与隐私**：适配系统外观和“减少动态效果”，macOS 26+ 支持液态玻璃；品牌色默认紫色，可在“设置 › 通用 › 外观”中切换为蓝、绿、红、粉、橙、黄；设置页支持顶部全局搜索（`⌘F`）、按常规、功能与扩展、智能和系统分组的侧栏，以及“设置 › 通用 › 配置备份”中的版本化 JSON 配置导出与导入恢复（支持覆盖/合并模式与失败自动回滚，不包含钥匙串中的 API Key 与本机权限书签）；界面支持简体中文、繁體中文、English、日本語、한국어、Español、Français、Português 共 8 种语言。不向作者服务器上传用户数据，API Key 存于系统钥匙串。使用模型或外部工具时的数据处理见[隐私政策](PRIVACY.md)。

<details>
<summary><b>联网检索与 AI 配图</b></summary>

联网检索直接调用 Parallel / Exa / Keenable / AnySearch 的免 Key 远程工具（带低质采集站降权与 URL 去重），无需浏览器、额外安装、API Key 或作者的付费账号。Parallel 主用，其余来源自动轮换与降级；运行时处理失败退避与限流，合并相同请求并复用短期缓存。网页正文读取默认优先本机直连提取（内置微信公众号、X/Twitter（含完整长串 Thread、引用、unified_card 卡片媒体/链接与 Draft.js 长文渲染）、GitHub、arXiv / ar5iv / HuggingFace Papers、小红书（含 `xhslink.*` 短链跳转与 `xsec_token` 匿名状态提取）与小宇宙播客专用解析，支持 MathML / KaTeX / MathJax 公式转 LaTeX、Schema.org 兜底、GB18030 / UTF-16 解码、gzip/deflate 自动解压及本地 BM25 长文片段提取/分页），遇反爬或 JS 空壳自动降级至上述远程工具及 Jina Reader，全程不带 Cookie、不执行脚本、不转付费。

AI 会按图片对理解的帮助主动配图，例如景点、人物、动植物介绍和外观比较；图片从公开网页提取并附来源，纯文字任务不装饰加图。回复前会核对图片来自实际工具结果或用户提供的地址，无来源或无法加载的图片会被移除。点击缩略图可打开独立玻璃预览窗口，支持下载原图或打开来源网页。是否配图仍取决于候选内容与模型选择。

</details>

### 安装与配置

需要 **macOS 14+（Sonoma）** 与 **Apple Silicon**。

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

也可从 [Releases](https://github.com/Niall-Young/Asky/releases) 下载 DMG，将 `Asky.app` 拖入“应用程序”。应用内自动更新默认开启，可在“设置 › 关于 › 软件更新”中管理；更新前会核对 ZIP 的 SHA-256 校验文件和开发者团队签名。

启动后 Asky 常驻菜单栏，可按需在“设置”中完成基础配置：

1. 通过菜单栏图标或全局快捷键打开快速搜索、剪贴板历史与 AI 助手。
2. 自动粘贴、窗口搜索、应用菜单搜索和窗口分屏需要辅助功能权限。在“设置 › 系统权限”中点击“去授权”。将系统设置右侧顶部的 **Asky.app** 长卡片拖入下方的权限列表，打开 Asky 开关。
3. 在“设置 › 快捷键”中确认或录制全局快捷键（支持组合键，或双击 `⌃` / `⌥` / `⇧` / `⌘`）。
4. 需要使用 AI 时，在“设置 › 智能 › 模型配置”填写 API Key，或配置兼容 OpenAI 的 Base URL 与模型名。

界面语言可在“设置 › 通用 › 应用语言”中切换，重启后生效。不配置模型也能使用搜索、剪贴板与预览。日历、提醒事项、备忘录等系统功能会在首次使用时申请授权。Agent 不依赖 Node.js 或 Pi；只有旧版 JavaScript 插件需要本机 Node.js 22+，详见[插件开发](docs/plugins.md)。

### 常用入口

`⌃` Control · `⌥` Option · `⇧` Shift · `⌘` Command。

| 功能 | 触发方式 / 快捷键 |
| --- | --- |
| 快速搜索 | 菜单栏图标或全局快捷键（默认 `⌥Space`，可自定义），`Return` 打开结果 |
| 搜索窗口 | `⌃⇧W`、菜单栏图标，或在启动器输入 `sw`；`Esc` 关闭 |
| 搜索应用菜单 | 在启动器输入 `menu`，或在“设置 › 快捷键”配置全局快捷键，检索并触发当前前台应用的菜单栏命令 |
| 窗口排序与操作 | 结果按最近使用排序、最小化窗口排后；`⇧←` / `⇧→` 跨屏移动并跳过全屏屏幕，`⌃⇧M` 最小化、`⌃⇧H` 隐藏应用、`⌃⇧Q` 退出应用 |
| 窗口分屏 | 安装并启用“窗口管理”插件后，支持全局快捷键（可套用 Rectangle / Magnet 或 Spectacle 预设）、启动器搜索分屏指令，以及在“搜索窗口”列表中通过快捷键或 `⌘K` 菜单对选中窗口分屏 |
| 剪贴板历史 | `⌃⇧C`；`Return` 粘贴，`⌥Return` 粘贴并保持窗口开启，`⌘Return` 仅复制，`⌘F` 在访达中显示本地文件 |
| 快速预览 | 在快速搜索或剪贴板历史中选中图片、视频、PDF、DOCX/RTF、Markdown、单个文本文件、剪贴板文本或源码文件，按 `⌃Space`；再按一次或按 `Esc` 关闭 |
| AI 对话 | `⌃⇧A` |
| 分类检索 | `app ` / `file ` / `ql ` / `sc `（应用 / 文件 / 快捷方式 / 快捷指令） |
| 文件夹浏览 | 选中文件夹后按 `Tab` |
| 切换屏幕 / 屏幕取色 / 计算历史 | `prev`、`next` / `co` / `calc` 后回车 |
| 网页搜索 / 终端命令 | `go 关键词`、`yt 关键词` / `> pwd` |
| 操作菜单 / 设置 | `⌘K` / `⌘,`（窗口获焦时） |

触发词可在“设置 › 指令与别名”中自定义。选中支持预览的项目时，“快速预览”会出现在“更多”（`⌘K`）菜单首项，并显示当前快捷键。源码文件会按语言语法高亮。

如果 macOS 已将 `⌃Space` 用于切换输入法，Asky 可在有预览可用时优先处理这组按键；也可在“设置 › 快捷键”中分别为“文件与应用”和“剪贴板历史”修改快捷键。

#### URL Scheme（`asky://`）

可通过终端 `open` 命令、Apple 快捷指令或外部链接直接唤起 Asky：

| 链接 | 行为 |
| --- | --- |
| `asky://search` / `asky://search?q=swift` | 打开快速搜索并可选预填查询词（禁止终端前缀 `>`） |
| `asky://clipboard` / `asky://clipboard?q=hello` | 打开剪贴板历史并可选预填搜索词 |
| `asky://windows` / `asky://windows?q=Xcode` | 打开窗口搜索并可选预填搜索词 |
| `asky://chat` / `asky://chat?prompt=你好&new=1` | 打开 AI 对话并仅预填输入框等待手动确认发送（可选 `new=1` 开启新对话） |
| `asky://settings/<tab>` | 打开设置并跳转至 `general`、`shortcuts`、`search`、`commands`、`clipboard`、`terminal`、`plugins`（兼容 `extensions`）、`model`、`agent`、`dataAndMCP`、`permissions` 或 `about` |
| `asky://color-picker` | 启动屏幕取色 |

### 开发与构建

需要带有 **Swift 6.2+** 的 Xcode 和 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。在仓库根目录执行：

```sh
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Asky.app
```

若 Swift Package 解析因网络失败，可在 `xcodebuild` 命令后加 `-skipPackageUpdates`。

核心检查：

```sh
./scripts/check.sh
```

或分步运行：

```sh
python3 scripts/check-repo-rules.py
(cd MCPBridge && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build)
(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)
```

图片栏解析回归：`python3 App/Tests/run-agent-reply-regression.py --image-gallery`（先构建 Debug）；加 `--preview` 可打开四张图片的轮播检查窗口。

UI 回归、Debug 预览、签名与打包流程见[开发与发布指南](docs/development.md)。macOS 14/15 实机验收尚待完成。

| 目录 | 职责 |
| --- | --- |
| `App/` | SwiftUI / AppKit 界面与交互 |
| `Packages/KulaCore/` | 核心逻辑、原生 Agent 与统一系统访问入口 `ToolService` |
| `MCPBridge/` | 原生 MCP 桥接服务 |
| `PluginSupport/` | 旧版 JavaScript 插件兼容脚本 |

[开发与发布指南](docs/development.md) · [插件开发](docs/plugins.md)

### 参与贡献

欢迎提交 Issue 和 Pull Request。反馈时请附上 Asky 与 macOS 版本、复现步骤及预期结果；提交改动前请先阅读[贡献指南](CONTRIBUTING.md)。

### 许可证

本项目采用 [MIT 许可证](LICENSE)，第三方依赖遵循各自的许可证。

[English](#english) · [返回顶部](#asky)

---

<a id="english"></a>
## English

Asky is a native macOS launcher built with SwiftUI and AppKit. Search and clipboard history run entirely on-device and work offline; the AI assistant starts only when you need it.

[Features](#features) · [Install](#installation-and-setup) · [Shortcuts](#common-shortcuts) · [Development](#development)

### Features

- **Quick search & Quicklinks**: Find apps, local files, Chrome tabs and bookmarks, app windows, and frontmost app menu bar items, with Chinese Pinyin matching (full Pinyin, initials, and mixed queries), category filters, folder browsing, web search, terminal commands, and custom Quicklinks (URLs, local paths, app deeplinks, and `{query}` / `{clipboard}` / date-time placeholder templates managed in Settings › Commands & Aliases).
- **Optional system plugins**. Install and enable [Snippets](https://github.com/Niall-Young/asky-plugin-snippets), [Window Management](https://github.com/Niall-Young/asky-plugin-window-management), or [System Actions](https://github.com/Niall-Young/asky-plugin-system-actions) in Settings › Plugins. Upgrading preserves existing snippets and settings. Install each plugin to resume using its features.
  - Asky requests Bluetooth access when you enable Bluetooth Headphones or first run the action. Searching won’t trigger a prompt. If you previously denied access, Asky offers to open System Settings.
- **Window tiling & multi-window Rooms**. The Window Management plugin provides 37 window commands (halves, quarters, fourths, thirds, maximize/center/resize, nudges and edge moves, display moves, fullscreen toggle, and restore), with configurable window gaps (0–64 pt), repeat cycling (`½ / ⅓ / ⅔` or across displays), and Rectangle / Magnet and Spectacle shortcut presets; also supports capturing and editing named multi-window layouts (Rooms) that launch missing apps and restore windows across displays (with automatic primary-display fallback when an external display is disconnected) via launcher search or global hotkeys.
- **Calculations, conversions, and color picking**: Unit, currency, and time-zone conversions with configurable defaults, calculation history, and a screen color picker — all from the same input field.
- **Clipboard history**: Save text, rich text, images, and files; run on-device OCR to index text inside images, search names/content and OCR by default, and filter with dedicated `txt` / `img` / `file` / `vid` / `src` commands (customizable in Settings › Clipboard); preview colors, paste automatically, drag items, and choose a retention period.
- **AI assistant**: A native Swift agent with OpenAI-compatible model support, web research, local Markdown memory (including a user-editable `SOUL.md` persona file, `MEMORY.md` index, and topic pre-recall), and continuous conversation. Send follow-ups while a reply is generating (finishing the current reply first, then answering the next), attach files (text, images, and native PDF reading with magic-bytes sniffing plus automatic on-device Vision OCR fallback for scanned or garbled text layers), reply to or quote messages, receive natural multi-bubble replies, fill out native forms in chat, view macOS capability result cards with one-click app handoff, receive AI-generated file cards (PDF, DOCX, RTF, HTML, CSV, Markdown, and code saved in `~/Documents/Asky` by default and customizable in Settings, with inline content preview, Show in Finder, Open, click-to-preview, Save As, copy content, and drag-out — plus emoji reactions, reply-quoting, copying, and sharing alongside native result cards and AI link preview cards), and export frosted-glass share cards. The chat window’s top-left menu jumps straight to model settings, the persona, memory, or clearing chat history. The first web link in a message becomes a preview card that opens the page (X posts/threads and Weibo statuses render as inset post cards with author avatar, platform mark, and faded body excerpt; articles, videos, and Xiaohongshu photo notes show their cover image; coverless pages with descriptions show an inset excerpt card, falling back to a compact title-and-domain card when unparseable or without an excerpt); AI replies only card deliberate direct links and let you copy the address, while source citations stay as source badges.
- **System integration and extensions**: Authorized access to Calendar, Reminders, Notes, Contacts, and Maps; Messages are handed off as drafts for you to send. Supports MCP and plugins (GitHub repositories or local folders, with GitHub Release update checks, optional SHA-256 verification, and rollback), including [Feishu](https://github.com/Niall-Young/asky-plugin-lark) and [Orca](https://github.com/Niall-Young/asky-plugin-orca).
- **Native experience and privacy**: Follows system appearance and Reduce Motion, with Liquid Glass on macOS 26+. The brand color defaults to purple and can be switched to blue, green, red, pink, orange, or yellow in Settings › General › Appearance. Settings supports global search (`⌘F`), grouped sidebar navigation, and versioned JSON configuration export and import restore in Settings › General › Configuration Backup (with overwrite/merge modes and automatic rollback on failure, excluding Keychain API keys and local permission bookmarks). The interface is available in Simplified Chinese, Traditional Chinese, English, Japanese, Korean, Spanish, French, and Portuguese. No user data is uploaded to author servers; API keys stay in Keychain. See the [Privacy Policy](PRIVACY.md) for data handling when using models or external tools.

<details>
<summary><b>Web research and AI images</b></summary>

Web search calls the anonymous Parallel / Exa / Keenable / AnySearch remote tools (with content-farm demotion and normalized URL deduplication), with no browser, extra installation, API key, or developer-paid account required. Parallel is primary and the other providers rotate and fail over automatically; the runtime handles failure backoff and rate limits, coalesces duplicate requests, and reuses a short-lived cache. Page reading runs local-first (with dedicated parsers for WeChat Official Accounts, X/Twitter (full author threads, quotes, `unified_card` media/links, and rich Draft.js Articles), GitHub, arXiv / ar5iv / HuggingFace Papers, Xiaohongshu (anonymous `window.__INITIAL_STATE__` extraction across `xhslink.*` redirects), and Xiaoyuzhou podcasts, plus MathML / KaTeX / MathJax to LaTeX conversion, Schema.org fallback, GB18030 / UTF-16 decoding, transparent gzip/deflate decompression, and local BM25 passage extraction/pagination), falling back to those remote providers plus Jina Reader on anti-bot walls or JS shells — with no cookies, no script execution, and no switch to paid access.

The AI adds photos when they help explain places, people, animals, plants, or visual comparisons. Images are extracted from public pages with sources attached; text-only tasks get no decorative images. Before publishing, the runtime checks that each image comes from an actual tool result or a user-provided URL and removes unverified or unloadable photos. Clicking a thumbnail opens a dedicated glass preview window with options to download the original or open the source page. Relevance still depends on the available candidates and model selection.

</details>

### Installation and Setup

Requires **macOS 14+ (Sonoma)** and **Apple Silicon**.

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

Or download the DMG from [Releases](https://github.com/Niall-Young/Asky/releases) and drag `Asky.app` into Applications. In-app automatic updates are enabled by default and can be managed in Settings › About › Software Update; before installing, Asky verifies the ZIP against its SHA-256 checksum file and checks the developer team signature.

Once launched, Asky stays in the menu bar. Finish initial setup in Settings as needed:

1. Open Quick Search, Clipboard History, and AI Assistant from the menu bar icon or global shortcuts.
2. Automatic pasting, window search, application menu search, and window tiling require Accessibility access. Click **Grant Access** in Settings › System Permissions. In System Settings, drag the **Asky.app** card at the top of the right pane into the permissions list below and turn on Asky.
3. Confirm or record global shortcuts in Settings › Shortcuts (key combinations, or double-tapping `⌃` / `⌥` / `⇧` / `⌘`).
4. To use AI, enter your API key in Settings › Intelligence › Model Configuration, or configure an OpenAI-compatible Base URL and model name.

Change the interface language in Settings › General › App language; it takes effect after restart. Search, clipboard, and preview work without a model. Calendar, Reminders, Notes, and other system integrations request authorization on first use. The Agent requires neither Node.js nor Pi; only legacy JavaScript plugins need local Node.js 22+, as described in the [plugin guide](docs/plugins.md).

### Common Shortcuts

`⌃` Control · `⌥` Option · `⇧` Shift · `⌘` Command.

| Feature | Trigger / Shortcut |
| --- | --- |
| Quick search | Menu bar icon or global shortcut (default `⌥Space`, customizable); `Return` to open a result |
| Search windows | `⌃⇧W`, menu bar icon, or `sw` in the launcher; `Esc` to close |
| Search app menus | Type `menu` in the launcher, or bind a global shortcut in Settings › Shortcuts, to search and trigger menu bar commands of the frontmost app |
| Window sorting and actions | Results sort by recency with minimized windows last; `⇧←` / `⇧→` move across displays while skipping full-screen displays; `⌃⇧M` minimize, `⌃⇧H` hide app, `⌃⇧Q` quit app |
| Window tiling | Install and enable Window Management to use global shortcuts (including Rectangle / Magnet and Spectacle presets), search tiling commands in the launcher, or tile the selected window in Window Search via shortcuts or `⌘K` |
| Clipboard history | `⌃⇧C`; `Return` to paste, `⌥Return` to paste and keep the window open, `⌘Return` to copy, `⌘F` to reveal local files in Finder |
| Quick preview | Select an image, video, PDF, DOCX/RTF, Markdown document, text file, clipboard text entry, or source file in Quick Search or Clipboard History and press `⌃Space`; press it again or press `Esc` to close |
| AI conversation | `⌃⇧A` |
| Category search | `app ` / `file ` / `ql ` / `sc ` (apps / files / quick links / shortcuts) |
| Folder browsing | Select a folder and press `Tab` |
| Move display / color picker / calculation history | `prev`, `next` / `co` / `calc`, then Return |
| Web search / terminal command | `go keyword`, `yt keyword` / `> pwd` |
| Action menu / Settings | `⌘K` / `⌘,` (when the window is focused) |

Customize triggers in Settings › Commands & Aliases. For supported items, Quick Preview and its current shortcut appear at the top of the More menu (`⌘K`). Source files are syntax-highlighted by language.

If macOS uses `⌃Space` to switch input sources, Asky handles the shortcut first when a preview is available. You can also change Quick Preview for Files and Applications and Clipboard History in Settings › Shortcuts.

#### URL Scheme (`asky://`)

Invoke Asky directly from `open`, Apple Shortcuts, or external links:

| URL | Behavior |
| --- | --- |
| `asky://search` / `asky://search?q=swift` | Open Quick Search with an optional prefilled query (terminal prefix `>` is blocked) |
| `asky://clipboard` / `asky://clipboard?q=hello` | Open Clipboard History with an optional prefilled search term |
| `asky://windows` / `asky://windows?q=Xcode` | Open Window Search with an optional prefilled search term |
| `asky://chat` / `asky://chat?prompt=hello&new=1` | Open AI Chat and prefill the composer without auto-sending (optional `new=1` starts a fresh conversation) |
| `asky://settings/<tab>` | Open Settings at `general`, `shortcuts`, `search`, `commands`, `clipboard`, `terminal`, `plugins` (also `extensions`), `model`, `agent`, `dataAndMCP`, `permissions`, or `about` |
| `asky://color-picker` | Launch the screen color picker |

### Development

Requires Xcode with **Swift 6.2+** and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). Run from the repository root:

```sh
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
open build/DerivedData/Build/Products/Debug/Asky.app
```

If Swift Package resolution fails on the network, add `-skipPackageUpdates` to the `xcodebuild` command.

Core checks:

```sh
./scripts/check.sh
```

Or run step by step:

```sh
python3 scripts/check-repo-rules.py
(cd MCPBridge && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build)
(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)
```

Image strip parsing regression: `python3 App/Tests/run-agent-reply-regression.py --image-gallery` (build Debug first); add `--preview` to open a four-image carousel for interaction checks.

See the [Development and Release Guide](docs/development.md) for UI regressions, Debug previews, and signing and packaging. Testing on macOS 14/15 hardware is still pending.

| Directory | Responsibility |
| --- | --- |
| `App/` | SwiftUI / AppKit interface and interactions |
| `Packages/KulaCore/` | Core logic, native Agent, and unified system access through `ToolService` |
| `MCPBridge/` | Native MCP bridge |
| `PluginSupport/` | Legacy JavaScript plugin compatibility scripts |

[Development and Release Guide](docs/development.md) · [Plugins](docs/plugins.md)

### Contributing

Issues and pull requests are welcome. Include your Asky and macOS versions, reproduction steps, and expected behavior when reporting a problem, and read the [contributing guide](CONTRIBUTING.md) before submitting a change.

### License

Distributed under the [MIT License](LICENSE). Third-party dependencies retain their respective licenses.

[中文](#中文) · [Back to top](#asky)
