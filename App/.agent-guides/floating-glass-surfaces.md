---
description: Use when creating or modifying floating glass windows, SurfacePanel HUDs, tooltips, popovers, or window-level Liquid Glass surfaces and fallbacks.
---

Choose the material by the purpose of the surface, including when a control is hosted in its own AppKit panel.

- The Liquid Glass preference controls window backdrops only (`GlassScope.window`). Keep intentionally solid or frosted windows unchanged. On macOS 26+ buttons, capsules, toolbars, menus and pickers use native glass even with the preference off. Use `.nativeGlassBackground(in:)` for controls and `SurfaceCompatibility.usesNativeGlassControl` for matching hover, shadow and morph behavior.
- Keep Reduce Transparency, Increase Contrast and explicit opaque rendering intact. Unsupported systems and Debug flags `--preview-legacy-material` or `--preview-macos14` disable glass for both scopes. Storybook overrides stay local and cannot enable unsupported glass.
- Pair `WindowSurface.glassContentView(...)` and `SurfacePanel.setSurface(..., glass: true)` with `.windowSurfaceBackground(in:)` on the hosted content. Match the shape and scope on both sides. Use `scope: .control` on both for a standalone toolbar or picker. Keep shared toolbar content background-free so each host supplies just one surface.
- E26 protects this pairing and the behind-window blur and wash in `LegacySurfaceContainerView`. Preserve the menu fallback backing on legacy systems. Avoid adding a second fallback layer beneath native menus when the window preference is off.
- After a Debug build, run `python3 App/Tests/run-launcher-window-regression.py --glass-scope` for both appearances with window glass on, off and forced legacy. Set `ASKY_GLASS_IMAGES` to an existing directory to save the offscreen captures.
