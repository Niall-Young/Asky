---
description: Use when working on Design System tokens, components, blocks or Storybook, or styling back buttons, date and time pickers, Settings headers, rows and inputs, status HUDs and toasts, shortcut keycaps, Launcher answer cards, search bars, browser empty states, scrolling viewports, three-part headers and footers, two-column detail panes, link results, form layouts and checkboxes, labeled buttons, AI chat cards and composer slots, the chat avatar badge, or the user-selected brand color.
---

E46 covers Design System components, blocks, Debug Storybook and explicitly migrated Settings directories. Define raw color, typography, radius, stroke, shadow and blur values in `DesignSystem/Tokens`. Compose controls into blocks and page templates. Keep business data and side effects in callers. Use `DSLabel(value).dsTextStyle(...)` for static text. Set line height to font size + 8 pt and use a single baseline correction per font. Never shift words by their ink bounds. Native editors default to the control font and the shared editor offset, without static line boxes or baseline modifiers. Run `python3 App/Tests/run-settings-regression.py --design-system-storybook` against the Debug build and `python3 -m unittest discover -s scripts/tests` for the gate.

Default body text and form values to 14 pt Regular (400) with a 22 pt line height. Use at least 12 pt for gallery and component text, including Chinese, supporting text and table headers. Keep AI conversation body text at 14 pt with 22 pt line height. Leave ordinary text buttons free of decorative icons. Render production components directly in Storybook and verify reuse in source tests.

In the AI Storybook, host the production AgentView and its window surface with offline data. Keep scene controls outside the preview. Never recreate chat content, menus or shadows in the gallery.

E46 rejects optional projections such as `Binding($draft)` throughout DesignSystem. Use explicit getters and setters for optional editors and resolve mutable rows by stable ID on each access. During teardown, return a snapshot for missing values and ignore stale writes. Exercise removal during layout in the offscreen Storybook regression.

Use continuous 6 pt corners for DSButton, DSTag and inline select states. Keep ordinary labeled buttons text-only. Use DSLoadingIndicator beside the visible label while loading. Pause animation in hidden windows. Only DSSwitch uses a capsule. Only the glass navigation variant uses a circle. Keep buttons borderless at 24 pt with 10 pt side insets, or 8.5 pt before the loading indicator and 5.5 pt between it and the label. Center 14 pt icons in 24 pt square buttons. Tags are borderless at 20 pt with 8 pt insets. Use an 8 pt segment track and a concentric 6 pt selection inset by 2 pt.

Animate one selection surface between measured segment frames. Respect Reduce Motion. DSPathField uses a single 32 pt surface with 8 pt corners and a middle-truncated path. Separate the trailing 32 pt closed folder action by one physical pixel. Keep its background clear in every state and omit leading artwork. Compact and reorderable rows reveal a 20 pt minus button on row hover or keyboard focus. Keep its 24 pt hit target. Use surface.action from the moment it appears, then actionHover and actionPressed with the shared press scale.

Use HotKeyRecorderField.keyCaps(for:) and DSKeycaps throughout the Design System, including live keys and Esc. Leave the interior transparent and draw a 1 pt Border.keycap inner stroke. Standard keys use 20 pt squares, 5.5 pt continuous corners, 3 pt gaps and 6 pt horizontal padding for names. Center the short Control caret at 6.4 × 3.6 pt including its rounded 1.35 pt stroke. Use medium SF Symbols with 12 pt medium letters. Keep the original keycaps or Add Hotkey prompt in place throughout recording. Open DSHotkeyRecorderPopover anchored to the slot and keep HotKeyRecorderField as first responder. Show 28 pt live keys with 7 pt corners and 4 pt gaps in the panel. Use the shared native glass background for the bubble and arrow together. Pass the gallery glass override into the panel and verify blur over a contrasting backdrop in one composited scene. Reveal the 28 pt borderless hover surface and 20 pt clear action only for assigned shortcuts. Reserve reset buttons for standalone fields. Verify both appearances and the opened panel with the Storybook regression.

