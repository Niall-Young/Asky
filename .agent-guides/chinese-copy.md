---
description: Use when writing, previewing or verifying localized UI copy in any language, including tooltips and transient feedback.
---

Never join Asky UI labels, values, statuses or other fields with `·` or `•`. In metric and key-value overlays, use a secondary label, a flexible spacer and a primary trailing value, or separate lines with a clear hierarchy. Preserve punctuation in external metadata, parsed link titles and user content. List markers and credential masks are separate from field separators.

Keep Settings section headings distinct from their first row in each language. Use an action for a toggle and include its localized wording in Settings search.

Follow E2 in `scripts/check-repo-rules.py` in both the app and previews. Chinese system copy must not end in `。`. Keep sentence breaks within the message.

Render previews from the localized values and check the displayed text. A localization key may still contain the final punctuation, and dynamic messages can bypass the static check.
