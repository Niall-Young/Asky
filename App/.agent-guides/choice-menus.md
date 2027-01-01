---
description: Use when changing selection or filter menus, including pointer and keyboard focus.
---

Use `SettingsMenuGeometry.resolveSelect` and `AnchoredSelectSurface` for selections, including searchable window lists. Match `AgentMenuLayout.rows`. For bordered, filled and full-width fields use `.field(minimum:)` and the measured anchor. Within available bounds, once the field meets the minimum, both edges and the width must match exactly (ΔminX = ΔmaxX = Δwidth = 0 pt), even above the normal menu width cap. Fill that width with the search header and list. For narrow text and icon triggers use `.inline(preferred:)` and align the right edges when space permits.

Keep the trigger visible and stationary. Rotate `SelectChevron` and show the active fill. Open below the trigger or flip above when space is short. Fade the full-size menu along the vertical gap only. Respect Reduce Motion and keep native control glass independent of the window preference. Reserve `SettingsChoiceSurface` and `MenuMorphOpacity` for morphing actions such as the Shortcuts filter, More and Launcher toolbar buttons.

Pin the shared borderless Settings choice search header above a divider and scrolling options in every searchable Settings popup, including insertion menus. Focus it on opening. Return selects and Escape dismisses only the popup. Fade the top edge of the results only when scrolled away from the top. Inset dividers on both sides and align the divider below the search field with the dividers between groups.

For form selections, use `SettingsChoice` or a focusable `SettingsChoiceAnchorReader`. Keep selection triggers in `FormKeyLoop` and restore visible focus after keyboard confirmation or Escape. Space, Return and either arrow open the menu. Exclude insertion actions from the field loop.

Show the focus ring only for keyboard navigation. Pointer selection and dismissal clear trigger focus, even after Tab. Pass outside clicks through to the clicked control. Check both input paths with `ASKY_INTERACTION_GROUP=select python3 App/Tests/run-settings-regression.py --settings-interactions`.

Set `ASKY_SELECT_IMAGES` to an existing directory with the Select interaction group and `--design-system-storybook` to capture Window Rooms and inline/field comparisons at 2×. Run the `shortcuts` interaction group to verify the filter morph.

Check forward and reverse Tab with `run-launcher-window-regression.py --forms` and `run-settings-regression.py --form-polish`. E42 guards both window routes and the shared anchor.
