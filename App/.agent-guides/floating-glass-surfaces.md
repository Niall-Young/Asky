---
description: Use when creating or modifying floating glass windows, SurfacePanel HUDs, tooltips, popovers, or window-level Liquid Glass surfaces and fallbacks.
---

Window-level floating glass surfaces (`WindowSurface.glassContentView` and `SurfacePanel.setSurface(..., glass: true)`) only draw native AppKit glass (`NSGlassEffectView`) while Liquid Glass is enabled on macOS 26+ without Reduce Transparency or Increase Contrast. Whenever Liquid Glass is turned off, the host switches to `LegacySurfaceContainerView`.

- Always pair every `WindowSurface.glassContentView(...)` and `SurfacePanel.setSurface(..., glass: true)` view with `.windowSurfaceBackground(in: shape)` matching the window's shape (`Capsule()` with `circular: true` for pill surfaces; `RoundedRectangle(cornerRadius: ..., style: .continuous)` for rounded panels). `scripts/check-repo-rules.py` (E26) enforces this pairing and ensures `LegacySurfaceContainerView` keeps its behind-window `NSVisualEffectView` + wash backing.
- If a SwiftUI view (such as a toolbar or inspector) is reused in both an in-window overlay and a standalone `SurfacePanel`, keep the reusable view itself background-free and apply `.nativeGlassBackground(..., followsLiquidGlassSetting: true)` at the in-window host site and `.windowSurfaceBackground(in:)` at the `SurfacePanel` host site.
- For in-window floating chrome that should follow the Liquid Glass preference (without hosting its own `SurfacePanel` glass container), use `.nativeGlassBackground(in: shape, followsLiquidGlassSetting: true)` so the fallback branch renders SwiftUI material + `SolidWindowPalette.frostedWindowWash` + `frostedWindowBorder`.
- Test every new or modified floating surface with `SurfaceCompatibility.state.liquidGlassEnabled` set to both `false` and `true` (and verify `LegacySurfaceContainerView` contains a `.behindWindow` `NSVisualEffectView` when Liquid Glass is off).
