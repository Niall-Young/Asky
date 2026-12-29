---
description: Use when styling back buttons, date and time pickers, Settings headers, rows and inputs, status HUDs and toasts, shortcut keycaps, Launcher answer cards, search bars, browser empty states, scrolling viewports, three-part headers and footers, two-column detail panes, link results, form layouts and checkboxes, labeled buttons, AI chat cards and composer slots, the chat avatar badge, or the user-selected brand color.
---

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

E45 keeps Settings tags rectangular with continuous corners. Use `SettingsStatusBadge` at the row edge (26 pt high, 8 pt radius) and its `.inline` placement beside titles or inside fields (20 pt high, 6 pt radius). Use `SettingsTag` for source labels and external MCP tool permissions. It reuses the neutral gray `LauncherCommandTag` (18 pt high, 6 pt radius). Distinguish tool permissions by text alone.

Use the same 56 pt `settingsCardRow()` height and vertical padding for all single-line Settings cells, including command rows with shortcuts and checkboxes. Let multiline rows grow with the same insets. In `SettingsIconLabel`, mark the title with `.settingsRowTitle()` so the artwork centers on its first line. Keep trailing controls centered in the row. Verify with `python3 App/Tests/run-settings-regression.py --cell-layout`.

Keep labeled Settings row buttons at 13 pt regular, 32 pt tall with an 8 pt continuous corner radius. Size them to the resting label and horizontal padding. Center progress within that width. Use the shared 0.75 pt secondary border at 6.5% black in light mode and 9% white in dark mode, increasing to 11% and 14% on hover. Verify with `--cell-layout` and `--button-states`.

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

Use `LauncherSingleColumn` and `LauncherField` for single-column Launcher forms. Use `LauncherEditorColumns` for two-column editors such as Snippets, Quicklinks and Quick Actions. Center the two equal-width columns as a group. Use leading checkboxes in both Launcher form layouts. Use the small native macOS switch through `.settingsSwitch` in Settings. Reserve the selected brand color for these switches when on, Settings radio buttons, the soft glow at the bottom of the Settings sidebar, the user's chat bubbles, and the brief flash on the alignment guides that snap the launcher or Settings window (the horizontal guide for top alignment, both vertical guides together for horizontal alignment). Keep the glow behind the list so text and icons stay fully visible. Use neutral colors for other actions and selections. Convey deletion risks through the confirmation text.

Use `SettingsCommandRow` for command and shortcut lists. Keep the icon and title on the left. In Settings › Shortcuts, put row actions after the recorder in place of the enable checkbox. Only this page offers command and shortcut resets or a clear shortcut action. On feature rows with an enable checkbox, keep the checkbox at the end and place other actions before the fields. Clear a shortcut with Delete in its recorder.

Use `SettingsRecordActions` for editable, deletable records. Place More after the alias and recorder, with only Edit and Delete and a neutral trash icon. Double-click edits the record. Omit per-record checkboxes and treat legacy disabled records as available. Keep built-in command checkboxes and parent switches. Run `python3 App/Tests/run-settings-regression.py --form-polish` for geometry, menu and hover checks.

In Settings, show the Launcher snippet list glyph without its box beside each snippet's name and preview. Custom Quicklinks use a single row with the Launcher’s purple gradient tile, white glyph and name. Keep their quick menu animation and omit the URL preview. Use the link glyph when no icon is selected. Use the neutral outlined `SettingsCheckboxStyle` for Settings checkboxes. Configured Providers lists connections by icon and provider name. Keep model selection in the chat composer and Quick Actions.

In Launcher browser results and Quicklink lists, show the title and keep URLs in hover help. Use the host for untitled pages. Keep local file paths visible for Quicklinks.

Keep rounded input borders visible at rest except for inline command aliases and shortcut recorders. Show their background and border only during editing or validation. Align the first bound keycap with the start of the empty recorder prompt.

Put each list's creation actions first, above its items or empty state. Use one `SettingsListAddRow` per action with a left-aligned title and a trailing chevron. Keep `add-square` for creation. Distinguish adjacent actions by meaning, using `arrow.down.to.line` for imports and `macwindow.on.rectangle` for capturing current windows. Keep the existing creation flow. Keep list add actions out of page and section headers. Dialogs and buttons that submit an inline input keep their own placement.

