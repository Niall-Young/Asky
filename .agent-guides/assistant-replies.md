---
description: Use when changing assistant prompt tags, streamed replies, history rendering or reply text exports.
---

# E37 · Assistant reply protocols

Register each control tag in `AgentReplyTag` and handle it in `AgentReplyProtocol`. Keep per-task snapshots separate and pass the whole snapshot through streaming mode so partial delimiters stay hidden. Preserve inline and fenced Markdown code.

Use the same parser for completed replies and history. Attach completed reactions to the task’s original user message ID. Only storage and typed form parsing may consume form payloads. Feed visible text or parsed Markdown nodes to bubbles, notifications, previews, sharing and copy actions. Keep delimiter matching out of adapters and views.

Extend the all-tag byte-boundary tests and E37 fixtures when adding syntax or an output path. Run `./scripts/check.sh --app` for the native reply regression.
