# MiniMax / 兼容端点缓存日志与记忆上下文顺序优化验证

2026 年 12 月 4 日。

## 改动范围

- [ModelHTTPConnection.swift](../../Packages/KulaCore/Sources/ToolService/ModelHTTPConnection.swift)：新增 `supportsStreamIncludeUsage(endpoint:)`，覆盖 `api.deepseek.com`、`api.minimax.cn`、`api.minimaxi.com`、`api.minimax.io` 与 `api.openai.com` 官方端点；自定义代理端点保持原有请求体不变。
- [NativeModelClient.swift](../../Packages/KulaCore/Sources/AgentHost/NativeModelClient.swift)：
  - 扩展 `PromptCacheUsage`，在原有 DeepSeek（`prompt_cache_hit_tokens` / `prompt_cache_miss_tokens`）基础上，兼容 OpenAI / MiniMax（`prompt_tokens` + `prompt_tokens_details.cached_tokens`）与 Anthropic / MiniMax 扩展格式（`cache_read_input_tokens`），统一写入 `ModelCache` 日志。
  - 按 `ModelHTTPConnection.supportsStreamIncludeUsage(endpoint:)` 为上述官方端点在流式请求中附带 `stream_options.include_usage = true`。
- [AgentModel.swift](../../App/Sources/AgentModel.swift)：在 `buildContext` 中将 `memory/MEMORY.md` 移至锚点追加式 `history` 之后、`relevant-history` / 引用 / 粘贴文本之前，避免后台或手动更新 `MEMORY.md` 时打穿整段历史前缀缓存。
- [ModelHTTPParametersTests.swift](../../Packages/KulaCore/Tests/AgentHostTests/ModelHTTPParametersTests.swift) 与 [NativeRuntimeTests.swift](../../Packages/KulaCore/Tests/AgentHostTests/NativeRuntimeTests.swift)：补充官方/自定义端点 `stream_options` 与三种缓存用量格式的单元测试。
- [agent-runtime.md](../agent-runtime.md)：同步更新上下文顺序与多端点缓存统计说明。

## 本地验证

- 运行 `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（含新增的 `ModelHTTPParametersTests` 与 `NativeRuntimeTests.cacheUsageSurvivesFinalStreamChunk` 断言）。
- 运行 `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`：构建成功（`** BUILD SUCCEEDED **`）。
- 未验证：本次未消耗真实 MiniMax 付费 API Key 运行线上多轮缓存实测；实际命中率可在日常对话后通过 macOS 统一日志的 `ModelCache` 类别或服务商后台观察。
