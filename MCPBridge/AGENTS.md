# MCPBridge

This Swift package builds the `asky-mcp` stdio executable. Keep it a transport over KulaCore’s MCPLink. Asky owns authorization and tool execution.

Keep private Agent sessions separate from external MCP instances. A lost tool-call reply must never trigger automatic replay.
