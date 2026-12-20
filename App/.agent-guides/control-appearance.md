---
description: Use when styling Settings headers, rows and inputs, Launcher form layouts and checkboxes, labeled buttons, the chat avatar badge, or the user-selected brand color.
---

When a create or edit form exists in the Launcher, open that form from Settings. Keep dialogs in Settings for workflows without a Launcher equivalent.

In Launcher creation forms, keep the exit action on the left of the footer and the completion action on the right. Use `SettingsChoice` for type selectors. Keep labels aligned with the first row and field widths stable as rows are added or removed.

For contact phone numbers and email addresses, place each group's Add button beside the group label, above the first input row. Align it with the leading edge of the fields. Use a translucent neutral fill and match the fields' border and corner radius. Leave 12 pt between the button and the first row and between subsequent rows. Align the trailing edge of each input with the job title field. Place a neutral `trash` button outside the field so it does not reduce the input width.

Use medium weight (500) for Settings module titles. Align section headings with the leading edge of row content using the shared row inset. Apply `.settingsListIcon()` to command artwork in Settings lists.

Use `LauncherSingleColumn` and `LauncherField` for single-column Launcher forms. Use `LauncherEditorColumns` for two-column editors such as Snippets and Quick Actions. Center the two equal-width columns as a group. Use leading checkboxes in both Launcher form layouts. Use the small native macOS switch through `.settingsSwitch` in Settings. Reserve the selected brand color for these switches when on, Settings radio buttons, the soft glow at the bottom of the Settings sidebar, the user's chat bubbles, and the brief flash on the alignment guides that snap the launcher or Settings window (the horizontal guide for top alignment, both vertical guides together for horizontal alignment). Keep the glow behind the list so text and icons stay fully visible. Use neutral colors for other actions and selections, keeping destructive actions visually distinct.

Use `SettingsCommandRow` for command and shortcut lists. Keep the icon and title on the left. In Settings › Shortcuts, put row actions after the recorder in place of the enable checkbox. Only this page offers command and shortcut resets or a clear shortcut action. On feature pages, keep existing enable checkboxes and place any other actions before the fields. Clear a shortcut with Delete in its recorder.

Individual text snippets and custom Quicklinks start with the name and preview, with no icon or reserved icon space, and end with the same enable checkbox. Use this layout for user-added rows. Use the neutral outlined `SettingsCheckboxStyle` for Settings checkboxes. Configured Providers lists connections by icon and provider name. Keep model selection in the chat composer and Quick Actions.

Keep rounded input borders visible at rest except for inline command keywords and shortcut recorders. Show their background and border only during editing or validation. Align the first bound keycap with the start of the empty recorder prompt.

Put each list's creation actions first, above its items or empty state. Use one `SettingsListAddRow` per action with the MingCute `add-square` icon, a left-aligned title and a trailing chevron. Keep the existing creation flow. Keep list add actions out of page and section headers. Dialogs and buttons that submit an inline input keep their own placement.

Match labeled buttons to the surface behind them. Use Liquid Glass buttons only on glass windows or glass dialogs. On solid surfaces such as Settings and AI chat, use solid rounded rectangles like the Settings buttons, with height suited to the layout. Avoid capsules there.

The “Asky” nameplate below the chat avatar is part of the avatar badge. Keep its Liquid Glass capsule when restyling buttons.
