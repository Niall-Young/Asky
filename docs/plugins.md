# Asky 插件开发与使用指南

Asky 主应用内置轻量级插件宿主，不随包捆绑具体插件实现；官方与第三方插件使用同一套安装、更新、启停与执行机制。插件提供**启动器命令**或由 Asky 执行的**系统功能规则**，无需配置 AI 模型。

> **安全边界**：API v1 / v2 插件属于用户主动安装的可信本机代码，运行在当前用户权限下，**不提供系统沙箱**；进程隔离用于生命周期管理与凭据隔离（模型 API Key 不会传入插件环境）。API v3 官方系统插件仅包含纯 JSON 规则，不含任何可执行文件。

---

## 目录

- [1. 插件类型总览](#1-插件类型总览)
- [2. 官方插件列表](#2-官方插件列表)
- [3. 快速开始（API v2 原生插件）](#3-快速开始api-v2-原生插件)
- [4. 清单规范（`asky-plugin.json`）](#4-清单规范asky-pluginjson)
- [5. 启动器命令扩展（`commands`）](#5-启动器命令扩展commands)
- [6. 运行时协议（API v2）](#6-运行时协议api-v2)
- [7. 发布、安装与生命周期](#7-发布安装与生命周期)
- [8. API v3 官方系统插件与宿主规范](#8-api-v3-官方系统插件与宿主规范)
- [9. 旧版兼容（API v1）](#9-旧版兼容api-v1)

---

## 1. 插件类型总览

交互式插件从 [Plugin SDK 开发指南](plugin-ui.md) 开始。v4 可以只提供静态 JSON，或通过 TypeScript 组合原生组件。宿主负责设置、快捷键、授权及原生渲染。

| API 版本 | 运行形式 | 适用场景 | 依赖要求 | 推荐程度 |
| --- | --- | --- | --- | --- |
| **API v4** | JSON 或编译后的 JavaScript | 本地工具、列表、详情和表单 | 用户无需安装 Node.js | 新交互插件 |
| **API v2** | 原生可执行文件（Swift 等） | 启动器功能插件 | 无（零 Node / 编译器依赖） | **推荐** |
| **API v3** | 纯数据规则包（`rules.json`） | 官方系统功能模块（宿主原生渲染与执行） | 无（不含代码，无需代码签名） | 仅限官方系统插件 |
| **API v1** | JavaScript / ESM 模块 | 旧版插件兼容 | 本机 Node.js 22+（缺省时仅该插件不可用） | 仅作兼容，新插件请用 v4 或 v2 |

---

## 2. 官方插件列表

在 **设置 › 插件** 中，官方插件带有「官方」标签，用户可按需一键安装、更新、回退或卸载。官方身份由 Asky 内的精确仓库白名单判定，不信任插件自行声明。

| 插件 | API | 说明 | 仓库 |
| --- | --- | --- | --- |
| **文本片段** | v3 | 在启动器中搜索、创建和编辑动态模板，支持关键词展开和单条片段快捷键 | [Niall-Young/asky-plugin-snippets](https://github.com/Niall-Young/asky-plugin-snippets) |
| **屏幕取色** | v3 | 用 `co` 取色并复制色值，用 `coh` 搜索取色历史 | [Niall-Young/asky-plugin-color-picker](https://github.com/Niall-Young/asky-plugin-color-picker) |
| **Browser Search** | v3 | 搜索浏览器书签（`bm`）和已打开的标签页（`st`） | [Niall-Young/asky-plugin-chrome](https://github.com/Niall-Young/asky-plugin-chrome) |
| **窗口管理** | v3 | 37 项窗口分屏操作、默认别名与检索词、窗口菜单顺序及多窗口场景（Rooms） | [Niall-Young/asky-plugin-window-management](https://github.com/Niall-Young/asky-plugin-window-management) |
| **系统动作** | v3 | macOS 常用系统动作清单、检索词与默认别名 | [Niall-Young/asky-plugin-system-actions](https://github.com/Niall-Young/asky-plugin-system-actions) |

> 要让 AI 使用本机命令行工具，可在 **设置 › AI 能力** 中授权对应命令（如 `lark-cli`、`orca`），并按需添加本机技能目录。

### 插件快捷键冲突

为分屏指令、多窗口场景或文本片段录制全局快捷键时，Asky 会提示占用组合键的操作，并保留原绑定。只有使用场景互不重叠的应用内操作可以共用快捷键。

套用窗口管理预设时，Asky 会跳过冲突项并显示数量。例如，Spectacle 的「居中」和默认的「复制文件路径」都使用 `⌥⌘C`。保留默认设置时，套用预设会跳过「居中」。如果想用这个组合键居中窗口，可以先在「设置 › 快捷键」修改「复制文件路径」，再套用预设。

### 屏幕取色与 Browser Search

从内置版本升级后，请在「设置 › 插件」中安装并启用所需插件。原有关键词、快捷键和单条命令开关将继续生效。屏幕取色支持 `asky://color-picker`，取消时保留原剪贴板内容。

在「设置 › 屏幕取色」中选择默认色值格式（HEX、RGB、RGBA、HSL 或 HSLA）。取色后按该格式复制，历史列表也按该格式显示。已有记录会随设置切换格式。

输入 `coh` 后按回车，或直接输入 `coh ff9317`。历史只保存通过 Asky 取到的最近 200 种颜色，重复取色会更新排序。可用任一支持的格式搜索。选中颜色后按回车复制，或在「更多」中选择其他格式、删除记录。清空取色历史不会删除剪贴板记录。

#### Browser Search

启用插件和「数据来源 › Chrome 标签与书签」后，在「设置 › 功能 › Browser Search」选择浏览器。默认只选中 Chrome。主搜索匹配普通窗口中的标签页，`st` 加空格可单独搜索标签页，`bm` 加空格可搜索书签。结果显示来源浏览器，回车在原浏览器打开书签或切换标签页。

点击每个浏览器旁的「授权书签」选择对应目录。授权与浏览器选择仅保存在本机。书签和标签页可分别使用。

| 浏览器 | 书签目录 | 标签页 |
| --- | --- | --- |
| Chrome | `~/Library/Application Support/Google/Chrome` | 首次使用时允许 macOS 自动化 |
| Safari | `~/Library/Safari` 中的 `Bookmarks.plist` | 点「标签页扩展」，在 Safari 中启用 Asky Browser Search |
| Dia | `~/Library/Application Support/Dia/User Data` | 点「标签页扩展」注册本机通信程序。在 Dia 的扩展管理页打开开发者模式，选择加载已解压的扩展，选取访达中显示的 `DiaExtension` 文件夹 |
| ego(lite) | `~/Library/Application Support/Citro Labs/ego lite` | 首次使用时允许 macOS 自动化 |

Safari 和 Dia 扩展仅返回普通网页标签页，排除隐私窗口。扩展通过本机通信响应查询和切换请求。移动 Asky 后请在 Dia 一行重新点击「标签页扩展」以更新程序路径。AI 和 MCP 的浏览器工具仍限 Chrome。

停用插件或关闭数据来源后，Asky 停止浏览器搜索与链接补全，隐藏相关 AI 标签，并停止向 AI 和 MCP 提供 Chrome 工具。直接输入网址、`link` 和 Quicklinks 仍可使用。

### 使用文本片段

启用「文本片段」后，在启动器输入「片段」或 `snippet` 就能找到三个指令。在「设置 › 文本片段 › 指令」中可以分别修改关键词和全局快捷键。

- **搜索文本片段**（`sn`）按空格后，可按名称、关键词、正文或拼音筛选。左侧列出匹配的片段，右侧显示模板原文。
- **新建文本片段**（`snc`）按回车直接打开编辑器。选中的文字会填入正文，原应用无法提供选区时正文留空。
- **管理文本片段**（`snm`）按回车打开文本片段设置，可管理已停用的片段。

| 操作 | 默认快捷键 |
| --- | --- |
| 粘贴到原输入位置，无可用输入位置时复制 | ↵ |
| 仅复制展开结果 | ⌘↵ |
| 打开操作菜单 | ⌘K |
| 新建空白片段 / 编辑选中片段 | ⌘N / ⌘E |
| 确认后删除 | ⌃X |
| 在编辑器中保存 / 取消 | ⌘↵ / Esc |

在「设置 › 插件 › 文本片段」中可以为单个片段录制全局快捷键。全局关键词自动展开默认关闭，启用后需要辅助功能权限。

编辑时打开「插入占位符」，可搜索占位符名称、模板语法或已有片段的名称和关键词。按 ↑ / ↓ 选择，按回车插入，按 Esc 关闭菜单。比如以下片段会在使用时询问姓名和会议类型。

```text
你好，{argument name="姓名"}。
明天（{date offset="+1d" format="MM/dd"}）的{argument name="会议" options="设计评审, 需求评审"}请准时参加。
{cursor}
```

用 Tab 切换字段，↑ ↓ 选择选项，回车确认，Esc 取消。同名参数只需填写一次。`{argument name="称呼" default="大家"}` 使用默认值。

| 占位符 | 用途 |
| --- | --- |
| `{selection}` | 手动执行时原应用中可读取的选中文字 |
| `{clipboard}`、`{clipboard offset=1}` | 当前剪贴板文本、前一条文本历史。历史记录跳过图片和文件，缺失时展开为空 |
| `{date}`、`{time}`、`{datetime}`、`{day}` | 日期、时间、日期时间、星期。支持 `{time:HH:mm}` 和 `{time offset="+1h +30m"}` |
| `{uuid}`、`{cursor}` | 生成 UUID、指定插入后的光标位置 |
| `{snippet:邮件签名}` | 按名称或关键词嵌套其他片段 |
| `{selection \| trim \| uppercase}` | 按顺序处理文本，也支持 `lowercase`、`percent-encode`、`json-stringify` |

### AI 能力（技能与命令行工具）

- 技能目录默认包括 `~/.agents/skills`、`~/.codex/skills` 和 `~/.claude/skills`。Asky 只读取每个 `SKILL.md` 的 `name` 和 `description` 放进对话目录，AI 需要时调用 `skill_read` 读取全文或技能目录内的附带文件（路径限制在该技能目录内）。
- 每个授权的命令会生成一个 `cli_<命令名>` 工具，参数按 argv 数组传入，不经过 shell，不支持管道、重定向和通配符。默认工作目录为用户主目录，默认超时 120 秒，最长 600 秒，输出超过 32 KB 会截断。
- 确认方式：「每次确认」对应 `always`；「明确要求时直接运行」对应 `explicitDirectOtherwiseConfirm`；「始终直接运行」按只读工具处理，只适合确定不会修改数据的命令。
- 这些工具只向 Asky 自己的 AI 开放，启动器和外部 MCP 实例都无法调用。

## 3. 快速开始（API v2 原生插件）

仓库内置两个可运行的 API v2 示例（应用不会自动安装示例）：

- **[text-tools](../examples/plugins/text-tools/asky-plugin.json)**：纯启动器功能插件（URL 编解码、Base64、UUID），含编译脚本 [build.sh](../examples/plugins/text-tools/build.sh) 与源码 [main.swift](../examples/plugins/text-tools/main.swift)。
- **[native-echo](../examples/plugins/native-echo/asky-plugin.json)**：最小单文件回显插件，见 [main.swift](../examples/plugins/native-echo/main.swift)。

### 最小目录结构

```text
my-plugin/
├── asky-plugin.json     # 插件清单（必需）
├── my-plugin            # 编译好的 macOS 可执行文件（须保留 +x 权限位）
└── assets/icon.png      # 可选的插件 LOGO，40–512 px 正方形 PNG
```

### 编译与本地调试

1. **编译可执行文件**（推荐为 macOS arm64 编译并签名，发布仓库前提交产物或打进 GitHub Release ZIP，**不要**指望用户设备现场编译）：

   ```sh
   xcrun swiftc -O -target arm64-apple-macosx14.0 main.swift -o my-plugin
   codesign --force --sign - my-plugin
   ```

2. **本地安装调试**：打开 **设置 › 插件 › 添加功能插件 › 本地文件夹**，选择包含 `asky-plugin.json` 的目录并启用插件。
3. **热更新与排障**：修改代码并重新编译后，点击插件卡片右下角的 **更新** 即可从原本地目录重新同步。运行期 `stderr` 诊断日志保存在插件安装目录的 `execution.log` 中（可在更多菜单点击「在访达中显示」快速定位）。

---

## 4. 清单规范（`asky-plugin.json`）

API v2 与 API v1 共用同一套清单结构。完整示例：

```json
{
  "id": "text_tools",
  "name": "Text Tools",
  "version": "1.0.1",
  "apiVersion": 2,
  "entry": "text-tools",
  "icon": "assets/icon.png",
  "configuration": [
    {
      "key": "cli_path",
      "label": "CLI Path",
      "type": "path",
      "required": false,
      "defaultValue": "example"
    }
  ],
  "tools": [
    {
      "name": "transform",
      "description": "Encode and decode text",
      "effect": "read",
      "confirmation": "never",
      "timeoutSeconds": 20,
      "inputSchema": {
        "type": "object",
        "properties": {
          "text": { "type": "string" }
        },
        "required": ["text"],
        "additionalProperties": false
      }
    }
  ],
  "commands": [
    {
      "name": "text",
      "title": "Text Tools",
      "subtitle": "URL / Base64 编解码",
      "keyword": "text",
      "tool": "transform",
      "mode": "search",
      "queryArgument": "text"
    }
  ]
}
```

### 顶层字段与校验规则

| 字段 | 必需 | 说明与约束 |
| --- | --- | --- |
| `id` | 是 | 插件唯一标识，匹配 `^[a-z][a-z0-9_-]{0,63}$` |
| `name` | 是 | 非空展示名称 |
| `version` | 是 | 非空语义化版本号 |
| `apiVersion` | 是 | `4`（[原生 UI](plugin-ui.md)）、`2`（原生可执行）、`1`（旧版 JS）或 `3`（仅限官方系统插件） |
| `entry` | 是 | 插件目录内的普通文件相对路径；API v2 必须具有可执行权限位 |
| `icon` | 否 | 插件 LOGO，如 `assets/icon.png`。仅限 `assets/` 下的正方形 PNG，边长 40–512 px，最大 **2 MiB**。文件名主体仅用英文字母、数字、下划线和短横线。设置里的插件卡片去除透明留白，将图案等比居中显示在 **28 × 28 pt** 内。图标缺失、不可读、全透明或不合规格时使用对应的官方图标或默认拼图 |
| `configuration` | 否 | 设置页渲染的表单配置项数组，`key` 不可重复 |
| `tools` | 是 | 工具定义数组（v1/v2 至少 1 项），`name` 不可重复 |
| `commands` | v1/v2 必需 | 启动器命令入口数组，**1–64 项**，`name` 不可重复 |

> **文件与体积限制**：清单文件 `asky-plugin.json` 上限 **128 KiB**。ZIP 下载上限为 32 MiB，解压后总量最多 128 MiB，最多 16,384 个条目。ZIP 只接受普通文件和目录。本地目录、克隆仓库与安装依赖后的文件树也受总量及条目数限制，符号链接必须是指向包内的相对路径。`entry` 和 `icon` 均不允许绝对路径、符号链接逃逸或目录外路径。

### 配置字段（`configuration`）

每项包含：`key`（同 `id` 命名规则）、`label`、`type`、可选 `required`、`defaultValue`、`options`。

- `type` 支持：`text`、`path`、`boolean`、`enum`（为 `enum` 时 `options` 不能为空）。
- 当任一 `required: true` 字段尚未配置或为空字符串时，宿主不会暴露该插件的启动器命令。

### 工具定义（`tools`）

| 字段 | 必需 | 说明 |
| --- | --- | --- |
| `name` | 是 | 插件内唯一工具名（同 `id` 命名规则），仅供该插件的启动器命令调用 |
| `description` | 是 | 工具描述 |
| `inputSchema` | 是 | 顶层 `type` 必须为 `"object"` 的 JSON Schema |
| `effect` | 是 | `"read"` 或 `"write"` |
| `confirmation` | 是 | 见下表确认策略；`effect: "write"` 时**禁止**设为 `"never"` |
| `timeoutSeconds` | 否 | 单次调用总超时，默认 `20` 秒，合法范围 `1–240` 秒 |

**确认策略（`confirmation`）**：
- `never`：仅适用于 `read` 工具，直接执行。
- `always`：每次调用均需用户确认。
- `createDirectOtherwiseConfirm`：创建类直通（当前插件写工具统一按 `handoff` 分类，因此也会触发确认）。
- `explicitDirectOtherwiseConfirm`：用户明确执行启动器命令时可直接运行，其他情况需要确认。

**`inputSchema` 校验子集**：宿主在执行前统一校验参数，支持 `type`（`object`、`array`、`string`、`boolean`、`number`、`integer`、`null`）、`required`、`properties`、`additionalProperties`、`enum`、`minLength`、`maxLength` 与数组 `items`，不实现完整 JSON Schema 方言。

---

## 5. 启动器命令扩展（`commands`）

每个启动器命令都要绑定一个 `tools` 中的工具，沿用该工具的权限与确认策略。AI 和外部 MCP 无法直接调用插件工具。

旧版 v1/v2 插件声明的 `agentVisible` 和 `instructions` 不再生效。含启动器命令的插件保留原有命令。仅提供 AI 工具的插件无法安装，已有记录和文件保留在本机，不再列出或检查更新。

### 命令字段

| 字段 | 必需 | 说明 |
| --- | --- | --- |
| `name` | 是 | 插件内唯一命令标识（同 `id` 命名规则） |
| `title` | 是 | 启动器中展示的入口标题（非空） |
| `subtitle` | 否 | 辅助描述 |
| `commands[].icon` | 否 | [MingCute 公开名](plugin-icons.md)，例如 `bookmark`。命令不能指定图片路径 |
| `commands[].iconColor` | 否 | 命令底色，默认 `blue`。也可用 `orange`、`cyan`、`green`、`teal`、`pink`、`indigo`、`purple`、`red`。仅对命令图标生效 |
| `keyword` | 否 | 快捷触发词（同 `id` 命名规则）；仅在唯一且不与内置指令/网页指令/别名冲突时支持 `触发词 + 空格` 直入，否则仍可按标题搜索 |
| `tool` | 是 | 引用同一清单中某个工具的 `name` |
| `mode` | 是 | `"search"` 或 `"action"` |
| `queryArgument` | 否 | 接收启动器输入文本的字符串参数名；省略时传 `{}`。工具不得声明除此参数外的其他 `required` 字段，也不得使用宿主保留确认字段名 |

- **`mode: "search"`**：引用的工具必须是 `effect: "read"`。进入命令后随输入实时查询（150 ms 防抖，自动取消旧请求并丢弃过期结果，空输入也会触发查询），最多渲染前 **200** 项。
- **`mode: "action"`**：未声明 `queryArgument` 时选中即刻执行；声明后进入输入模式，编辑完毕按回车执行。
- **交互约定**：`Esc` 返回普通搜索并保留输入，空输入按退格退出；隐藏窗口时取消未完成的调用并清理临时结果（不撤销已完成的外部操作）。

### 插件图标

v1、v2 和 [v4](plugin-ui.md) 命令共用图标字段。[本地收藏](../examples/plugins/bookmarks/asky-plugin.json) 在清单顶层指定 `"icon": "assets/logo.png"`，在命令中指定 `"icon": "bookmark", "iconColor": "orange"`。宿主按原色显示 LOGO，保留透明区域，不加底板或裁切。

| 位置 | 显示顺序 |
| --- | --- |
| 启动器命令行、插件搜索栏、表单标题、命令快捷键行 | 命令图标 → 插件 LOGO → 通用插件图标 |
| 设置中的插件列表、AI 能力中的插件来源 | 插件 LOGO → 通用插件图标 |
| v4 列表和网格条目 | `item.icon` → 留空 |

SDK 在检查和打包时拒绝无效的 LOGO、图标名和底色。宿主遇到不认识的名称时忽略对应字段，底色回退到蓝色，LOGO 缺失、格式错误或越界时跳过图片，插件仍可使用。内置命令保留专属图标。

### 返回数据格式

启动器命令通过工具结果 `value` 返回原生展示数据（宿主不会渲染或执行 HTML、脚本或任意窗口视图）：

```json
{
  "items": [
    {
      "id": "encoded",
      "title": "hello%20world",
      "subtitle": "URL Encode",
      "copy": "hello%20world"
    },
    {
      "id": "site",
      "title": "Example",
      "url": "https://example.com"
    }
  ]
}
```

或返回单条可复制文本：

```json
{ "text": "550e8400-e29b-41d4-a716-446655440000" }
```

- 列表项 `id` 在当次结果中须唯一且非空，`title` 非空，`subtitle` 可选。
- `copy` 添加复制动作，`url` 添加打开链接动作（仅允许无凭据的 `http` / `https` URL）；同时存在时复制为主动作，打开位于 `⌘K` 菜单；均省略时仅展示。
- `items: []` 展示无匹配空状态；写命令仅在执行成功并通过回读核实后展示成功结果，未知结果展示待核实且不自动重放。

---

## 6. 运行时协议（API v2）

每次工具执行或回读，宿主启动一次 `entry` 进程，通过 `stdin` / `stdout` 交换 **换行分隔的单行 JSON（NDJSON）**。`stdout` 专用于协议帧，任何诊断日志请写往 `stderr`。

### 6.1 宿主请求（stdin 第一行）

```json
{
  "entry": "/path/to/plugins/<id>/<entry>",
  "tool": "transform",
  "arguments": { "text": "hello world" },
  "requestID": "uuid-string",
  "configuration": { "cli_path": "example" },
  "state": {},
  "inputSchema": { "type": "object", "properties": { "text": { "type": "string" } } },
  "readback": false,
  "output": null
}
```

### 6.2 插件最终结果（stdout）

- **成功**：
  ```json
  {"type":"result","value":{"text":"完成后的实际结果"}}
  ```
- **失败**：
  ```json
  {"type":"result","error":"错误说明","errorCode":"invalidArguments"}
  ```
  `errorCode` 为 `"invalidArguments"` 时映射为参数错误，其他值或省略均映射为 `adapterFailure`。

### 6.3 宿主 RPC（stdout → stdin 往返）

在输出最终 `result` 之前，插件可向宿主发起同步 RPC，并从 `stdin` 等待同 `id` 的响应帧（`id` 在单次调用内唯一）：

1. **持久化状态（`state`）**
   - 请求：`{"type":"rpc","id":1,"method":"state","value":{"checkpoint":"attempting"}}`
   - 响应：`{"id":1,"value":true}`（单插件状态 JSON 上限 **256 KiB**，超限返回错误帧）
2. **执行本机 CLI（`exec`）**
   - 请求：`{"type":"rpc","id":2,"method":"exec","executable":"orca","arguments":["status","--json"],"cwd":"/path","timeoutSeconds":20}`
   - 响应：`{"id":2,"value":{"stdout":"...","stderr":"...","exitCode":0}}`
   - 失败：`{"id":2,"error":"原因"}`
   - 参数以 argv 数组直接传递（不经 Shell 拼接）；`cwd` 省略时默认为插件安装目录；`timeoutSeconds` 默认 20 秒，范围 `1–120` 秒。

### 6.4 写操作幂等与回读（`readback`）

状态落盘与外部系统写入并非原子事务，写工具必须按以下约束实现：

1. 执行写入前，先用 `requestID` 通过 `state` RPC 保存“尝试前”检查点。
2. 当宿主以 `"readback": true`（附带先前 `output`，超时时为 `null`）再次调用时，**只核实外部真实状态，绝不重放写入**。
3. 核实成功则返回真实结果；无法核实时返回 `{"type":"result","value":null}`，宿主会标记为 `pendingVerification`。回读超时固定为 **20 秒**。

### 6.5 运行环境、限额与取消

- **环境变量**：仅传入 `HOME`、`TMPDIR`、`LANG` 及标准 `PATH`（`/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin`，可执行文件查找同时包含 `~/.local/bin`），**绝不传入模型 API Key**。
- **体积与日志**：单条协议帧与 CLI 单流（stdout/stderr）上限 **512 KiB**；插件 `stderr` 追加写入安装目录的 `execution.log`，调用间隙超过 **1 MiB** 自动截断清空。
- **并发与取消**：同一插件的调用串行执行，执行期间锁定版本与配置；取消或超时会先发 `SIGTERM` 并在 0.5 秒后升级 `SIGKILL` 回收整个子进程组，不会终止外部独立 Agent。

---

## 7. 发布、安装与生命周期

### 推荐发布方式（GitHub Release）

Asky 支持直接从**公开 GitHub HTTPS 仓库根目录**安装与检查更新（暂不支持私有仓库认证或子目录安装）：

1. 打包插件目录为 `.zip`（根目录直接包含 `asky-plugin.json`，或包裹在单层顶层目录内均可）。
2. 为压缩包生成同名 `.sha256` 校验文件（推荐），与 `.zip` 一并上传为 GitHub Release 资产。若存在多架构产物，建议文件名包含 `macos` 与 `arm64` / `universal` 以便宿主自动匹配。
3. **安装与回退链**：
   - 优先查询最新 GitHub Release（API 限流时自动回退公开 Release 页面）。
   - Release 附带 `.zip` 时直接通过 HTTPS 下载解压，**无需用户安装 Git**；若附带 `.sha256` 则强制校验，失败立即中止。
   - API v1 / v2 若 Release 无 `.zip`，则按该 tag 浅克隆；若仓库尚无 Release，则回退默认分支浅克隆（需本机 Git）。

### 设置页分类与生命周期

- **搜索**：在 **设置 › 插件** 中按名称、命令或关键词搜索，支持拼音匹配。
- **本地文件夹安装**：复制目录内容（自动忽略 `.git`、`.DS_Store`、`__MACOSX`）到应用数据目录的 `plugins/<id>/`，不修改也不在卸载时删除原目录。
- **静默检查更新**：进入设置 › 插件页自动检查已安装 GitHub 插件的新版本 Release，也可手动点击「检查更新」。版本低于或等于当前版本时不会覆盖已有回退快照。
- **原子切换与回退**：下载、校验（及 v1 依赖安装）全部在临时目录完成后再替换；更新前会等待当前调用与回读结束，成功后保留上一版本（`.previous`）支持一键回退。
- **启停与卸载**：新安装默认**停用**，需手动开启；更新与回退保留启停状态。涉及 v4 能力增加、执行类型或信任模型变化时需重新启用。卸载清除安装目录、回退版本、插件配置和插件本地状态，保留历史执行记录与交接状态，重新安装同 ID 后仍可查询旧交接。

---

## 8. API v3 官方系统插件与宿主规范

本节面向 Asky 主仓库维护者，说明官方系统插件（API v3）及宿主 UI 规范。

### API v3 规则包规范

- 仅允许与官方 GitHub 来源配对的系统插件 ID（`asky-snippets`、`asky-color-picker`、`asky-chrome`、`asky-window-management`、`asky-system-actions`）；本地调试可通过「添加 › 本地文件夹」安装对应 ID 目录。
- 清单固定使用 `apiVersion: 3`、`entry: "rules.json"`、`tools: []`，并省略 `commands`、`configuration`、`instructions`；`rules.json` 上限 **128 KiB**，纯数据读取，无法新增宿主未实现的系统操作。
- 规则包均不含可执行文件，无需 Apple 代码签名；未附带 Release ZIP 时直接从 GitHub 下载 tag 或 `main` 分支的源码 ZIP，无需本机 Git。
- 停用后立即撤销对应入口、快捷键、片段展开或系统动作服务，但保留已保存的片段、窗口场景（Rooms）、快捷键与别名；导入配置不会自动安装或开启插件。

| 插件 ID | 规则文件提供的数据 |
| --- | --- |
| `asky-snippets` | `formats`（`date` / `time` / `datetime` 格式）、`resultLimit`（1–40） |
| `asky-color-picker` | `commands.colorPicker` 与可选的 `commands.colorHistory` 各提供 `keyword` 和 `aliases`，旧包由宿主补充历史指令 |
| `asky-chrome` | `commands.bookmark` 与 `commands.tabs` 各自的 `keyword` 和 `aliases` |
| `asky-window-management` | `actions`（全量分屏指令及默认别名）、`discovery`（检索词）、`menu`（窗口菜单顺序） |
| `asky-system-actions` | `actions`（系统动作清单及默认别名）、`discovery`（检索词） |

**实网回归测试**（需先构建 Debug 应用）：

```sh
python3 App/Tests/run-settings-regression.py --plugin-tabs --system-plugins-live
python3 App/Tests/run-settings-regression.py --plugin-tabs --offscreen --command-plugins --live
```

第二条命令通过离屏插件页安装屏幕取色和 Browser Search。去掉 `--live` 可用本地测试包运行。

旧版文本片段规则仍可使用。2.0.0 起可通过 [API v4 文本片段绑定](plugin-ui.md#文本片段绑定) 声明双栏表单、扩展字段、索引、预览、快捷键和附加设置。该入口只接受经过校验的 JSON。

### 插件快捷键接入规范

API v3 规则包提供指令数据。Asky 宿主负责录制、保存和注册快捷键。新增插件快捷键时，遵守以下规则。

- 在 `ShortcutBindingID` 标识绑定，并接入 `ShortcutCoordinator.conflictingTitle`。录制、恢复默认和批量应用都要按键码与修饰键检查全局入口、应用菜单搜索、分屏、场景、快速操作、文本片段和应用内操作。排除正在编辑的绑定，应用内操作按 `LocalShortcutAction.overlaps` 判断作用域。
- 事件处理和校验共用等效组合键规则。例如，预览放大、缩小和重置使用默认键时还接受带 Shift 的组合。改绑后释放对应组合，恢复默认时同时检查两种按法。
- 分屏预设使用 `ShortcutCoordinator.windowPresetPlan` 生成变更清单，先排除冲突，再计算需要确认的替换项。保留跳过项的原绑定，确认后重新校验。只有预设内部的换键和经确认的替换可以移走已有分屏绑定。
- 启动、导入配置或重新启用插件时，在注册全局快捷键前检查应用内占用。冲突时保留配置，跳过注册，在对应设置项显示原因。系统注册失败也要反馈给用户。

完成 Debug 构建后，运行以下离屏回归，覆盖手动录入、预览缩放和批量预设。

```sh
python3 App/Tests/run-settings-regression.py --local-shortcuts --shortcut-conflicts
```

### 插件指令图标规范（宿主 UI）

插件公开名和配色维护在 `PluginSDK/plugin-icons.json`。修改后运行 `python3 scripts/generate-plugin-icons.py` 同步 Swift、TypeScript 和[预览](plugin-icons.md)。

设置页和启动器共用 `LauncherFunctionIcon`。内置命令根据命令 ID 选择图标，避免名称翻译、快捷词或多个命令共用同一个符号时发生错配。

- 从 Figma 的 Asky 命令图标板的 48×48 主组件导出透明 PNG，分别为 20×20 和 40×40 像素。通过插件 API 导出时，用 `exportAsync` 指定 `contentsOnly: true`，分别检查两档图片的四角是否透明，避免把画板背景一起导出。放入 `App/Assets.xcassets/LauncherCommands/Launcher-<命令 ID>.imageset` 对应的 Mac 1x、2x 槽位。组件名中 ID 的点号在资源名里写成短横线。
- 图标已包含圆角、底色和阴影，在 24×24 pt 的容器中按原色居中显示。启动器结果行将命令图标从 20×20 pt 放大到 21×21 pt，搜索栏和设置页保留 20×20 pt。避免叠加底板、裁切或着色。窗口分区与系统动作直接使用各自的 `id.rawValue`。
- 自选窗口场景符号及缺少专属资源的命令沿用 5 pt 圆角底板与 16 pt MingCute 图形。新增回退符号需登记在 `scripts/mingcute-icons.json` 并通过 `scripts/import-mingcute-icons.py` 导入。规则 E5 检查回退符号和圆角，禁止直接使用 `Image(systemName:)`。
- 构建 Debug 后运行 `python3 App/Tests/run-launcher-window-regression.py --command-artwork`，离屏检查命令映射、资源加载、图标边距和深浅色渲染。

---

## 9. 旧版兼容（API v1）

> 新插件可使用 [API v4](plugin-ui.md) 或 [API v2](#3-快速开始api-v2-原生插件)。Asky 已迁移至 Swift 原生 Agent，不再随包分发 Node / Pi。

- **运行环境**：由本机 Node.js 22+ 执行 `PluginSupport/plugin-runner.mjs` 加载入口；缺少 Node 时仅影响对应 v1 插件，不影响主应用与原生工具。
- **依赖安装**：不执行构建命令；存在 `dependencies` 时必须提供 `package-lock.json`，安装阶段执行 `npm ci --omit=dev --ignore-scripts --no-audit --no-fund`（不支持带安装脚本的依赖）。
- **最小入口示例**：

```js
export default {
  tools: {
    status: {
      async execute(args, context) {
        return await context.exec(context.configuration.cli_path, ['status', '--json']);
      },
      // 写工具还应实现 readback(args, context, output)，核实真实状态或返回 null
    }
  }
};
```

`context` 提供 `configuration`、`signal`（`AbortSignal`）、`requestID`、`state`、`await saveState(value)` 与 `await exec(executable, argv, { cwd?, timeoutSeconds? })`。`console.*` 输出重定向至插件目录的 `execution.log`。
