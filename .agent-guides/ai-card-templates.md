---
description: Use when adding or changing AI chat confirmation, result, file, artifact or status cards.
---

Build every AI output card from `App/Sources/Agent/CardTemplates/`. Keep data parsing, authorization and callbacks in the feature. Never duplicate a bubble shell, divider or button style.

```swift
ChatCardShell(.result, grouping: grouping, identifier: "result-" + id,
              menu: ChatCardMenu(onCopy: copy, onReply: reply, onShare: share)) {
    ChatCardHeader(title: title, trailing: .status(status)) {
        DataSourceIcon(source: source)
    }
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

- Use `.approval` with a full-width `.approval` action bar. Gate session approval through `ConfirmationCenter`. Keep Delete neutral, including hover. Never use red.
- Use `.file` with a filename header, `ChatCardPreviewFrame` and `.inlinePair`. Omit unused slots or return `nil` to remove their spacing and divider.
- Link covers and forms embedded in prose use the corresponding `ChatCardTokens` geometry. Keep reveal overlays in sync. No outer stroke.
- E9 requires `.pressScale` on action buttons and `.pressless` on static cards and rows. E11 requires `.fileNameLineLimit` on truncated paths and filenames.
- After a Debug build, run `python3 App/Tests/run-agent-reply-regression.py --card-templates` for hidden-window checks and the light/dark PNG. Set `ASKY_CARD_SHOWCASE` to choose its destination.
