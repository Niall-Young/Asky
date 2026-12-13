# Asky

Before editing, identify the root and nested AGENTS.md files that apply to the affected paths. Check their adjacent `.agent-guides` directories and read entry descriptions first. Load only relevant guides and follow package references only when their conditions apply.

UI:
- Pressing a control must never change its color or size — only hover may. Use `.pressless` instead of `.plain`; `scripts/check-repo-rules.py` (E9) rejects pressed-state styling.
- Truncated filenames and file paths must always middle-truncate (keeping both leading context and trailing extension/suffix, e.g. `这是一...文件.md`). Use `.fileNameLineLimit(_:)` or `.truncationMode(.middle)`; `scripts/check-repo-rules.py` (E11) rejects tail/head truncation on filename text.
- Plugin command icons (Window Management, System Actions, Window Rooms, and future plugins) must use bundled MingCute icons via `LauncherFunctionIcon` with the same `20×20 pt` tile (`cornerRadius = 5`, `16×16 pt` MingCute glyph) and margins as system commands — never `Image(systemName:)` (SF Symbols). Register new keys in `scripts/mingcute-icons.json` and import via `scripts/import-mingcute-icons.py` (see `docs/plugins.md`); `scripts/check-repo-rules.py` (E5) enforces this.

Network: never change the user's system proxy or DNS to make a fetch work — the user depends on their proxy. Fix Asky instead: `PublicFetchPolicy.shared` skips address-range classification while a system proxy is enabled, because fake-IP proxies answer every name with their own reserved range. Keep that gate proxy-aware; never relax it for direct connections.

Run `./scripts/check.sh` after Swift changes (runs E1–E20 static invariants in `scripts/check-repo-rules.py`, diff review & targeted regression router `scripts/review-diff.py`, `MCPBridge` build, and `KulaCore` tests). Enable the local pre-commit gate with `git config core.hooksPath .githooks`. For App builds: `xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`.
