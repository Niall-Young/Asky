---
description: Use when touching legacy Script Commands data, links, hotkeys, Agent tools or script execution.
---

Script Commands is temporarily unavailable. Keep saved scripts, source files, preferences, aliases, shortcuts, disabled records and backup fields intact. Keep the last 200 runs and up to 64 KiB of UTF-8 output per run in local `script-run-history.json`. Exclude run history from backups and cloud sync.

Keep scripts and their built-in commands out of Launcher, Settings discovery, hotkey registration, Agent and MCP. Parse old links for compatibility. Cancel script actions before consent or dispatch and route the old Settings page to General.

Preserve the runner’s timeout, process-tree cleanup and separate argument handling. Never interpolate input into shell source. Saving never runs code. Any future return of Agent execution requires fresh approval of the source, title, effective interpreter, working directory and argument, followed by a revision check.

With a signed Debug build, run `python3 App/Tests/run-settings-regression.py --script-commands` and `python3 App/Tests/run-launcher-window-regression.py --deep-links`. Check Agent and MCP exposure with `swift test --filter retired` from `Packages/KulaCore`.
