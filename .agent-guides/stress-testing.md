---
description: Use when extending performance workloads or comparing Asky stress reports.
---

Keep stress workloads opt-in and outside the default check and test runs. Run them through `scripts/run-stress.sh` to isolate stores, fixtures and caches. Keep App cases in a prohibited-activation LSUIElement process with unordered windows and synthetic input.

Run `scripts/run-stress.sh --tier quick --suite all` before reviews. Use `--tier full` for periodic measurements, `--compare <report.json>` for deltas and `--enforce-budgets` for a nonzero exit on violations. Keep `p0` limited to `clipboard`, `launcher` and `agent`. The additional suites are `files`, `storage`, `screenshot`, `plugins`, `soak`, `ui` and `scripts`. Keep inputs synthetic, verify correctness and child cleanup, and preserve old report directories.

Refresh linked dependencies after library changes. Use `--suite ui --app-configuration Release` with Release products for optimized UI measurements. Compare the same tier and build settings using the [benchmark procedure](../App/Tests/Stress/README.md).
