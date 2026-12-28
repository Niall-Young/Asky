---
description: Use when changing plugin catalog rows, API v4 plugin pages, native rendering, capabilities, or the TypeScript SDK.
---

Follow the [API v4 guide](../docs/plugin-ui.md) for the shared component contract, package format, and offscreen regression commands.

Use `PluginIconPlate` for all Settings catalog logos. Check the [manifest icon sizing](../docs/plugins.md#顶层字段与校验规则) against the visible artwork in the 28 × 28 pt slot, including the default icon.

Compare existing components and rendered states before choosing a shared style. Use the shared single-column Launcher layout for basic forms. Center the group and align its labels to the leading edge of a shared column sized to the widest visible label. Align checkboxes with the leading edge of the inputs. Two-column forms use the Snippets editor layout. Reuse the AI form calendar, time wheels and range pickers through `FormTemporalInput` and keep the launcher footer clear when a picker opens.

Preview the same plugin in both Settings and the Launcher. Show the Settings sidebar entry, command rows and configuration alongside the Launcher pages. For editable collections, verify creation, editing and deletion from Settings against the same records in the Launcher. Use hover help for command descriptions and the shared Settings dialog and choice controls for editable parameters.

Ship official features in Asky. Reserve the plugin catalog for user-installed extensions. Keep plugin changes independent of built-in settings and stored data. The offscreen plugin UI regression also covers the shared two-column Snippets editor.
