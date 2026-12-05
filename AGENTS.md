# Asky

Asky 是使用 SwiftUI 与 AppKit 构建的 macOS 原生效率入口。各目录的作用和开发命令见 [README](README.md)，各独立子项目的局部规则见对应目录的 `AGENTS.md`。

- 开始任务时，确定拟修改文件适用的根级与嵌套 `AGENTS.md`，检查这些作用域旁 `.agent-guides/` 中的当前入口描述，只读取与任务相关的指南；若选中指南包，仅按条件读取相关引用。
- 所有系统读写只能经由 `Packages/KulaCore` 中的 ToolService。不要在 App、AgentHost 或 MCPBridge 中绕过它直接调用系统接口。
- 修改 Swift 代码后，运行 `cd Packages/KulaCore && swift test`；修改 App 后，用 `xcodegen generate` 生成工程，再用 `xcodebuild` 构建。如果 `xcode-select` 指向 Command Line Tools，命令前加 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。
- 所有用户可见的中文系统文案（含 `zh-Hans` / `zh-Hant` 本地化、`Info.plist` 权限说明、弹窗、设置、错误提示与通知）结尾一律不允许使用句号 `。`，句中句号保留。
- 只有实际运行过的检查才能记为通过。开发命令必须来自实际配置，并同步到 README。