E46 fields use DSFieldVariant.settings by default for compact, regular, search, alias editors, paths, field selects and multiline text. Keep idle and hover strokes at 0 pt, change only the fill on hover and show a 1.5 pt focus ring during editing. Inset the subtle one-pixel folder divider by 6 pt vertically. Use .launcher for bordered Launcher parameters with a 1 pt inner stroke and translucent fill. Keep the bordered comparison in Components.

Use the shared neutral SolidWindowPalette.focusBorder for Border.focus and Interaction.focusRing in both appearances. Keep brand and accent colors out of focus indicators. Disable native focus effects on custom Design System controls and draw DSColor.Interaction.focusRing on the control itself. For sliders, ring only the thumb. Use the DINish-backed metricValue style for statistics.

Keep the Alias heading and both text states aligned 8 pt inside the 80 pt command table slot. The native alias editor matches the 13 pt body label with `aliasEditorOffset`. Verify the first letter stays within 0.5 pt on each axis through editing, submission and focus loss.

DSCommandTableBlock uses 46 pt rows with borderless idle alias and shortcut slots and a neutral 14 pt DSCheckbox. Omit the type column and persistent clear action. Only expanded groups have column headings. Pass the Settings header query to the table. Keep inline chevrons beside the title and animate clipped height in both directions with Reduce Motion support. Reserve trailing chevrons for navigation.

The new templates use 46 pt DSCell and 34 pt DSCompactListRow. Leave 8 pt below compact headers, 6 pt below lists and 12 pt at each end of dividers. Keep the existing 56 pt Settings rows and their interaction rules below until each page migrates. Preserve sidebar navigation, brand glow, pinned headers, scrolling blur and glass controls.

Keep the compact Launcher back chevron unbacked with a rectangular hit area and no hover change. Settings subpage headers use the 32 pt circular Liquid Glass control with local hover and a 0.75 pt fallback rim. Keep onboarding’s 38 pt circular glass back button. Preserve accessibility labels on all three (E14). Keep hover feedback on ordinary actions such as Cancel and Save.

When a Launcher search bar has a back button, keep it as the only leading control. Omit the command icon and its space so search text aligns with result titles.

When a create or edit form exists in the Launcher, open that form from Settings. Keep dialogs in Settings for workflows without a Launcher equivalent.

In side-by-side form rows, center the label on the first line of the control, including its top inset. Keep labels vertically centered beside single-line controls. Use `LabeledContent` inside `.alignHorizontalFormLabels()` so each column or dialog group sizes its leading label column to the widest visible label, capped at 45% of the available width. Recompute after localization or visibility changes. Leave vertical fields, spaced Settings list rows and trailing statistics alone.

In Launcher creation forms, keep only the back button in the top-left header (omit command icons and titles in form chrome), keep the 36 × 36 circular app menu button on the bottom-left of the footer, and place the exit (`Esc`), optional Ask AI, and completion actions together on the bottom-right. Keep the footer menu and trailing actions equally inset from the window edges with `GlassWindowLayout.edgeInset`. Never move Cancel or Save to match the narrower editor columns. Use `SettingsChoice` for type selectors. Keep labels aligned with the first row and field widths stable as rows are added or removed.

In three-part bars, center the middle control on the full bar with an overlay or ZStack. Use the measured gap between edge actions only to prevent collisions. In image previews, keep both outer actions at `GlassWindowLayout.edgeInset` even when expanded. Keep the zoom buttons equal in size and the percentage in a fixed-width slot. Check window and label centers within 0.5 pt with `--file-preview --offscreen` and `--composer-model`.

For contact phone numbers and email addresses, place each group's Add button beside the group label, above the first input row. Align it with the leading edge of the fields. Use a translucent neutral fill and match the fields' border and corner radius. Leave 12 pt between the button and the first row and between subsequent rows. Align the trailing edge of each input with the job title field. Place a neutral `trash` button outside the field so it does not reduce the input width.

Use the AI form's shared calendar and time pickers across the app. Use `FormTemporalInput` for individual fields and ranges, or `FormDateTimeInput` for side-by-side date and time controls bound to one `Date`.

Use medium weight (500) for Settings module titles. Align section headings with the leading edge of row content using the shared row inset.

