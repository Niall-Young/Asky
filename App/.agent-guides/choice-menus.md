---
description: Use when changing selection or filter menus, including pointer and keyboard focus.
---

Match expanded Settings choices to AI chat with `AgentMenuLayout.rows` and `SettingsChoiceSurface`. Keep the collapsed trigger independent of menu dimensions.

Pin the shared borderless Settings choice search header above a divider and scrolling options in every searchable Settings popup, including insertion menus. Focus it on opening. Return selects and Escape dismisses only the popup. Fade the top edge of the results only when scrolled away from the top. Inset dividers on both sides and align the divider below the search field with the dividers between groups.

For form selections, use `SettingsChoice` or a focusable `SettingsChoiceAnchorReader`. Keep selection triggers in `FormKeyLoop` and restore visible focus after keyboard confirmation or Escape. Space, Return and either arrow open the menu. Exclude insertion actions from the field loop.

Show the focus ring only for keyboard navigation. Pointer selection and dismissal clear trigger focus, even after Tab. Pass outside clicks through to the clicked control. Check both input paths with `ASKY_INTERACTION_GROUP=select python3 App/Tests/run-settings-regression.py --settings-interactions`.

Check forward and reverse Tab with `run-launcher-window-regression.py --forms` and `run-settings-regression.py --form-polish`. E42 guards both window routes and the shared anchor.
