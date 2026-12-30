---
description: Use when adding or changing launcher, system or plugin command icons, including window scenes and settings rows.
---

Use `LauncherFunctionIcon` for the 20×20 pt base tile in its 24×24 pt slot. In Launcher search bars and result rows, center that tile in the shared 20×20 pt slot without scaling it. Render approved command artwork in original color. Preserve custom window room symbols. For commands without artwork, use the bundled 16×16 pt MingCute glyph on the 5 pt radius tile. Never use `Image(systemName:)` for these commands.

Reserve the colored Script Commands artwork for the settings module and the search, creation and history commands. For individual items in Settings, Launcher results and split lists, use the monochrome MingCute glyphs `brackets-angle` for scripts and `news` for snippets.

Resolve plugin command and page-item glyphs only through the [plugin allowlist](../PluginSDK/plugin-icons.json), with palette names for command tiles.

Use dark gray corner badges on light backgrounds and light gray badges on dark backgrounds. Match the size, position, stroke and shadow of the same badge on related commands. For history clocks, use the calculator history icon as the reference.

Follow the [command icon guide](../docs/plugins.md#插件指令图标规范宿主-ui) for asset scales, MingCute key registration, E5 checks and the offscreen regression.
