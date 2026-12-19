---
description: Use when adding or changing action bar buttons or a “更多” (More) actions menu.
---

Use `SearchableActionsMenu` only in the Launcher, including its secondary pages, Clipboard History and Quick Preview. Pin search below the scrolling actions and cap the menu at 350 × 280 pt within the window.

Keep Settings and AI chat “更多操作” menus compact and free of search fields. Fit Settings menus to their actions and use `AgentMenuLayout` for chat bubbles. In the shared preview window, enable action search only for previews opened from the Launcher.

Use `SettingsRowActions` throughout Settings. Count only enabled actions, ignoring dividers. Show no control for zero actions, a direct icon button for one, and “更多操作” for two or more. In Configured Providers, keep “更多操作” even when Delete is the only action. In command rows, reveal either control only on row hover, while editing, or when the control has keyboard focus. Reserve its space while hidden. Rows that need no row action (快捷指令, 系统设置, Asky 设置) pass no actions at all.

Use `LauncherActionLabel` with its default text and shortcut for form buttons (including Cancel), right-side direct actions and the collapsed “更多” trigger. Reserve `.leading(...)` for left-side actions such as Open, Reveal in Finder and Full Screen.

Use `MoreActionRowLabel` for expanded Launcher, Clipboard and Content Preview menu rows. Keep the icon on the left and shortcuts right-aligned. Settings menu rows keep their own compact layout with leading icons.

Every action carries the logo of the thing it acts on, and `LauncherActionIcon` resolves it without a fallback path. An action that targets an application (pasting into a captured app, opening an app or file/URL in its handler app, revealing in Finder) uses `.application`/`.applicationBundle`/`.defaultAppForFile`/`.defaultAppForURL`; an action that belongs to an Asky command uses `.command` with the same `LauncherFunctionIcon.Kind` as its result row; an action Asky performs on its own behalf uses `.asky`. Never attach a MingCute stand-in to an application or command case, and never add a "if the icon is missing" branch — AppKit always answers with a real icon.

Use `.glyph` only for operations that act on nothing but the selection. Reuse the same glyph for related actions, even within one menu. Use `doc.on.clipboard` for copying a path, filename or bundle ID, `copy` for other copy actions, `gearshape` for configuration, `edit-3` for editing and `delete-3` for clearing a shortcut in Settings.

Use `add-circle-dash` only for plus icons inside the Launcher's glass More menu. Keep the plain `plus` on footer and Settings buttons.
