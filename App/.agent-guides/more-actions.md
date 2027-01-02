---
description: Use when adding or changing action buttons, rich content controls, two-line application menus or “更多” (More) actions menus.
---

E44 requires neutral icons and labels in menus and ordinary rows, including Delete, Remove, Clear, Reset and Unbind. Reserve warning colors for the high-risk dialog primary as described in [control appearance](control-appearance.md). Never set a destructive button role or AppKit destructive tint.

For tables and other rich content blocks, use `ChatRichBlockActionBar` with Preview when useful and Copy. Hide Preview inside a preview window. A successful copy briefly shows a checkmark and the localized “复制成功” toast. Put CSV and PNG export in the preview’s More menu.

Use `SearchableActionsMenu` for Launcher actions (including secondary pages, Clipboard History and Quick Preview) and the shared two-line application menu. Pin search below the scrolling actions. Cap contextual actions at 350 × 280 pt. Two-line application menus start at 256 pt wide and grow only to fit the full unfiltered localized list and compact keycaps. Keep them within the window and at most 280 pt tall. Check the eight languages with `python3 App/Tests/run-launcher-window-regression.py --app-menu-widths` after a Debug build.

Use `LauncherAppMenuOverlay` and `LauncherMorphingAppMenu` for every two-line application menu. Launcher, Clipboard and Preview grow from the bottom left. Chat and Notepad grow from the top left and prepend their window actions to the same nine `LauncherAppMenuCatalog` items. Keep the Notepad note switcher separate. Search titles, aliases and shortcut labels, and skip disabled actions on reset and keyboard movement. Restore editor focus on cancellation only.

E40 guards the shared More list. Use deterministic action IDs and `MoreActionPointer` for motion-only highlights. Only a changed, clamped keyboard target or a search reset may scroll the list. Keep vertical elasticity off and size the viewport independently of fades and indicators. Run `python3 App/Tests/run-launcher-window-regression.py --menu-scroll` after a Debug build to check partial rows, wheel motion, repeated arrows at both ends and idle offsets offscreen.

Use `AgentMenuLayout.rows` for Settings and AI chat contextual “更多操作” menus. Keep them free of search fields and use `MoreActionsList` when the actions exceed the available height. In the shared preview window, enable action search only for previews opened from the Launcher.

Use `SettingsRowActions` throughout Settings. Count only enabled actions, ignoring dividers. Show no control for zero actions, a direct icon button for one, and “更多操作” for two or more. In Configured Providers, keep “更多操作” even when Delete is the only action. Keep More visible at the end of the cell even when hovering a shortcut or clearing it. Use a 24 pt continuous rounded square hover surface with DSRadius.sm. Rows that need no row action (快捷指令, 系统设置, Asky 设置) pass no actions at all.

Use `LauncherActionLabel` (36 pt height) with text and shortcut only—never a leading icon—for all footer buttons (including primary actions beside “更多” such as Open, Paste/Copy and Full Screen, form buttons such as Cancel/Exit, right-side direct actions, and the collapsed “更多” trigger), while the bottom-left slot holds the 36 × 36 circular `line.2.horizontal` app menu (`LauncherAppMenuTriggerPlaceholder`).

Build custom action lists with `ActionMenuRows` and `ActionMenuButton`. The shared `MoreActionRowLabel` centers each glyph in a 16 × 16 pt slot and uses the same neutral foreground as the title. Dim the entire disabled row. Keep shortcuts right-aligned. The surface radius equals the row radius plus the shared inset. Run `python3 App/Tests/run-settings-regression.py --action-menus --preview-legacy-material` after a Debug build to check alignment, hover and color offscreen.

In expanded Launcher, Clipboard and Content Preview menus, show the target application’s logo for actions such as pasting into a captured app, opening a file or URL in its handler, or revealing in Finder. Use the captured `.appImage` or let AppKit resolve the application icon without a missing-image branch.

For all other menu actions use the operation’s monochrome MingCute glyph, including `sparkles` for Ask AI. Reuse the same glyph for related actions, even within one menu. Use `doc.on.clipboard` for copying a path, filename or bundle ID, `copy` for other copy actions, `gearshape` for configuration, `edit-3` for editing and `delete-3` for clearing a shortcut in Settings.

Use `add-circle-dash` only for plus icons inside the Launcher's glass More menu. Keep the plain `plus` on footer and Settings buttons except for legacy list creation rows, which use `add-square`.
