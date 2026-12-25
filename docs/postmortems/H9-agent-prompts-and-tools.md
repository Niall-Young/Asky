# H9 — Agent Prompt Discipline, Citations, Memory Gating & Context Compaction

- **Hotspot ID**: `H9-agent-prompts-and-tools`
- **Historical Fix Commits**: `928ca3ba`, `8067cee4`, `756f20a5`, `17604d67`, `af8fed4d`, `abe94b5c`
- **Affected Paths**: `Packages/KulaCore/Sources/AgentHost/`, `Packages/KulaCore/Sources/Memory/`

## 故障现象（Symptoms）
1. 多轮工具调用中，后续轮次泄漏“再查一下…”等中间过渡气泡进入永久聊天记录。
2. 日常闲聊顺带提及偏好时意外弹出「已写入记忆」卡片；或回复中出现奉承开场与防御性免责叠甲套话。
3. 联网结果列表缺少逐条 `[来源](URL)` 标签，或模型裁剪掉小红书 `xsec_token`、微信公众号 `__biz`/`sn` 等必需查询参数导致链接失效。
4. 网页/插件长文被过早截断，或上下文压缩丢掉实体 ID、`pendingVerification` 状态与用户硬禁令。

## 引爆根因（Root Cause & Blast Chain）
1. **过渡语未按轮次与展示态过滤**：中间轮次的 pre-tool 文本直接写入 assistant 历史或流式推给 UI。
2. **记忆写意图边界模糊**：未严格限制只有 `userRequested == true` 的显式记忆操作才渲染记忆卡片。
3. **链接与配图缺乏后置校验**：未在发布前统一经 `NativeReplyImages` 剔除捏造/失效图、经 `NativeReplyLinks` 从工具与消息池恢复被裁查询参数。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 仅首轮慢查询/写入允许单条简短过渡语，后续工具轮次严禁泄漏过渡气泡（`NativeRuntime.shouldEmitPreToolNarration`）。
- [ ] 记忆卡片仅在用户显式要求操作记忆（`userRequested == true`）时展示；非显式更新保持静默。
- [ ] 联网事实段与列表条目统一以固定文字 `[来源](URL)` 落末，且经 `NativeReplyLinks` 完整保留 `xsec_token`/`__biz`/`sn` 等查询参数。
- [ ] 提示词或压缩策略改动后必须运行 `AgentEvalSuiteTests` 30+ 黄金场景评测基准核对得分与缓存命中率。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter AgentHostTests)
python3 scripts/run-agent-eval.py --self-test
```
