---
description: Use when changing Launcher subpage entry, Escape handling or back navigation.
---

Keep the same return path for search pages opened by a hotkey, HUD, deep link or menu. Escape closes the active menu first, clears a direct search's filter, then returns to Launcher search. The back chevron skips clearing and returns immediately. Keep the panel visible with its search field focused. Only Escape at an empty root hides the panel.

Preserve real parent pages such as Script Commands when opening run history with ⌘H. Keep standalone editor cancellation separate from search navigation.

With a Debug build, run `python3 App/Tests/run-launcher-window-regression.py --filter-search --offscreen` and `python3 App/Tests/run-launcher-window-regression.py --unified-clipboard`. Check the script HUD path with `python3 App/Tests/run-settings-regression.py --script-commands`.
