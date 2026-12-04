# 记忆机制升级与 SOUL.md 验证记录

日期：2026-12-04

## 变更范围

- **SOUL.md 灵魂设定**：在 `Memory/` 下新增用户主导的 `SOUL.md`（与设置页风格/自定义提示词同步），注入系统提示词，且禁止记忆工具、自动提炼与自动整理修改或删除。
- **结构化主题与检索预召回**：主题文件支持 YAML frontmatter（`type`/`description`/`keywords`/`updated_at`）；新增 `memory_search` 工具与每轮关键词预召回（`relevantTopics`）；显式写入/纠正/遗忘成功后标记待整理。
- **修复提炼不更新**：
  - 将 `MemoryExtractor` 改为按时间窗口合并连续时间线分段（`sessionGap = 30m`），保留工具记录摘要，默认 `minIdle` 从 30 分钟降至 3 分钟，`batchSize` 提升至 12；
  - 放宽 `ChatCompletionClient` 输出配额（提炼 2,048 / 整理 4,096 tokens），剥离思考模型 `<think>` 块，JSON 截断或解析失败时不推进游标并重新入队；
  - 应用运行期间新增每 5 分钟空闲维护轮询（启动 15 秒后首次检查）；
  - `MemoryConsolidator` 超过 24,000 字符时自动切换增量单文件 + 索引整理，不再跳过。

## 实际执行检查

1. **KulaCore 单元测试**：
   - 命令：`cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（`ToolServiceTests` 9/9 通过，Swift Testing 92/92 在 16 个 suites 全部通过，含新增的 `SOUL.md` 保护、frontmatter 与预召回、连续时间线分组提炼、截断 JSON 重试、`memory_search` 等测试）。
2. **Xcode 工程生成与 macOS 应用构建**：
   - 命令：`xcodegen generate` 与 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO`
   - 结果：`BUILD SUCCEEDED`。
