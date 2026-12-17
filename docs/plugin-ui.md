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
- [本地收藏](../examples/plugins/bookmarks/src/index.tsx)用 TSX 组合列表、详情、表单、操作和分类页面。支持筛选、编辑、删除确认、本地存储和配置。
- [文本工具](../examples/plugins/text-tools)继续使用 v2 的原生进程，在需要本地可执行文件时参考它。

```sh
PluginSDK/bin/asky-plugin.mjs pack examples/plugins/symbols
PluginSDK/bin/asky-plugin.mjs pack examples/plugins/bookmarks
```

## 开发约定

清单以 [收藏插件](../examples/plugins/bookmarks/asky-plugin.json) 为准。保持插件 ID 和命令名稳定，使用 `apiVersion: 4`、`minimumHostAPI: 4`、`tools: []`。每条命令设置 `mode: "view"` 和 `tool: "ui"`。入口为根目录 JSON 或构建后的 `dist/plugin.js`。图标可以使用 `assets/icon.png`。

配置字段支持 `text`、`boolean`、`enum`。设置页由清单生成，插件卡片的「配置」里可以更改关键词、快捷键和命令启停状态。设置搜索可按字段标签及命令名定位。必填配置缺失时命令不会出现。根搜索与设置索引只读取清单。

复杂页面在 `src/index.tsx` 中默认导出同步函数，导入 `h` 和所需组件。函数接收 `command`、`query`、`selection`、`locale` 和 `settings`。首版使用自己的 TSX 工厂，支持的属性见 [SDK 类型](../PluginSDK/src/index.ts)。

| 接口 | 行为 |
|---|---|
| List、Item | 按插件提供的顺序显示，行 ID 必须唯一。可提供分组、右侧副标题和详情。TSX 插件自行筛选，静态列表按标题和副标题筛选 |
| Detail | 显示文本与行内 Markdown，外部链接需声明打开操作 |
| Form、Field | 支持 text、number、editor、toggle、select。字段值按 ID 返回字符串，开关返回 true 或 false 的字符串。首个操作用于保存 |
| Action、ActionPanel | 当前行操作优先于页面操作。第一个是主操作，其余进入动作栏。confirm 指定确认内容。局部快捷键支持 cmd+n、cmd+e、cmd+d，宿主保留键优先 |
| Navigation | push 和 pop 切换页面，保留上一页查询、选择位置和 useState。Esc 返回 |
| Storage | get 读取插件自己的 JSON 数据。set 仅在同步操作回调中可用。每个插件最多 256 KiB，卸载时清除 |
| showToast、validationError | 显示操作结果或表单错误 |

宿主限制为 64 个命令、500 行结果、每组 32 个操作、64 个表单字段、16 层子页面、1 MiB 页面和 2 MiB 入口。单次脚本执行超时为 2 秒。

## 能力和边界

- 支持用户触发的 copy、open 操作。open 只接受不含账号密码的 HTTP 或 HTTPS 链接。
- 粘贴需要声明 `capabilities: ["paste"]`，并通过 paste 操作触发。剪贴板读取需声明 `clipboard.read`，通过同名 Action 获得用户确认后在回调的 `values.clipboard` 中读取。
- 新能力或静态包切换到脚本包会要求重新启用。脚本运行在独立的沙箱 XPC 服务中。SDK 不提供网络、任意文件、Shell、模型密钥、其他插件数据或直接调用系统功能的接口。
- 文本片段仍为 v3 纯规则包。其可选的 `interface` 负责选择既有的原生绑定，避免向第三方脚本开放片段库。无需更改旧包或迁移数据库。

## 给插件作者与编程助手

先在独立目录创建模板，选择现有组件和操作。所有页面逻辑留在插件仓库。保持稳定的行 ID，直接在操作回调中完成校验和状态更新。不要依赖浏览器、Node 全局对象、DOM、HTML、CSS 或远程资源。通用组件不足时记录缺失能力，避免添加识别具体第三方插件 ID 的宿主分支。

```sh
npm --prefix PluginSDK test
App/Tests/run-plugin-runtime-regression.sh
python3 App/Tests/run-launcher-window-regression.py --plugin-ui
```

后两项使用已构建的 Debug 产品。通过 ASKY_DERIVED_DATA 指向独立测试构建。测试在临时目录安装插件，使用后台进程和离屏渲染。
