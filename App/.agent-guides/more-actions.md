---
description: Use when adding or changing action bar buttons or a “更多” (More) actions menu.
---

Use `SearchableActionsMenu` for every “更多操作” menu, including secondary pages and chat bubbles. Keep search pinned below the scrolling actions. Size the menu to its contents up to 350 pt wide and 280 pt tall, constrained by the window.

Lead every More menu row (Launcher, Clipboard, Content Preview, and Settings) and every left or direct footer action button with its action icon (`LauncherActionIconView`). Keep the collapsed “更多” trigger button text-and-shortcut only, and keep shortcuts right-aligned in menus.

When an action targets a specific application (such as pasting into a captured app, opening an app or file/URL in its handler app, or revealing in Finder), show that application's logo. Otherwise choose a monochrome MingCute glyph by action. Reuse the same icon for related actions, even within one menu. Use `doc.on.clipboard` for copying a path, filename or bundle ID, `copy` for other copy actions, `gearshape` for configuration and `edit-3` for editing.

Use `add-circle-dash` only for plus icons inside the Launcher's glass More menu. Keep the plain `plus` on footer and Settings buttons.
