# 分层上下文压缩与后台滚动摘要验证

日期：2026-12-04

## 变更范围

1. **单轮与多轮运行时分层压缩**（`NativeContextCompactor`、`NativeRuntime`、`NativeModelClient`）
   - 解析提供方返回的 `prompt_tokens`（兼容 OpenAI、DeepSeek 与 Anthropic 扩展字段），作为主动压缩触发依据（阈值 96,000 tokens），保留 180,000 UTF-8 字节兜底。
   - 为非网页只读工具输出增加顺序预算投影（单条 16 KB、累计 64 KB），不回改既有结果以维持 KV Prefix Cache，并豁免 `pendingVerification` / `awaitingConfirmation` / `rejected` / `awaitingInput` 等状态。
   - 修复单轮会话（仅 1 条 `user` 消息）无法触发压缩的问题：支持在完整 `assistant(tool_calls) + tool` 边界切分，保留最近工具组与用户原始请求原话，并使用四节结构化交接摘要模板。
   - 在 `contextTooLong` 错误时启用两级自动降级重试：先零成本折叠更早的大体积工具输出（Micro-compact），仍超窗时再执行一次结构化 LLM 摘要压缩。
2. **跨轮锚点滚出后台异步摘要**（`Repositories`、`ConversationHistoryService`、`RollingContextSummarizer`、`AppModel`、`AgentModel`）
   - `anchoredDialogue` 锚点前推时记录待摘要起点；回合结束及定时后台维护期间由 `RollingContextSummarizer` 异步提炼为短周期、按话题分点的 `recent-summary`，零前台阻塞。
   - `recent-summary` 注入在固定 `history` 之后、`MEMORY.md` 之前，保持 `history` 前缀缓存稳定；删除历史时立即清空并校验 `history.revision`，防止并发摘要复活已删除记录。

## 已执行检查

1. `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（含新增 `NativeContextCompactorTests` 5 项测试与 `RollingContextSummarizerTests` 2 项测试，全部套件 0 失败）。
2. `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：通过（`** BUILD SUCCEEDED **`）。
