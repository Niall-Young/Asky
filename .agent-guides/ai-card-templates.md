---
description: Use when adding or changing AI chat confirmation, result, file, artifact or status cards.
---

Build every AI output card from `App/Sources/Agent/CardTemplates/`. Keep data parsing, authorization and callbacks in the feature. Never duplicate a bubble shell, divider or button style.

```swift
ChatCardShell(.result, grouping: grouping, identifier: "result-" + id,
              menu: ChatCardMenu(onCopy: copy, onReply: reply, onShare: share)) {
    ChatCardHeader(title: .plain(title), icon: .dataSource(source), trailing: .badge(status))
} content: {
    ChatCardDetailList {
        ChatCardDetailRow(label: label) {
            ChatCardDetailText(text: path, isFileName: true)
        }
    }
} footer: {
    .passive(.single(.init(title: actionTitle, identifier: "open-" + id, action: open)))
}
```

## Header and footer contracts

- Pass `ChatCardTitle.plain` for display titles and `.fileName` for files. Keep question marks, exclamation marks, trailing periods and middle-dot joins out of source and translated titles. Dynamic titles are normalized at the boundary. Keep original file paths for I/O.
- Choose `ChatCardIcon.dataSource` or `.fallbackSymbol` for an unknown tool. Omit the icon for a filename. Trailing information uses `.none`, `.badge`, `.remainingCount` or `.metadata`.
- For controls, use `.iconActions([.expand(action: preview, accessibilityLabel: previewLabel), .copy(text: text, accessibilityLabel: copyLabel)])`. Use one to three icons, including `.revealInFinder` and `.action(symbol:accessibilityLabel:action:)`. The shared `ChatRichBlockActionBar` handles 6 pt spacing, hover styling, click-to-expand actions, preview suppression in modals and a 900 ms checkmark plus toast after successful Copy.
- Omit the footer or return `.none` for display-only cards. `ChatCardShell` applies a single 16 pt inset on every outer edge. Reserve 12 pt spacing for the inner divider. Return nil for missing content to omit the divider.
- Results and files use `.passive` with `.single`, `.stacked` or `.inlinePair`. All actions are neutral. Use the diff initializer of `ChatCardAction` for a comparison popover. Generated files use the inline pair.
- Confirmations and form submissions use `.decision(primary:secondary:)`. Only the first full-width action is high contrast. Supply up to two secondary actions. Gate session approval through `ConfirmationCenter`. Never tint Delete red.

## Five body styles

| ChatCardBodyStyle | Use |
| --- | --- |
| openContent | The shell aligns schedules, changes, maps, routes and lists directly on its surface. |
| fadedInsetPreview | Text, Markdown, code, CSV, RTF, HTML and long post excerpts share a 54/74/90/100% opacity mask over the entire inset. |
| mediaStage | Photos, PDF, SVG, video and galleries retain their entire image. Link covers follow the grouped shape. |
| tintedDataBlock | Commands, line and inline diffs, Markdown code, tables and Mermaid share a subtle fill. Keep semantic colors inside the comparison. |
| interactiveForm | ChatCardBody owns field spacing and control geometry. Use ChatCardFormField for required markers, options, temporal inputs and read-only values. |

- Link covers and forms embedded in prose use the corresponding `ChatCardTokens` geometry. Keep reveal overlays in sync. No outer stroke.
- E9 requires `.pressScale` on action buttons and `.pressless` on static cards and rows. E11 requires `.fileNameLineLimit` on truncated paths and filenames.
- After a Debug build, run `python3 App/Tests/run-agent-reply-regression.py --card-templates` for hidden-window checks and the light/dark PNG. Set `ASKY_CARD_SHOWCASE` to choose its destination.

## Card and slot index

