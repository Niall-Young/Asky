# Asky Plugin SDK · API v4

## 安装与开发

用户在设置的「插件」页选择本地文件夹或 GitHub 发布包，安装后手动启用。静态 JSON 由宿主读取。交互式插件由 macOS 自带的 JavaScriptCore 执行，用户无需安装 Node.js。

从 Asky 仓库根目录运行以下命令。开发工具需要 Node.js、npm 和 zip。

```sh
npm ci --prefix PluginSDK
PluginSDK/bin/asky-plugin.mjs create /tmp/asky-demo
PluginSDK/bin/asky-plugin.mjs check /tmp/asky-demo
PluginSDK/bin/asky-plugin.mjs build /tmp/asky-demo
PluginSDK/bin/asky-plugin.mjs dev /tmp/asky-demo
```

选择 `/tmp/asky-demo/build/package` 安装。开发模式监听文件变更并重建这个目录。使用插件卡片的本地更新操作重新加载。构建目录只放生成物。用 `pack` 生成 ZIP 和同名的 `.zip.sha256`，可以作为 GitHub Release 附件。

## 选择模板

- [常用符号](../examples/plugins/symbols)直接提供 JSON，支持搜索和复制。
- [海盐工作室](../examples/plugins/studio/src/index.tsx) 用虚构的拍摄项目展示列表、网格、详情、两种表单布局和全部 17 种输入字段。安装并启用后，在「设置 › 功能 › 海盐工作室」查看目录和 10 条页面命令。右上角的「配置」可更改团队名称、备注和排序。「新增项目」打开分行表单，悬停项目行并打开「更多操作」可编辑或删除项目。设置和启动器共用拍摄项目列表。在启动器输入 `studio` 和空格打开组件目录，也可以直接搜索「双栏编辑」等页面。在「新建项目」把交付张数改成 0 再保存可查看校验反馈。在「编辑邀请函」修改姓名可查看实时预览。
- [本地收藏](../examples/plugins/bookmarks/src/index.tsx)用 TSX 组合列表、详情、表单、操作和分类页面。支持筛选、编辑、删除确认、本地存储和配置。
- [计数器](../examples/plugins/counter/src/index.tsx) 演示无界面命令、菜单栏、网格和跨命令存储。
- [文本工具](../examples/plugins/text-tools)继续使用 v2 的原生进程，在需要本地可执行文件时参考它。

```sh
PluginSDK/bin/asky-plugin.mjs pack examples/plugins/symbols
PluginSDK/bin/asky-plugin.mjs pack examples/plugins/bookmarks
PluginSDK/bin/asky-plugin.mjs pack examples/plugins/studio
```

## 开发约定

