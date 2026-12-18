---
description: Use when doing computer use or driving a GUI app window (clicking, typing, reading UI state, screenshots).
---

Use CUA (`cua-driver`) in silent background mode: `get_window_state` plus `click` with an element token / snapshot, `set_value`, `type_text`, `launch_app`, and the other background-capable tools. Never bring the target app to the foreground or take over the user's focus, keyboard, or pointer. Prefer a programmatic path (shell, filesystem, CLI, API) when it can complete the task.

If an action requires the app to be in the foreground (for example `bring_to_front` or a control that only works in the front window), stop and ask the user for permission first. Do not move the app to the front unasked.