Use `SettingsSection` for titled Settings groups and `SettingsSectionTitle` for custom list headers. Dim only the disabled rows with `rowsEnabled`. Use `SettingsTextStyle.helper` for subtitles and footers. Keep “Enable …” switches on a single 56 pt row without a subtitle.

Keep Settings list search and filter controls outside the list card. In a section header, place the title on the left and the controls on the right.

Use icon-only refresh actions in Settings. Put page-wide refresh actions in the header with `SettingsPageIconAction`, 8 pt before search when both are present. Reserve `SettingsRefreshButton` for section and row actions. Preserve the full localized name in help and accessibility labels and show the refresh indicator while loading.

In memory management, including archived records, never use red for Delete. Match the neutral Show in Finder icon and keep the deletion confirmation free of destructive tint.

E45 covers Settings and onboarding. Use SettingsStatusBadge for status and SettingsTag for source labels and MCP tool permissions. Use `DSRadius.shape(DSRadius.sm)` for migrated shared surfaces. Unmigrated tags retain their 20 pt capsule with 8.5 pt horizontal insets and no outline or minimum width. Keep the original type size. Use neutral ink at 5.5% in light mode and 8% in dark mode for the fill, or semantic color at 11% and 16% for status. Distinguish tool permissions by text alone. Omit routine enabled or disabled badges beside navigation chevrons. Preserve authorization, installation, connection diagnostics and meaningful counts.

Use the same 56 pt `settingsCardRow()` height and vertical padding for all single-line Settings cells, including command rows with shortcuts and checkboxes. Let multiline rows grow with the same insets. In `SettingsIconLabel`, mark the title with `.settingsRowTitle()` so the artwork centers on its first line. Keep trailing controls centered in the row. Verify with `python3 App/Tests/run-settings-regression.py --cell-layout`.

Use SettingsButton for labeled actions throughout Settings and onboarding, including footer actions. Keep the existing fonts, including 14 pt regular in Settings rows and 13 pt medium on onboarding cards. Use 24 pt high actions with continuous 6 pt corners on migration. Unmigrated renderers retain the existing capsule and 12 pt side insets, with 10 pt leading for an icon. Never impose a width or minimum width. Center progress in the same frame. Keep icon-only hit areas unchanged.

Use SettingsActionPhase for neutral SwiftUI actions and AppKit editor buttons. Fill with black at 7.5%, 11.5% and 15.5% in light mode and white at 10%, 14.5% and 18.5% in dark mode for idle, hover and press. No stroke, shadow or rim in any state. Preserve the native keyboard focus ring and the opaque accessibility fallback. Keep unmigrated controls on SettingsControlSurface until their page adopts DSFieldVariant. Verify with --cell-layout, --button-states, --settings-interactions and --dialog-surfaces.

When a Settings row or group identifies the data to clear, use the localized “清空” label. Keep the specific object in confirmation dialogs and leave icon-only actions intact.

For Settings external links, reuse `SettingsLinkLabel` with the original 14 pt MingCute `arrow.up.right` artwork. Keep 8.5 pt of visible ink and a 7.5 pt visible gap after the text. Use secondary gray for both and transition to the primary text color on hover. Check the About rows at native resolution in both themes with `python3 App/Tests/run-settings-regression.py --about-page`.

E43 keeps Settings rows and dialogs stable. Never append error text or recovery buttons beneath a control. Keep page loads, background checks, focus changes and turning switches or checkboxes off silent. When a user explicitly enables an option or invokes an action and it fails, restore the effective value and show one `app.settingsToast`.

Use `statusToastLayout` for desktop HUDs, Settings, in-window toasts and pin zoom or opacity feedback. Keep single-line capsules 40 pt tall with or without an action and 16 pt horizontal padding on sides without an action. Use the shared `ToastActionButton` for Settings and desktop HUD actions. Its 13 pt medium label has 12 pt horizontal padding. Inset the translucent capsule 6 pt from the top, bottom and trailing edges, including when the message wraps. Keep the full button frame clickable and pass through outside it. Run `python3 App/Tests/run-settings-regression.py` separately with `--toast` and `--settings-interactions` to check silent refreshes and disables, rollback, concentricity, hit testing and card positions.

