# Asky

UI: pressing a control must never change its color or size — only hover may. Use `.pressless` instead of `.plain`; `scripts/check-repo-rules.py` (E9) rejects pressed-state styling.

Network: never change the user's system proxy or DNS to make a fetch work — the user depends on their proxy. Fix Asky instead: `PublicFetchPolicy.shared` skips address-range classification while a system proxy is enabled, because fake-IP proxies answer every name with their own reserved range. Keep that gate proxy-aware; never relax it for direct connections.

Run `./scripts/check.sh` after Swift changes. For App builds: `xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`.
