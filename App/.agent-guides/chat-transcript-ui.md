---
description: Use when modifying the AI chat transcript, chat header controls, or how tool calls and outputs appear in chat.
---

# Chat Transcript & Header UI

Keep the AI chat window feeling like a direct two-person conversation:

- Do not render raw or collapsed tool-call activity rails/pills (e.g. "已完成 N 项工具调用", tool names, or step logs) for cardless `.tool` items in the transcript; keep cardless `.tool` executions hidden from the conversation UI (`EmptyView`), reserving visible UI only for real user-facing result cards, generated file cards, and required approval prompts.
- Do not add floating summary/counter pills (such as an outputs/sources tray counter popover) to the chat header; keep the top bar minimal and focused on existing header controls.
- Keep inline chat approval cards (`ChatApprovalCardView`) aligned with `ToolResultCardView`: strip punctuation from card header titles, render target details and CLI commands flush-left directly on the card surface as an open vertical list (no inner cell/code boxes or per-row dividers) with aligned `time | date` vertical rules (use `Grid` for time diffs so dividers align), show before/after edits with the new value above a subtle struck-through old value (no `−`/`→` prefix icons), never join metadata with middle dots (`·`), stack action buttons full-width one per row, and omit inline "reject with reason" inputs.