Never paint a hover background or overlay across a cell inside a grouped card in Settings, dialogs or onboarding. For a clickable row (including suggestions, navigation and links), use `.contentShape(Rectangle())` and `.buttonStyle(.pressless)`. Keep hover feedback local to independent buttons. Reserve menu row styles for actual menu options. Sidebar navigation and Launcher and Clipboard results keep their own highlights. E9 checks Settings card rows.

Keep ordinary Settings toggles and configuration labels text-only. Preserve icons that identify specific apps, browsers, website searches and commands, including the selected app in a picker.

Keep the Settings window top edge fixed when restoring its standard height with the green button.

Group Notes folders by account in section headers. Use `SettingsFolderLabel` for Notes, file search and skill directories on a single 56 pt row. Use the same 16 pt MingCute folder glyph for every folder, including Recently Deleted. Align folder and add glyphs with the divider inset, without tiles or extra padding. Keep trash glyphs for removal actions.

In Settings lists, use `SettingsListGlyph` for leading monochrome icons, including add actions. Apply `.settingsListIcon()` to command artwork. Use `SettingsMetrics.listIconSpacing` between the icon and title so add rows and items share the same alignment.

Align the trailing edge of each 16 pt icon slot with the card divider. Center chevrons in that slot and apply `.settingsTrailingIcon()` to the last action so its 28 pt hit area leaves the slot centered. Keep alias and shortcut prompts on the same baseline with `SettingsCommandPrompt`. Verify both alignments with `ASKY_INTERACTION_GROUP=precision python3 App/Tests/run-settings-regression.py --settings-interactions`.

Use `LauncherSingleColumn` and `LauncherField` for single-column Launcher forms. Use `LauncherEditorColumns` for two-column editors such as Snippets, Quicklinks and Quick Actions. Center the two equal-width columns as a group. Use one aligned leading label column in wide forms. In both columns of a split editor, place every label 6 pt above its field. Use `LauncherFormLabel` and the `.launcher` field surface throughout, including paths, pickers and multiline editors. Keep leading checkboxes 8 pt from their labels in both layouts. Use the small native macOS switch through `.settingsSwitch` in Settings. Reserve the selected brand color for these switches when on, Settings radio buttons, the soft glow at the bottom of the Settings sidebar, the user's chat bubbles, and the brief flash on the alignment guides that snap the launcher or Settings window (the horizontal guide for top alignment, both vertical guides together for horizontal alignment). Keep the glow behind the list so text and icons stay fully visible. Use neutral colors for other actions and selections. Convey deletion risks through the confirmation text.

Use `SettingsCommandRow` for command and shortcut lists. Keep the icon and title on the left. Keep the application, system settings and window tiling destinations together in the final Global Shortcuts card. Show individual application matches only during a search. In Settings › Shortcuts, put row actions after the recorder in place of the enable checkbox. Only this page offers command and shortcut resets or a clear shortcut action. On feature rows with an enable checkbox, keep the checkbox at the end and place other actions before the fields. Clear a shortcut with Delete in its recorder.

Use `SettingsRecordActions` for editable, deletable records. Place More after the alias and recorder, with only Edit and Delete and a neutral trash icon. Double-click edits the record. Omit per-record checkboxes and treat legacy disabled records as available. Keep built-in command checkboxes and parent switches. Run `python3 App/Tests/run-settings-regression.py --form-polish` for geometry, menu and hover checks.

In Settings, show the Launcher snippet list glyph without its box beside each snippet's name and preview. Custom Quicklinks use a single row with the Launcher’s purple gradient tile, white glyph and name. Keep their quick menu animation and omit the URL preview. Use the link glyph when no icon is selected. Use the neutral outlined `SettingsCheckboxStyle` for Settings checkboxes. Configured Providers lists connections by icon and provider name. Keep model selection in the chat composer and Quick Actions.

In Launcher browser results and Quicklink lists, show the title and keep URLs in hover help. Use the host for untitled pages. Keep local file paths visible for Quicklinks.

For unmigrated Settings fields preserve the existing input chrome. Keep idle command aliases and shortcut slots transparent. Align the first bound keycap with the start of the empty recorder prompt.

