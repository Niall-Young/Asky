# H13 — External MCP Transport, OAuth SSRF & MCPGateway IPC

- **Hotspot ID**: `H13-external-mcp`
- **Historical Fix Commits**: `cc0100b5`, `a51aacf9`, `272d7f8c`, `a321e353`
- **Affected Paths**: `Packages/KulaCore/Sources/ToolService/ExternalMCP*`, `Packages/KulaCore/Sources/MCPGateway/`, `Packages/KulaCore/Sources/MCPLink/`, `MCPBridge/`

## 故障现象（Symptoms）
1. 外部 stdio MCP 子进程异常退出或管道关闭时，`NSFileHandle.availableData` 抛出不可捕获的 Objective-C `NSFileHandleOperationException` 直接令主应用崩溃。
2. 终止 stdio MCP 服务时只杀掉外层 `npx`/`uvx`/`sh` 包装进程，子进程孤儿持续占用 CPU 与端口。
3. MCPGateway Unix socket 阻塞写入卡死 Swift 并发协作线程池，或 OAuth 远程端点/重定向触发 loopback 与私网 SSRF。
4. 远程 MCP 声明的 `readOnlyHint` 被无条件信任，或只读 MCP 会话错误暴露 `cli_*` 工具。

## 引爆根因（Root Cause & Blast Chain）
1. **旧式 Foundation 管道读取与裸 `kill()`**：使用非 throwing `availableData`/`readDataToEndOfFile()` 以及单 PID `kill()` 而非进程组清理（E27、E29）。
2. **远程元数据与网络边界未二次校验**：信任未经过本地审批决策的远端只读声明，且未在代理与重定向跳上复查私网地址。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 管道读取统一使用 throwing `read(upToCount:)` / `readToEnd()` 并放在 GCD 队列（E27、`scripts/check-code-health.py --category subprocess-and-boundaries --strict`）。
- [ ] 终止外部 stdio MCP 与插件子进程必须通过 `PluginProcessTree` / `killpg` 清理整棵进程树（E29）。
- [ ] Socket 写入非阻塞且离开 Swift cooperative pool，空闲连接及时回收。
- [ ] 代理模式与远端 OAuth 端点/重定向均严格拦截 loopback 与私网 SSRF；只读 MCP 禁止暴露 `cli_*`，远程 `readOnlyHint` 必须经本地信任决策。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter ExternalMCP)
(cd Packages/KulaCore && swift test --filter MCPGateway)
```