清单以 [收藏插件](../examples/plugins/bookmarks/asky-plugin.json) 为准。保持插件 ID 和命令名稳定，使用 `apiVersion: 4`、`minimumHostAPI: 4`、`tools: []`。页面命令设置 `mode: "view"` 和 `tool: "ui"`。入口为根目录 JSON 或构建后的 `dist/plugin.js`。插件 LOGO 和命令图标分别使用[清单中的顶层和命令字段](plugins.md#插件图标)。

普通 API v4 插件安装后会出现在「设置 › 功能」，停用后仍可在此重新启用。从插件卡片选择「配置」也能进入同一页。Asky 为清单中的每条命令生成一行，显示名称、关键词、快捷键和启用状态。悬停在命令图标或名称上会显示 `subtitle`。设置搜索可以定位到命令或打开相应的配置弹窗。使用原生数据绑定的文本片段继续使用自己的设置页。

配置字段支持 `text`、`boolean`、`enum`。`defaultValue` 必须分别为字符串、布尔值或选项中的字符串。未配置的键可能返回 `undefined`。`group` 指定分组标题，`visibleWhen` 引用一个始终可见的布尔配置键。在插件设置页选择「配置」，修改字段后保存。可见的必填配置缺失时命令不会出现。根搜索与设置索引读取清单及主动声明的本地索引，全程不运行脚本。

复杂页面在 `src/index.tsx` 中默认导出同步函数，导入 `h` 和所需组件。函数接收 `command`、`query`、`selection`、`locale`、`settings`、`recordID`、`values` 和 `background`。首版使用自己的 TSX 工厂，支持的属性见 [SDK 类型](../PluginSDK/src/index.ts)。

| 接口 | 行为 |
|---|---|
| List、Grid、Item | 按插件提供的顺序显示，行 ID 必须唯一。列表可提供分组、右侧副标题和详情。网格支持 1 到 8 列。TSX 插件自行筛选，静态列表按标题和副标题筛选 |
| `item.icon` | 可选的[图标公开名](plugin-icons.md)，例如 `<Item id="a" title="设计稿" icon="folder" />`。列表左侧和多列网格标题上方显示 16 pt 单色图形，跟随主题，无底板。省略或宿主不认识时不占位。条目不支持 `iconColor` |
| Detail | 显示标题、文本与行内 Markdown，外部链接需声明打开操作。Detail 和 Item 可通过 metadata 声明信息行，每行有 label、value 和可选的 keycap |
| Form、Field | 支持 text、number、editor、toggle、select、choices、tags、password、file、folder 和下表中的日期时间字段。tags 用换行分隔。文件和目录选择器仅返回用户选择的路径。字段值按 ID 返回字符串，`toggle` 与设置中的布尔配置共用 macOS 小号原生开关，开启时使用 Asky 品牌色。表单开关返回字符串 `"true"` 或 `"false"`。首个操作为回调时用于提交表单，复制、打开和读取能力等操作不触发表单校验 |
| Action、ActionPanel | 当前行操作优先于页面操作。第一个是主操作，其余进入动作栏。confirm 指定确认内容。局部快捷键用 + 组合，必须包含 cmd 或 ctrl，可加 shift、alt。支持字母、数字、enter、space 等。宿主保留键优先。ActionPanel 的 title 可将右键菜单分为子菜单 |
| Navigation | push 和 pop 切换页面，保留上一页查询、选择位置和 useState。Esc 返回 |
| Storage | get 读取插件自己的 JSON 数据。set 允许在同步操作回调、无界面执行和已授权刷新中调用。每个插件最多 256 KiB，卸载时清除 |
| showToast、validationError | 显示操作结果或表单错误 |

清单最大 128 KiB。静态页和每个条目各支持最多 24 条 metadata。页面命令省略 `queryArgument`。宿主限制为 64 个命令、500 行结果、每组 32 个操作、64 个表单字段、16 层子页面、1 MiB 页面和 2 MiB 入口。单次脚本执行超时为 2 秒。每个会话独立计时。连接中断后再次渲染时从根页面恢复最近保存的插件数据，导航栈和未保存的脚本状态会重置。

## 受控表单和事件

普通创建表单直接在 `Form` 中放置字段。Asky 以设置中的卡片行排版，左侧是标题，右侧是控件。相邻字段共用一张卡片，`Group` 和 `Divider` 可划分卡片。需要同时编辑正文和属性时，在根部放置一个 `Columns`，内含两个 `Group`，沿用文本片段的双栏布局。两种表单底部的取消、询问 AI 和保存按钮均只显示文字和快捷键。

日期时间字段共用 AI 表单的日历、时间滚轮和起止选择器。值使用本地时间。可选空值保留为空字符串，提交时检查必填项、日期有效性和范围是否完整。

| 字段 | 默认格式示例 |
|---|---|
| `date`、`time`、`datetime` | `2026-12-18`、`14:30`、`2026-12-18 14:30` |
| `duration` | `30:00` 表示 30 分钟 |
| `date_range` | `2026-12-18 – 2026-12-19` |
| `time_range` | `14:30 – 15:30` |
| `datetime_range` | 同日用 `2026-12-18 14:30 – 15:30`，跨日时结束时间也带日期 |

时刻默认使用小时和分钟。需要秒时传入 `components={["hour", "minute", "second"]}`。时长默认使用分钟和秒，也可指定小时和分钟、时分秒或单个单位。

```tsx
import { h, Form, Group, Field, Action, Storage } from "@asky/sdk";
export default function Schedule() {
  return <Form title="新建日程">
    <Group id="event">
      <Field id="name" type="text" label="名称" required />
      <Field id="when" type="datetime_range" label="时间" required />
    </Group>
    <Action title="保存" onAction={values => Storage.set("event", values)} />
  </Form>;
}
```

每个节点都有独立、稳定的 ID。深度最多 6 层，节点总数最多 64 个。`Preview`、`Description`、`Divider` 是只读节点。`editor` 的 `tokens` 会生成可搜索的插入菜单。

```tsx
import { h, Columns, Group, Form, Field, Preview, Action, Storage, useState, validationError } from "@asky/sdk";
export default function Editor() {
  const [text, setText] = useState(Storage.get<string>("body", ""));
  return <Form title="编辑">
    <Columns id="columns">
      <Group id="left">
        <Field id="body" type="editor" label="正文" autoFocus value={text} onChange={setText} />
      </Group>
      <Group id="right"><Preview id="preview" label="预览" text={text} /></Group>
    </Columns>
    <Action title="保存" onAction={values => {
      if (!values.body.trim()) return validationError("请填写正文", "body");
      Storage.set("body", values.body);
    }} />
  </Form>;
}
```

`initial` 只初始化一次。`value` 由脚本控制，`onChange` 接收字段新值和当前表单快照。连续编辑时合并等待中的同字段事件，提交等待最新结果。`focusField(id)` 请求焦点。`validationError(message, id)` 可以定位错误字段。

## 首页搜索与快捷键

在脚本页面命令中声明 `"indexKey": "items"`，用 `Storage.set("items", records)` 保存数组。每条记录提供唯一的 `id` 和 `title` 或 `name`。ID 使用 1 至 96 个 ASCII 字母、数字、下划线或短横线。每个插件最多生成 500 条索引记录，标题最长 200 个字符。避免索引密码等敏感数据。

记录可以单独搜索、配置关键词和快捷键、复制命令链接。通过记录打开时 `command` 保持原命令名，`recordID` 指向目标。停用父命令时一起隐藏。记录删除后相应的链接失效。

### 在设置中管理记录

在清单顶层声明一个 `settingsList`，让 Asky 在插件设置页显示「新增」按钮、记录列表和每行的编辑与删除菜单。完整示例见[海盐工作室清单](../examples/plugins/studio/asky-plugin.json)。

- `command` 指向一条声明了 `indexKey` 的脚本页面命令。这个键由该命令独占，设置页和脚本读取同一个 `Storage` 数组。
- `title`、`createTitle`、`editTitle` 分别指定分组标题、新增和编辑操作的名称。
- `fields` 沿用配置字段的 `text`、`enum`、`boolean`、`visibleWhen` 和 `required`。必须包含始终显示的文本字段 `title`。可用 `subtitle` 显示第二行。Asky 为新记录生成 `id`，字段不能使用该键。
- 可选的 `initialItems` 仅在存储键缺失时提供初始记录。每条都要有唯一的 `id` 和非空的 `title`。清空列表时保存空数组。
- 保存时 Asky 保留记录里未声明的属性、其他记录和草稿。若同一条记录已被另一处修改，需重新打开编辑。

## 无界面与菜单栏命令

- `no-view` 由用户执行，可写入本插件存储并以 `showToast` 返回结果。执行时仍需返回合法页面，宿主不会自动执行页面中的操作。
- `menu-bar` 可以像页面命令一样打开。用户在插件设置页的「指令与快捷键」中启用菜单栏显示后，Asky 取页面的 `title` 作为按钮文字，点击打开插件。
- 两者可在清单中声明 `interval`，范围为 60 到 86400 秒。定时刷新需用户开启。后台调用的 `background` 为 true。关闭插件、关闭选项或卸载后停止。前台正在编辑同一插件时跳过本轮定时刷新。未设置间隔的菜单栏命令会等到空闲再执行首次刷新。过期状态不能覆盖更新的数据。

## 能力和边界

- copy、open 和 paste 操作需要字符串 `value`。回调和读取能力使用 `onAction`，不能同时提供 `value`。open 只接受不含账号密码的 HTTP 或 HTTPS 链接。
- 粘贴需要声明 `capabilities: ["paste"]`，并通过 paste 操作触发。剪贴板读取需声明 `clipboard.read`，通过同名 Action 获得用户确认后在回调的 `values.clipboard` 中读取。
- 新能力或静态包切换到脚本包会要求重新启用。脚本运行在独立的沙箱 XPC 服务中。SDK 不提供网络、任意文件、Shell、模型密钥、其他插件数据或直接调用系统功能的接口。
- `selection.read`、`application.read` 和 `clipboard.history` 各自需要清单声明及同名 Action。用户逐次确认后，回调通过 `values.selection`、`values.application` 或 `values.clipboard` 取得选中文字、粘贴目标应用名或一条历史文本。读取结果只传给这一次操作的回调，不会写入页面的 `Context.values`。历史记录的 `offset` 为 1 至 20。`paste` 可用 `cursor` 指定粘贴后光标在文本中的字符位置，以 Swift 字符计数。
- 文件和文件夹控件会将用户明确选取的路径传给插件，脚本没有直接访问该路径的文件系统接口。不要在日志或索引中保存密码和选中内容。

## 文本片段绑定

官方 `asky-snippets` 的 API v4 清单使用 `binding: "snippets"`、`entry: "rules.json"`、`tools: []`。只接受匹配的官方仓库或用户明确选取的本地目录。拒绝脚本入口、工具、额外能力以及脚本命令。原有 v3 规则包可继续运行。

`interface.form` 与 TSX 表单使用相同的原生节点。保留 `content`、`name`、`keyword`、`enabled` 四个原生绑定，其余字段使用 `extra.` 前缀。例如在属性组中加入下面的字段。

```json
{"id":"extra.team","type":"text","label":"团队"}
```

将 `extra.team` 添加到 `interface.searchFields`，在 `interface.metadata` 追加 `{"source":"extra.team","label":"团队"}`，即可参与搜索和详情展示。`subtitle` 指向行副标题的数据源。`settingsFields` 声明附加设置，`visibleWhen` 可按开关控制预览和扩展字段。`promptStyle` 可用 choices 或 select。`shortcuts` 按操作名指定局部组合键。

额外字段与片段一起保存和备份。切换布局或回退到旧规则后数据保留。原生服务继续处理模板展开、逐条热键、询问 AI、权限、监听和粘贴。此绑定不会把片段库传给 JavaScript。

## 给插件作者与编程助手

先在独立目录创建模板，选择现有组件和操作。所有页面逻辑留在插件仓库。保持稳定的行 ID，直接在操作回调中完成校验和状态更新。不要依赖浏览器、Node 全局对象、DOM、HTML、CSS 或远程资源。通用组件不足时记录缺失能力，避免添加识别具体第三方插件 ID 的宿主分支。

```sh
npm --prefix PluginSDK test
App/Tests/run-plugin-runtime-regression.sh
python3 App/Tests/run-launcher-window-regression.py --plugin-ui
```

运行最后一项前可将 `ASKY_SNIPPET_PACKAGE` 指向包含清单和规则的文本片段 2.0.0 包目录，额外测试 v3 升级、字段保存、搜索和回退。后两项使用已构建的 Debug 产品。通过 ASKY_DERIVED_DATA 指向独立测试构建。测试在临时目录安装插件，使用后台进程和离屏渲染。
