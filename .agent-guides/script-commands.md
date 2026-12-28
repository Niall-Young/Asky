---
description: Use when changing Script Commands, their launcher links, process execution, or Agent permissions.
---

Keep script tools local to the in-app Agent. Require a fresh confirmation for every `scripts_create`, `scripts_update` and `scripts_run`, including full access and session approvals. Show the title, effective interpreter, working directory, source and any run argument before confirmation. Check the approved snapshot again before execution. Saving never runs code.

Use the cached login-shell PATH and the shared process runner with timeout and tree cleanup. Pass a private script file and a separate argument. Never interpolate input into shell source.

Keep Copy Deep Link available from both ⇧⌘C and More for launcher results that search, run or create scripts or open Script Commands settings. Keep enable checkboxes on search, create and history (`scrh`). Load saved scripts as enabled even when older data carries a disabled flag. Keep the left column for the full-height code editor. In the scrollable right column, put the optional Test Argument after Working Directory in both layout and Tab order. Place Test Run last and scroll its inline output into view. Reserve the trailing footer for Cancel and Save. Revalidate enabled state and script revision after external consent.

Route all saved runs through `ScriptCommandRunner.runRecorded`, including Agent calls and reruns. Reserve `run` for the form’s draft test. Keep the last 200 records and up to 64 KiB of UTF-8 output per record in local `script-run-history.json`. Exclude this file from backups and cloud sync. Use `ScriptActivity` for the 180 ms delay and repeat guard. Preserve the original argument and resolve the current script by ID on rerun. Keep history readable after the script is deleted.

Keep the script alias in `SettingsPreferences.scriptAliases`. Read the normalized value through `scriptAlias(for:)` and save edits through `CommandCoordinator.saveAlias`. Use the shared Alias label in the form, list details and Settings. Record global shortcuts in Settings. Keep the working directory editable and open a directory-only sheet through `LauncherPanel.selectPath`. Restore field focus on selection and cancellation.

Run `swift test --filter ScriptCommandTests` from `Packages/KulaCore`. With the signed Debug build, run `python3 App/Tests/run-settings-regression.py --script-commands` from the repository root for offscreen controls, split browser, backup, shortcuts and appearance checks. Use `scripts/run-stress.sh --tier quick --suite scripts` for cancellation, timeout, descriptor and temporary directory checks.
