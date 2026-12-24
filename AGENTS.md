# Asky

Before editing, identify the root and nested AGENTS.md files that apply to the affected paths. Check their adjacent `.agent-guides` directories and read entry descriptions first. Load only relevant guides and follow package references only when their conditions apply.

Start with CodeGraph to explore the codebase, trace call chains, or assess the impact of a change.
Use the `codegraph_explore` MCP tool or run `codegraph explore "Who calls <symbol>?"` from the repository root.
If CodeGraph is unavailable or misses relevant code, use `rg` and inspect the source directly.

UI:
- Pressing a control must never change its color or size — only hover may. Use `.pressless` instead of `.plain`; `scripts/check-repo-rules.py` (E9) rejects pressed-state styling.
- Truncated filenames and file paths must always middle-truncate (keeping both leading context and trailing extension/suffix, e.g. `这是一...文件.md`). Use `.fileNameLineLimit(_:)` or `.truncationMode(.middle)`; `scripts/check-repo-rules.py` (E11) rejects tail/head truncation on filename text.
- Floating glass windows/panels created via `WindowSurface.glassContentView` or `SurfacePanel.setSurface(..., glass: true)` must always pair their hosted SwiftUI view with `.windowSurfaceBackground(in:)` so turning off Liquid Glass never renders a transparent surface; `scripts/check-repo-rules.py` (E26) enforces this.

Network: never change the user's system proxy or DNS to make a fetch work — the user depends on their proxy. Fix Asky instead: `PublicFetchPolicy.shared` skips address-range classification while a system proxy is enabled, because fake-IP proxies answer every name with their own reserved range. Keep that gate proxy-aware; never relax it for direct connections.

Run `./scripts/check.sh` after Swift changes. It runs `scripts/check-repo-rules.py` (E1–E26), `scripts/review-diff.py` for targeted regression guidance, the `MCPBridge` build and `KulaCore` tests.
E24 checks that scrollable lists and panels use `AskyScrollView` or an equivalent wrapper with Asky’s shared scroll indicator.
Enable the local pre-commit gate with `git config core.hooksPath .githooks`.

For App builds run `xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`.
