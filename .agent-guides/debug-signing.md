---
description: Use when building, launching, replacing or verifying Asky Debug.
---

Keep the Developer ID signature from `project.yml` for the workspace Debug app. Use separate DerivedData for unsigned or ad-hoc test builds so they cannot overwrite the app that accesses the login Keychain.

Safari tab search uses macOS Automation. The app bundle must not contain a Safari extension or require an Apple Development signing key. Check the bundle after incremental builds as well as clean builds.

Run `./scripts/open-debug.sh --verify` to check the workspace bundle without launching it. For a requested rebuild and relaunch, `./scripts/open-debug.sh --build` verifies the replacement before stopping the running instance.
