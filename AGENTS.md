# Asky

Before editing, identify the root and nested AGENTS.md files that apply to the affected paths. Check their adjacent `.agent-guides` directories and read entry descriptions first. Load only relevant guides and follow package references only when their conditions apply.

Start with CodeGraph to explore the codebase, trace call chains, or assess the impact of a change.
Use the `codegraph_explore` MCP tool or run `codegraph explore "Who calls <symbol>?"` from the repository root.
If CodeGraph is unavailable or misses relevant code, use `rg` and inspect the source directly.

UI:
- E36: Build AI output cards with the typed shell, header and action slots in the AI card templates guide. Add catalog samples for every new result kind, form field and source.
- E9 allows the shared E45 labeled action fill to change on press. Keep all other press colors and opacity constant. Interactive buttons use the centralized `0.97` scale via `.buttonStyle(.pressScale)`, `.buttonPressScale(configuration.isPressed)` or `PressTrackingButtonStyle`. Keep rows, links, checkboxes and cards static with `.pressless` (never `.plain`).
- Truncated filenames and file paths must always middle-truncate (keeping both leading context and trailing extension/suffix, e.g. `这是一...文件.md`). Use `.fileNameLineLimit(_:)` or `.truncationMode(.middle)`; `scripts/check-repo-rules.py` (E11) rejects tail/head truncation on filename text.
- The Liquid Glass preference controls window backdrops only. On macOS 26+ keep controls and menus on native glass even when the preference is off. Use `GlassScope.control` for separate control panels and preserve accessibility and legacy fallbacks.
- Floating glass windows/panels created via `WindowSurface.glassContentView` or `SurfacePanel.setSurface(..., glass: true)` must always pair their hosted SwiftUI view with `.windowSurfaceBackground(in:)` so turning off Liquid Glass never renders a transparent surface; `scripts/check-repo-rules.py` (E26) enforces this.

Network: never change the user's system proxy or DNS. `PublicFetchPolicy.shared` permits fake-IP DNS answers (`198.18.0.0/15`, `100.64.0.0/10`) only on the URL's `.proxy` route. Reject those ranges on `.direct` and as IP literals. Both routes reject loopback, link-local, unspecified, multicast, ULA and RFC1918 addresses.

Runtime & Security:
- E27: Offload blocking OS calls (`waitUntilExit`, `readToEnd`, `readDataToEndOfFile`, `getaddrinfo`, blocking socket writes) to GCD. Keep them off Swift's cooperative pool, including `Task`, `Task.detached`, async and actor methods.
- E28: Disable JavaScript in untrusted local `WKWebView` previews, restrict `allowingReadAccessTo` to the single resolved file and attach a `WKContentRuleList` blocking remote schemes before loading.
  Never auto-open executable, profile or script types through LaunchServices from `file_create` or preview clicks, including `.terminal`, `.command`, `.app`, `.workflow` and `.webloc`.
- E29: Terminate entire process trees/groups via `PluginProcessTree` or `killpg`. Killing a wrapper PID leaves descendants running. Bound app quit with a watchdog and never return `.terminateCancel` for macOS logout/shutdown AppleEvents.
- E30: Tear down interactive `.screenSaver` overlays on deactivation and Space changes. Use weak target proxies for `CADisplayLink`. Keep synchronous `NSWorkspace`/`FileManager` I/O out of SwiftUI `View.body` and use asynchronous file panels instead of `.runModal()`.

Run `./scripts/check.sh` after Swift changes. It runs `scripts/check-repo-rules.py` (E1–E46), strict `scripts/check-code-health.py` ratchets (`subprocess-and-boundaries`, `sqlite-and-hotpaths`, `localization`), `scripts/review-diff.py` (with `docs/postmortems/` regression cards), the `MCPBridge` build and `KulaCore` tests.
Use `./scripts/check.sh --app` to include the signed Debug build, localization checks and offscreen regressions for forms, Script Commands retirement, menus and AI cards.
Use `python3 scripts/run-agent-eval.py --self-test` for the offline Agent eval harness and `python3 scripts/verify-release.py --dry-run` for release-gate verification.
E24 checks that scrollable lists and panels use `AskyScrollView` or an equivalent wrapper with Asky’s shared scroll indicator.
Enable the local pre-commit gate with `git config core.hooksPath .githooks`.

For App builds run `xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`.