| Surface | Variants and composition |
| --- | --- |
| Confirmation | Use the approval shell with a count, external caller notice, schedule, command, properties, changes and notices. Leave session eligibility to ConfirmationCenter. |
| Calendar and reminders | calendarEvent, calendarSchedule, reminder, reminderList use ChatCardScheduleRow and ChatCardTimeDateRow. Use ChatCardDetailRows for capped lists. |
| Summaries | note, messagesDraft, shortcut, calculation and systemCapability use ChatCardDetailHeading and ChatCardDetailText. Omit absent actions. |
| Entries | memory, snippet, bookmark and clipboardItem use a summary or ChatCardEntryList with ChatCardBullet. Keep five visible rows and a remainder count for longer batches. |
| Maps | mapRoutes uses ChatCardRouteList with aligned durations. mapPlaces uses a heading and address per place. |
| Changes | Use ChatCardChangeRow with ChatCardValue for text and aligned time/date fields. Put the new value above the struck original. ChatCardCommandBlock wraps commands. Show full authorization details. Use ChatCardProperty with isFileName for compact paths. |
| Diff | Pass distinct before/after strings through ToolResultDiffContent. Attach ChatCardDiffView to the secondary button. QuickActionDiff handles inline text. ChatCardLineDiff and ChatCardDiffLines handle multiline edits. ChatCardChangeBadge renders one monospaced `+3 / -2` summary in the line colors. Omit empty sides and their slash. Copy the unannotated new text. |
| Files | ChatCardFilePreview uses ChatCardPreviewFrame for Markdown, code/text, tables, rich text, HTML, PDF, image and video. An unavailable preview keeps its stage. A missing file drops the stage and actions. |
| Links and citations | Preserve compact, snippet, post and cover stages in ChatLinkCard. Use ChatCardMenuModifier and the link surface tokens. ChatCardSourceList hosts the citation rows inside the existing glass panel. |
| Media and rich content | Use ChatImageGallery for single and multiple images. Keep ChatRichBlockActionBar for code, Mermaid and tables. Preserve snapshot and preview-specific controls. |
| Forms | Embed ChatCardFormField in ChatFormView for text, radio/custom, multi, date, time, datetime, duration and three ranges. Wrap the entire reply, including introductory prose, in `chatCardReply` with one `ChatCardReplySurface` (24/6 pt corners, 16 pt insets). Use continuous 10 pt control corners. Allow 14 pt after prose, 10 pt below labels, 8 pt between options and 16 pt between fields and before Submit. Never add padding to the last control. Keep incomplete, submitted and inactive states distinct. |
| Status | Use chatCardMessage for narration, typing, long waits, stalled requests, notices (including SOUL.md) and errors. Keep cardless tools hidden. |
| Outside the transcript | ReminderBannerCard retains its floating stack. ChatShareCardRenderer retains its export canvas. Reuse geometry tokens without adding another bubble. |

The typed icon slot delegates to `DataSourceIcon` for approval and result headers, including history. Reuse the original Launcher command artwork and native application icons. Use the neutral 24 pt tile with a 14 pt glyph for unknown tools and external MCP requests. Verify artwork with `python3 App/Tests/run-launcher-window-regression.py --command-artwork`.

Run `python3 App/Tests/run-agent-reply-regression.py --card-catalog` after a Debug build. The hidden renderer writes both schemes, `ai-card-logos-diff-fixed.png`, a 2× light and dark form close-up (`ai-card-form-padding-fixed.png`) and the three-section `ai-card-system-spec-sheet.png` to `build/` or `ASKY_CARD_CATALOG`. Add a named sample with each new structure in `App/Tests/ChatCardCatalogRegression.swift`. Never present the popover or activate a window for capture.

The pre-commit hook and `./scripts/check.sh` run E1–E37. E36 rejects custom bubble materials, punctuated titles, oversized action groups, manual button emphasis, raw header icons, text Copy controls and unregistered body treatments. It compares Swift case declarations with the catalog fixtures without building the app. In `ChatCardCatalogRegression.swift`, add a real `card` sample per `ToolResultCard.Kind`, a `field` in a rendered form per `ChatForm.Field.Kind` and a representative tool in `verifyArtwork` per `DataSourceID`. Keep rendering switches exhaustive. Run `./scripts/check.sh --app` for signed Debug verification, hidden-window layout and action checks, rendered asset checks and the actual sample coverage assertions.
