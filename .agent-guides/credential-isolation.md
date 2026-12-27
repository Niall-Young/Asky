---
description: Use when changing credential access or running tests, offscreen regressions or stress workloads that exercise stored credentials.
---

Keep tests, offscreen regressions, stress runners and custom data roots on isolated credentials. A temporary HOME alone cannot prevent macOS Keychain prompts. Pass the store root to `Keychain`, use synthetic values and check `isIsolated` before credential operations. Never call `SecItem*` directly from a fixture. In Debug regressions assert `Keychain.systemOperationCount == 0` on completion.

Keep background reads noninteractive. Reserve interactive authorization retries for explicit user actions.
