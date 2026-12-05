# Asky

UI: pressing a control must never change its color or size — only hover may. Use `.pressless` instead of `.plain`; `scripts/check-repo-rules.py` (E9) rejects pressed-state styling.

Run `./scripts/check.sh` after Swift changes. For App builds: `xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`.
