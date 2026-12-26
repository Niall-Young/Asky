![Asky](docs/assets/icon-128.png)

# Asky

一个快捷键，搜索 Mac、找回剪贴板内容、向 AI 提问。\
Search your Mac, reuse clipboard items, and ask AI from one native launcher.

**[中文](#中文) · [English](#english)**

[官网 / Website](https://asky.work/) · [下载 / Download](https://github.com/Niall-Young/Asky/releases) · [Homebrew](#homebrew) · [反馈 / Issues](https://github.com/Niall-Young/Asky/issues)

`macOS 14+` · `Apple Silicon` · [MIT](LICENSE)

![Asky Launcher](docs/assets/launcher.png)

## 中文

从 [Releases](https://github.com/Niall-Young/Asky/releases) 下载 DMG，打开后将 Asky 拖入「应用程序」。启动后按 `⌥ Space`，输入应用或文件名，按 `Return` 打开。

### 核心功能

- **快速搜索** — 按 `⌥ Space` 查找应用、文件和窗口，选中文件后按 `⌘ Y` 预览
- **剪贴板历史** — 按 `⌃ ⇧ C` 找回文本、图片和文件，也能用图片里的文字搜索
- **AI 助手** — 按 `⌃ ⇧ A` 并行提问，拖入截图或 PDF，或选中文字后用快速操作翻译、改写
- **日常工具** — 在搜索框里输入算式、换算单位，或打开记事本、截图和窗口管理工具
- **扩展** — 用[插件](docs/plugins.md)添加命令，通过 MCP 连接其他工具和 AI 客户端

本地搜索和剪贴板历史离线可用。需要 AI 时，在「设置 › 智能 › 模型配置」连接兼容 OpenAI 的服务或本机命令行工具。

按 `⌃ ⇧ Space` 语音提问，默认由 macOS 在本机转写。在「设置 › 智能 › 语音输入」可预览五款光效，也可复用已有 API 供应商或单独配置豆包语音等转写服务。选择外部服务后，录音会在停录时发给所选供应商，详见[隐私政策](PRIVACY.md)。

### 开发与构建

使用带 Swift 6.2 或更新版本的 Xcode 和 XcodeGen。[构建并启动 Debug 版](#build)需要项目指定的 Developer ID 证书。没有该证书也可以用 `./scripts/check.sh` 执行仓库检查和核心测试。

[使用指南](https://asky.work/docs) · [开发与发布](docs/development.md) · [贡献指南](CONTRIBUTING.md) · [返回顶部](#asky)

---

## English

Download the DMG from [Releases](https://github.com/Niall-Young/Asky/releases), open it, and drag Asky into Applications. Launch Asky, press `⌥ Space`, type an app or file name, and press `Return` to open it.

### Features

- **Search** — Press `⌥ Space` to find apps, files, and windows. Select a file and press `⌘ Y` to preview it.
- **Clipboard history** — Press `⌃ ⇧ C` to find text, images, and files. Search by text inside images, too.
- **AI assistant** — Press `⌃ ⇧ A` to ask questions in parallel or drop in a screenshot or PDF. Use Quick Actions to translate or rewrite selected text.
- **Everyday tools** — Calculate and convert units in the search field, take screenshots, jot down notes, or arrange windows.
- **Extensions** — Add commands with [plugins](docs/plugins.md) or connect tools and AI clients via MCP.

Local search and clipboard history work offline. To use AI, connect an OpenAI-compatible service or a local CLI in **Settings › Intelligence › Model Configuration**.

Press `⌃ ⇧ Space` to ask by voice. macOS transcribes on device by default. In **Settings › Intelligence › Voice Input**, preview five glow effects, reuse an existing API provider or set up a dedicated service such as Doubao Voice.

If you choose an external service, Asky sends the audio to that provider when recording stops. See the [privacy policy](PRIVACY.md) (Chinese).

### Development

Use Xcode with Swift 6.2 or later and XcodeGen. The [build commands](#build) require the project's Developer ID signing certificate. Without it, you can still run `./scripts/check.sh` for repository checks and core tests.

[User guide](https://asky.work/docs) (Chinese) · [Development and releases](docs/development.md#english) · [Contributing](CONTRIBUTING.md#english) · [Back to top](#asky)

---

## Homebrew

```sh
brew tap niall-young/asky https://github.com/Niall-Young/Asky.git
brew install --cask niall-young/asky/asky
```

## Build

在仓库根目录构建并启动 Debug 版。\
Build and launch Asky Debug from the repository root.

```sh
brew install xcodegen
xcodegen generate
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug \
  -derivedDataPath build/DerivedData build
./scripts/open-debug.sh
```

- [App/](App/) — 原生界面与交互 / SwiftUI and AppKit interface
- [Packages/KulaCore/](Packages/KulaCore/) — 核心逻辑与系统集成 / Core logic and system integrations
- [MCPBridge/](MCPBridge/) — 连接外部 AI 客户端 / MCP bridge for AI clients
- [examples/plugins/](examples/plugins/) — 插件示例 / Sample plugins
