---
description: Use when adding or styling searchable selection and filter menus.
---

Reuse the borderless search header from the Settings choice menu. Fade the top edge of the results only when scrolled away from the top. Inset dividers on both sides and align the divider below the search field with the dividers between groups.

For form selections, use `SettingsChoice` or a focusable `SettingsChoiceAnchorReader`. Keep selection triggers in `FormKeyLoop` and preserve the first responder on confirmation and Escape. Space, Return and either arrow open the menu. Exclude insertion actions from the field loop. Check forward and reverse Tab with `run-launcher-window-regression.py --forms` and `run-settings-regression.py --form-polish`. E42 guards both window routes and the shared anchor.
