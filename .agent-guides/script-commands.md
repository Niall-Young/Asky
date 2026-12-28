---
description: Use when changing Script Commands, their launcher links, process execution, or Agent permissions.
---

Keep script tools local to the in-app Agent. Require a fresh confirmation for every `scripts_create` and `scripts_update`, including full access and session approvals. Show the title, effective interpreter and source before writing. Saving never runs code.

Use the cached login-shell PATH and the shared process runner with timeout and tree cleanup. Pass a private script file and a separate argument. Never interpolate input into shell source.

Keep Copy Deep Link available from both ⇧⌘C and More for launcher results that search, run or create scripts or open Script Commands settings. Keep enable checkboxes on the search and create commands. Load saved scripts as enabled even when older data carries a disabled flag. Keep the left column for the full-height code editor. In the scrollable right column, put the optional Test Argument after Working Directory in both layout and Tab order. Place Test Run last and scroll its inline output into view. Reserve the trailing footer for Cancel and Save. Revalidate enabled state and script revision after external consent.

Run `swift test --filter ScriptCommandTests` from `Packages/KulaCore`. With the signed Debug build, run `python3 App/Tests/run-settings-regression.py --script-commands` from the repository root for offscreen controls, split browser, backup, shortcuts and appearance checks. Use `scripts/run-stress.sh --tier quick --suite scripts` for cancellation, timeout, descriptor and temporary directory checks.
