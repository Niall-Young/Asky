---
description: Use when adding or changing action bar buttons or a “更多” (More) actions menu.
---

Use `SearchableActionsMenu` only in the Launcher, including its secondary pages, Clipboard History and Quick Preview. Pin search below the scrolling actions and cap the menu at 350 × 280 pt within the window.

Keep Settings and AI chat “更多操作” menus compact and free of search fields. Fit Settings menus to their actions and use `AgentMenuLayout` for chat bubbles. In the shared preview window, enable action search only for previews opened from the Launcher.

A Settings row that has exactly one operation shows it directly as an icon button (`SettingsRowActionButton`) instead of hiding it behind “更多操作”; reserve the menu for rows with two or more operations. A single disabled action stays hidden so the row keeps its slot. Rows that need no row action (快捷指令, 系统设置, Asky 设置) pass no actions at all.

Lead every More menu row (Launcher, Clipboard, Content Preview, and Settings) and every left or direct footer action button with its action icon (`LauncherActionIconView`). Keep the collapsed “更多” trigger button text-and-shortcut only, and keep shortcuts right-aligned in menus.

When an action targets a specific application (such as pasting into a captured app, opening an app or file/URL in its handler app, or revealing in Finder), show that application's logo. Otherwise choose a monochrome MingCute glyph by action. Reuse the same icon for related actions, even within one menu. Use `doc.on.clipboard` for copying a path, filename or bundle ID, `copy` for other copy actions, `gearshape` for configuration and `edit-3` for editing.

Use `add-circle-dash` only for plus icons inside the Launcher's glass More menu. Keep the plain `plus` on footer and Settings buttons.
