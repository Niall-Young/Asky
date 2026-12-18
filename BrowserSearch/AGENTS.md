# Browser Search

This extension and its native messaging host serve Dia. Only return ordinary web tabs. Recheck the window, URL and private browsing state before switching tabs.

Safari uses macOS Automation in KulaCore. Its tabs may include private windows. Require separate opt-in and keep results local and out of history, AI and MCP.

Run `node BrowserSearch/test-background.mjs` from the repository root with simulated Dia APIs.