Put each list's creation actions first, above its items or empty state. Use one `SettingsListAddRow` per action with a left-aligned title and a trailing chevron. Keep `add-square` for creation. Distinguish adjacent actions by meaning, using `arrow.down.to.line` for imports and `macwindow.on.rectangle` for capturing current windows. Keep the existing creation flow. Keep list add actions out of page and section headers. Dialogs and buttons that submit an inline input keep their own placement.

Match labeled buttons to the surface behind them. Use Liquid Glass buttons only on glass windows or glass dialogs. On other solid surfaces outside Settings and onboarding use rounded rectangles with height suited to the layout.

The “Asky” nameplate below the chat avatar is part of the avatar badge. Keep its Liquid Glass capsule when restyling buttons.

Outside the Design System use `KeycapBadge` for shortcut badges in recorders, footers, menus and result rows. Keep modifier symbols and text optically centered to within 1 pt. Use the shared DINish Bold font for numeric answer cards.

Use `SearchEmptyState` with a scene-specific 120 × 84 pt `LauncherIllustration` and one short localized title. Hide the illustration when height is limited. For a completed nonempty search with no matches in `scr`, `sn` or `ql`, show the creation action only in the footer. Return opens a prefilled form and Esc returns to the search. Check both appearances with `python3 App/Tests/run-settings-regression.py --launcher-visuals`.

In the Snippets (`sn`) and Script Commands (`scr`) browsers, show the configured alias through `PluginListRow.listSubtitle` and use the same trimmed value in the detail pane. Leave missing or whitespace-only aliases blank. Keep the trailing slot empty in run history (`scrh`) and other history lists without triggers. Show timestamps only in the detail pane.

E41 pairs progressive blur with the Launcher opacity curve on every exposed vertical viewport. Keep fitting content clear. Enable the top effect only after scrolling and remove the bottom effect within 1 pt of the end. The outer Storybook viewport, main Settings sidebar and detail pages have no footer. Keep their bottom opacity at 100% and bottom blur at zero throughout scrolling, including legacy grouped forms. Use the natural top ramp under the traffic lights and search field without a hard cutoff. Embedded previews and dialogs with zero header inset keep both edges. Run `python3 App/Tests/run-settings-regression.py --settings-scroll-samples` to compare the bottom pixels against the same artwork further inside each pane. Apply `scrollEdgeFade` before the indicator and keep fixed controls and borders outside the effect. Use `installAskyFadingViewport` for native previews and lists. Bordered multiline editors retain their own interior scrolling.

Use one shell-wide `LauncherEditorScrollView` in `LauncherEditorColumns` for scripts, snippets, quicklinks, quick actions and plugin columns. Keep the left editor in a fixed overlay outside the clip, gradient and blur. Only the right half scrolls under the header and footer. Match their heights in the document padding. Keep the 640 pt group centered with a 24 pt gap. Align the thumb with single-column forms at 8 pt from the shell edge. Route wheel events to the page except over an overflowing text editor.

For an editable field with a trailing action, use `LauncherEditorField` with `trailingAction` and `LauncherEditorAccessoryLabel`. The Quicklink icon picker and Script working directory share a 1 × 18 pt divider and a 44 × 28 pt button.

Run `python3 App/Tests/run-launcher-window-regression.py --forms` for wheel routing, the focus loop and footer insets. Run `python3 App/Tests/run-settings-regression.py --form-polish` for fixed editor geometry, stroke pixels, progressive blur and the 2× comparison at three scroll positions.

In two-column Launcher and Clipboard detail panes, use `PreviewDetailPane` so the upper preview stage keeps a fixed height and overflowing metadata rows scroll independently below the divider rather than squeezing the preview.

In AI chat and composer UI, reuse shared card templates, color tokens, and button styles (`ChatCardShell`, `ChatCardTokens`, `ComposerQuoteBanner`, and the composer's `showsCardsSlot` container) instead of inventing new card chrome, custom shadows, or bespoke corner radii.

Size the chat composer’s reasoning trigger to the current single-line title. Keep 5 pt between the provider icon, title and chevron. Outgoing titles must never affect layout. Animate width and editor reflow together and honor Reduce Motion. Run `python3 App/Tests/run-agent-reply-regression.py --composer-model` for all eight languages and both directions of the inline-to-expanded transition.