Match labeled buttons to the surface behind them. Use Liquid Glass buttons only on glass windows or glass dialogs. On solid surfaces such as Settings and AI chat, use solid rounded rectangles like the Settings buttons, with height suited to the layout. Avoid capsules there.

The “Asky” nameplate below the chat avatar is part of the avatar badge. Keep its Liquid Glass capsule when restyling buttons.

Use `KeycapBadge` for shortcut badges in recorders, footers, menus and result rows. Keep modifier symbols and text optically centered to within 1 pt. Use the shared DINish Bold font for numeric answer cards.

Use `SearchEmptyState` with a scene-specific 120 × 84 pt `LauncherIllustration` and one short localized title. Hide the illustration when height is limited. For a completed nonempty search with no matches in `scr`, `sn` or `ql`, show the creation action only in the footer. Return opens a prefilled form and Esc returns to the search. Check both appearances with `python3 App/Tests/run-settings-regression.py --launcher-visuals`.

In the Snippets (`sn`) and Script Commands (`scr`) browsers, show the configured alias through `PluginListRow.listSubtitle` and use the same trimmed value in the detail pane. Leave missing or whitespace-only aliases blank. Keep the trailing slot empty in run history (`scrh`) and other history lists without triggers. Show timestamps only in the detail pane.

E41 pairs progressive blur with the Launcher opacity curve on every exposed vertical viewport. Keep fitting content clear. Enable the top effect only after scrolling and remove the bottom effect within 1 pt of the end. The main Settings sidebar and detail pages have no footer. Keep their bottom opacity at 100% and bottom blur at zero throughout scrolling, including legacy grouped forms. Use the natural top ramp under the traffic lights and search field without a hard cutoff. Embedded previews and dialogs with zero header inset keep both edges. Run `python3 App/Tests/run-settings-regression.py --settings-scroll-samples` to compare the bottom pixels against the same artwork further inside each pane. Apply `scrollEdgeFade` before the indicator and keep fixed controls and borders outside the effect. Use `installAskyFadingViewport` for native previews and lists. Bordered multiline editors retain their own interior scrolling.

Use one shell-wide `LauncherEditorScrollView` in `LauncherEditorColumns` for scripts, snippets, quicklinks, quick actions and plugin columns. Keep the left editor in a fixed overlay outside the clip, gradient and blur. Only the right half scrolls under the header and footer. Match their heights in the document padding. Keep the 640 pt group centered with a 24 pt gap. Align the thumb with single-column forms at 8 pt from the shell edge. Route wheel events to the page except over an overflowing text editor.

For an editable field with a trailing action, use `LauncherEditorField` with `trailingAction` and `LauncherEditorAccessoryLabel`. The Quicklink icon picker and Script working directory share a 1 × 18 pt divider and a 44 × 28 pt button.

Run `python3 App/Tests/run-launcher-window-regression.py --forms` for wheel routing, the focus loop and footer insets. Run `python3 App/Tests/run-settings-regression.py --form-polish` for fixed editor geometry, stroke pixels, progressive blur and the 2× comparison at three scroll positions.

In two-column Launcher and Clipboard detail panes, use `PreviewDetailPane` so the upper preview stage keeps a fixed height and overflowing metadata rows scroll independently below the divider rather than squeezing the preview.

In AI chat and composer UI, reuse shared card templates, color tokens, and button styles (`ChatCardShell`, `ChatCardTokens`, `ComposerQuoteBanner`, and the composer's `showsCardsSlot` container) instead of inventing new card chrome, custom shadows, or bespoke corner radii.

Size the chat composer’s reasoning trigger to the current single-line title. Keep 5 pt between the provider icon, title and chevron. Outgoing titles must never affect layout. Animate width and editor reflow together and honor Reduce Motion. Run `python3 App/Tests/run-agent-reply-regression.py --composer-model` for all eight languages and both directions of the inline-to-expanded transition.
