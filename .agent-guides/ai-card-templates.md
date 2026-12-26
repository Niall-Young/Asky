---
description: Use when adding or changing AI chat confirmation, result, file, artifact or status cards.
---

Build every AI output card from `App/Sources/Agent/CardTemplates/`. Keep data parsing, authorization and callbacks in the feature. Never duplicate a bubble shell, divider or button style.

```swift
ChatCardShell(.result, grouping: grouping, identifier: "result-" + id,
              menu: ChatCardMenu(onCopy: copy, onReply: reply, onShare: share)) {
    ChatCardHeader(title: title, icon: .dataSource(source), trailing: .badge(status))
} content: {
    ChatCardDetailList {
        ChatCardDetailRow(label: label) {
            ChatCardDetailText(text: path, isFileName: true)
        }
    }
} footer: {
    ChatCardActionBar(layout: .stacked) {
        ChatCardActionButton(title: actionTitle, identifier: "open-" + id, action: open)
    }
}
```

## Contract and checks

- `ChatCardShell` accepts only a `ChatCardHeader` and an optional `ChatCardActionBar`. Choose `ChatCardIcon.dataSource` or `.fallbackSymbol` for an unknown tool. Omit the icon for a filename. Choose `ChatCardHeaderTrailing.none`, `.badge`, `.remainingCount`, `.metadata` or `.copyIcon(action:tooltip:)`. Return true only after a successful copy.
- Use only unmodified `ChatCardActionButton` values with `.primary` or `.secondary` in the action bar. Use its diff initializer for a comparison popover.
- Let `ChatCardShell` apply the 16 pt bottom inset once, including header-only and footerless cards.
- Use the icon-only `ChatRichBlockActionBar` for top-right Copy, with localized help and the chat success toast. Keep text actions in the footer.
- Use `.approval` with a full-width `.approval` action bar. Gate session approval through `ConfirmationCenter`. Keep Delete neutral, including hover. Never use red.
- Use `.file` with a filename header, `ChatCardPreviewFrame` and `.inlinePair`. Omit unused slots or return `nil` to remove their spacing and divider.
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
| Media and rich content | Use ChatImageGallery for single and multiple images. Use chatCardMediaSurface for media and embedded code. Keep ChatRichBlockActionBar for code, Mermaid and tables. Preserve snapshot and preview-specific controls. |
| Forms | Embed ChatCardFormField in ChatFormView for text, radio/custom, multi, date, time, datetime, duration and three ranges. Share chatCardMessage with prose. Keep incomplete, submitted and inactive states distinct. |
| Status | Use chatCardMessage for narration, typing, long waits, stalled requests, notices (including SOUL.md) and errors. Keep cardless tools hidden. |
| Outside the transcript | ReminderBannerCard retains its floating stack. ChatShareCardRenderer retains its export canvas. Reuse geometry tokens without adding another bubble. |

The typed icon slot delegates to `DataSourceIcon` for approval and result headers, including history. Reuse the original Launcher command artwork and native application icons. Use the neutral 24 pt tile with a 14 pt glyph for unknown tools and external MCP requests. Verify artwork with `python3 App/Tests/run-launcher-window-regression.py --command-artwork`.

Run `python3 App/Tests/run-agent-reply-regression.py --card-catalog` after a Debug build. The hidden renderer writes both schemes and `ai-card-logos-diff-fixed.png` to `build/` or `ASKY_CARD_CATALOG`. Add a named sample with each new structure in `App/Tests/ChatCardCatalogRegression.swift`. Never present the popover or activate a window for capture.

The pre-commit hook and `./scripts/check.sh` run E1–E36. E36 rejects custom bubble materials, unsafe card actions, raw header icons and text Copy controls. It compares Swift case declarations with the catalog fixtures without building the app. In `ChatCardCatalogRegression.swift`, add a real `card` sample per `ToolResultCard.Kind`, a `field` in a rendered form per `ChatForm.Field.Kind` and a representative tool in `verifyArtwork` per `DataSourceID`. Keep rendering switches exhaustive. Run `./scripts/check.sh --app` for signed Debug verification, hidden-window layout and action checks, rendered asset checks and the actual sample coverage assertions.
