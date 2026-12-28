---
description: Use when adding or changing scrollable content, including lists, menus, popovers, previews and editors.
---

Use Asky’s shared fading scroll indicator for both axes. Prefer `AskyScrollView` (pass `.horizontal` for horizontal scrolling) or the existing surface wrapper such as `SettingsScrollView` or `LauncherScrollView`.

E24 checks each SwiftUI `ScrollView` and `List` independently. A custom layout must attach `ScrollIndicatorProbe` to the content and use `.settingsScrollIndicator` or `.scrollIndicators(.never)` with a `FadingScrollIndicator` overlay. Hiding the system indicator alone leaves the user without a scroll thumb.

For AppKit lists and previews, call `installAskyFadingViewport(axes:header:)` to install the shared indicator and the [E41 gradient and progressive blur](control-appearance.md). Use `installAskyScrollIndicator(axes:)` alone inside bordered multiline editors. The diff check rejects new assignments that enable native vertical or horizontal scrollers.

Keep hover highlights independent of scroll requests. Use `PointerHoverGate` when moving rows can change the highlight under a stationary pointer. Trigger `scrollTo` from explicit navigation and verify that hovering a partially visible first row preserves the scroll offset. E25 catches direct hover assignments that drive `scrollTo` through `onChange` in the same view.

All menus, pickers and Launcher results stop at the first and last items, including More (⌘K) and grouped or plugin results. Use `MenuSelectionNavigation` and skip unchanged destinations. Repeated Up or Down at an edge must leave the selection, navigation revision and scroll position unchanged. Never wrap to the opposite end.
