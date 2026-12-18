---
description: Use when building, launching, replacing or verifying Asky Debug.
---

Keep the Developer ID signature from `project.yml` for the workspace Debug app. Use separate DerivedData for unsigned or ad-hoc test builds so they cannot overwrite the app that accesses the login Keychain.

The Debug Safari extension uses Apple Development from the same team. Its signing key can prompt even if the host signs silently. Use an isolated unsigned build for background tests when access is uncertain. Confirm Safari accepted the extension through Safari’s own extension logs or settings before reporting it installed. PlugInKit registration alone is insufficient.

Run `./scripts/open-debug.sh --verify` to check the workspace bundle without launching it. For a requested rebuild and relaunch, `./scripts/open-debug.sh --build` verifies the replacement before stopping the running instance.
