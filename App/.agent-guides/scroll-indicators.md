---
description: Use when adding or changing scrollable content, including lists, menus, popovers, previews and editors.
---

Use Asky’s shared fading scroll indicator for both axes. Prefer `AskyScrollView` (pass `.horizontal` for horizontal scrolling) or the existing surface wrapper such as `SettingsScrollView` or `LauncherScrollView`.

E24 checks each SwiftUI `ScrollView` and `List` independently. A custom layout must attach `ScrollIndicatorProbe` to the content and use `.settingsScrollIndicator` or `.scrollIndicators(.never)` with a `FadingScrollIndicator` overlay. Hiding the system indicator alone leaves the user without a scroll thumb.

For AppKit, call `installAskyScrollIndicator(axes:)` on the scroll view. The diff check rejects new assignments that enable native vertical or horizontal scrollers.
