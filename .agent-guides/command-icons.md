---
description: Use when adding or changing launcher, system or plugin command icons, including window scenes and settings rows.
---

Use `LauncherFunctionIcon` for the 20×20 pt tile in its 24×24 pt row slot. Render approved command artwork in original color. Preserve custom window room symbols. For commands without artwork, use the bundled 16×16 pt MingCute glyph on the 5 pt radius tile. Never use `Image(systemName:)` for these commands.

Follow the [command icon guide](../docs/plugins.md#插件指令图标规范宿主-ui) for asset scales, MingCute key registration, E5 checks and the offscreen regression.
