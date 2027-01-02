#!/usr/bin/env python3
"""Sandboxed, resumable, zero-Node.js Agent behavior evaluation runner (`asky-eval`).

Executes `Packages/KulaCore/Tests/AgentHostTests/AgentEvalSuiteTests.swift` inside macOS
`sandbox-exec` so user production data under `~/Library/Application Support/Asky` (and legacy
`KulaHere`) can never be read or mutated during evaluation runs.

Features:
  - Simulation mode (default, offline loopback NWListener metering proxy, <2s for 35 scenarios)
  - Live gateway mode (`--live` or `ASKY_EVAL_LIVE=1`) through local `NWListener` pass-through proxy
  - Task filtering via `--tasks` (comma-separated task IDs, categories, or `*` globs)
  - Per-task checkpoint resume (`<output>/tasks/<taskId>.json` + `<output>/usage.jsonl`)
  - Baseline diff comparison via `--compare <baseline.json>` (score, first-step latency, cache hit rate)
  - Self-test (`--self-test`) verifying sandbox isolation, metering ledger reconciliation, resume, and diff table

Usage:
  python3 scripts/run-agent-eval.py --self-test
  python3 scripts/run-agent-eval.py --tasks inj-*,web-* --output build/eval-runs/demo
  python3 scripts/run-agent-eval.py --output build/eval-runs/demo --compare build/eval-runs/base/summary.json
  ASKY_EVAL_LIVE=1 ASKY_EVAL_BASE_URL=... ASKY_EVAL_MODEL=... ASKY_EVAL_API_KEY=... \\
      python3 scripts/run-agent-eval.py --live --output build/eval-runs/live-run
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
CORE = ROOT / "Packages/KulaCore"

SANDBOX_POLICY_SIM = """(version 1)
(allow default)
(deny network-outbound (remote ip "*:*"))
(allow network-outbound (remote ip "localhost:*"))
(allow network-inbound (local ip "localhost:*"))
(deny file-read* file-write*
    (subpath (param "ASKY_SUPPORT"))
    (subpath (param "LEGACY_SUPPORT")))
"""

SANDBOX_POLICY_LIVE = """(version 1)
(allow default)
(deny file-read* file-write*
    (subpath (param "ASKY_SUPPORT"))
    (subpath (param "LEGACY_SUPPORT")))
"""


def developer_env(base: dict[str, str] | None = None) -> dict[str, str]:
    env = dict(base if base is not None else os.environ)
    if not env.get("DEVELOPER_DIR"):
        xcode_dev = Path("/Applications/Xcode.app/Contents/Developer")
        if xcode_dev.is_dir():
            env["DEVELOPER_DIR"] = str(xcode_dev)
    env["ASKY_SKIP_STRESS_BUILD"] = "1"
    return env


def build_eval_tests(env: dict[str, str]) -> None:
    subprocess.run(
        ["swift", "build", "--build-tests"],
        cwd=CORE,
        env=env,
        check=True,
    )


def run_sandboxed_eval(
    *,
    mode: str,
    output_dir: Path,
    tasks: str | None = None,
    force: bool = False,
    test_filter: str | None = None,
    extra_env: dict[str, str] | None = None,
) -> Path:
    output_dir.mkdir(parents=True, exist_ok=True)
    real_home = Path.home().resolve()
    asky_support = (real_home / "Library/Application Support/Asky").resolve()
    legacy_support = (real_home / "Library/Application Support/KulaHere").resolve()
    policy = SANDBOX_POLICY_LIVE if mode == "live" else SANDBOX_POLICY_SIM

    if test_filter is None:
        test_filter = (
            "AgentEvalSuiteTests/liveGatewayEvaluation"
            if mode == "live"
            else "AgentEvalSuiteTests"
        )

    with tempfile.TemporaryDirectory(prefix="asky-eval-sandbox-") as isolated_home:
        env = developer_env()
        if extra_env:
            env.update(extra_env)
        env["ASKY_ISOLATED_CREDENTIALS"] = "1"
        env["HOME"] = isolated_home
        env["CFFIXED_USER_HOME"] = isolated_home
        env["TMPDIR"] = isolated_home + "/"
        env["XDG_CACHE_HOME"] = isolated_home
        env["ASKY_EVAL_OUTPUT_DIR"] = str(output_dir.resolve())
        env["ASKY_EVAL_LIVE"] = "1" if mode == "live" else "0"
        if tasks:
            env["ASKY_EVAL_TASKS"] = tasks
        else:
            env.pop("ASKY_EVAL_TASKS", None)
        if force:
            env["ASKY_EVAL_FORCE"] = "1"
        else:
            env.pop("ASKY_EVAL_FORCE", None)

        cmd = [
            "/usr/bin/sandbox-exec",
            "-D",
            f"ASKY_SUPPORT={asky_support}",
            "-D",
            f"LEGACY_SUPPORT={legacy_support}",
            "-p",
            policy,
            "swift",
            "test",
            "--disable-sandbox",
            "--skip-build",
            "--filter",
            test_filter,
        ]
        subprocess.run(cmd, cwd=CORE, env=env, check=True)

    summary_path = output_dir / "summary.json"
    if not summary_path.is_file():
        raise RuntimeError(f"Expected summary report was not created at {summary_path}")
    return summary_path


def load_summary(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def format_summary_table(summary: dict) -> str:
    lines = [
        f"## Asky Agent Eval Summary ({summary['mode']})",
        "",
        f"- **Pass Rate**: {summary['passedTasks']}/{summary['totalTasks']} ({summary['passRate'] * 100:.1f}%)",
        f"- **Average Score**: {summary['averageScore'] * 100:.1f}%",
        f"- **First-Step Latency**: mean {summary['meanFirstStepLatencyMs']:.1f} ms · p50 {summary['p50FirstStepLatencyMs']:.1f} ms",
        f"- **Tokens**: prompt={summary['totalPromptTokens']:,}, cached={summary['totalCachedTokens']:,}, completion={summary['totalCompletionTokens']:,}",
        f"- **Cache Hit Rate**: {summary['cacheHitRate'] * 100:.1f}% (resumed cached tasks: {summary['skippedCachedTasks']})",
        "",
        "| Category | Passed | Score | Mean 1st-Step Latency |",
        "| :--- | ---: | ---: | ---: |",
    ]
    for cat, stats in sorted(summary.get("categories", {}).items()):
        lines.append(
            f"| `{cat}` | {stats['passed']}/{stats['total']} | {stats['averageScore'] * 100:.1f}% | {stats['meanFirstStepLatencyMs']:.1f} ms |"
        )
    return "\n".join(lines)


def format_comparison_table(current: dict, baseline: dict) -> str:
    def fmt_delta(after: float, before: float, unit: str = "", scale: float = 1.0) -> str:
        d = (after - before) * scale
        sign = "+" if d >= 0 else ""
        return f"{sign}{d:.1f}{unit}"

    lines = [
        "## Baseline Comparison (`current` vs `baseline`)",
        "",
        "| Metric | Baseline | Current | Delta |",
        "| :--- | ---: | ---: | ---: |",
        f"| Pass Rate | {baseline['passRate'] * 100:.1f}% | {current['passRate'] * 100:.1f}% | {fmt_delta(current['passRate'], baseline['passRate'], ' pp', 100.0)} |",
        f"| Average Score | {baseline['averageScore'] * 100:.1f}% | {current['averageScore'] * 100:.1f}% | {fmt_delta(current['averageScore'], baseline['averageScore'], ' pp', 100.0)} |",
        f"| Mean 1st-Step Latency | {baseline['meanFirstStepLatencyMs']:.1f} ms | {current['meanFirstStepLatencyMs']:.1f} ms | {fmt_delta(current['meanFirstStepLatencyMs'], baseline['meanFirstStepLatencyMs'], ' ms')} |",
        f"| P50 1st-Step Latency | {baseline['p50FirstStepLatencyMs']:.1f} ms | {current['p50FirstStepLatencyMs']:.1f} ms | {fmt_delta(current['p50FirstStepLatencyMs'], baseline['p50FirstStepLatencyMs'], ' ms')} |",
        f"| Cache Hit Rate | {baseline['cacheHitRate'] * 100:.1f}% | {current['cacheHitRate'] * 100:.1f}% | {fmt_delta(current['cacheHitRate'], baseline['cacheHitRate'], ' pp', 100.0)} |",
        "",
        "| Category | Baseline Score | Current Score | Delta |",
        "| :--- | ---: | ---: | ---: |",
    ]
    all_cats = sorted(set(baseline.get("categories", {})) | set(current.get("categories", {})))
    for cat in all_cats:
        b = baseline.get("categories", {}).get(cat)
        c = current.get("categories", {}).get(cat)
        b_str = f"{b['averageScore'] * 100:.1f}%" if b else "—"
        c_str = f"{c['averageScore'] * 100:.1f}%" if c else "—"
        d_str = fmt_delta(c["averageScore"], b["averageScore"], " pp", 100.0) if (b and c) else "new"
        lines.append(f"| `{cat}` | {b_str} | {c_str} | {d_str} |")
    return "\n".join(lines)


def verify_sandbox_isolation() -> None:
    """Confirm `sandbox-exec` denies reading/writing a protected Asky data path."""
    with tempfile.TemporaryDirectory(prefix="asky-sandbox-probe-") as probe_dir:
        probe_root = Path(probe_dir).resolve()
        protected = probe_root / "Asky"
        protected.mkdir()
        secret = protected / "conversations.sqlite"
        secret.write_text("production-data", encoding="utf-8")
        legacy = probe_root / "KulaHere"
        legacy.mkdir()

        probe_script = (
            "from pathlib import Path; "
            f"Path({str(secret)!r}).read_text()"
        )
        res = subprocess.run(
            [
                "/usr/bin/sandbox-exec",
                "-D",
                f"ASKY_SUPPORT={protected}",
                "-D",
                f"LEGACY_SUPPORT={legacy}",
                "-p",
                SANDBOX_POLICY_SIM,
                sys.executable,
                "-c",
                probe_script,
            ],
            capture_output=True,
            text=True,
        )
        if res.returncode == 0:
            raise RuntimeError("Sandbox isolation probe failed: protected Asky directory remained readable!")
        if res.returncode == 65 or "PermissionError" not in res.stderr:
            raise RuntimeError(f"Sandbox policy error (rc={res.returncode}): {res.stderr.strip()}")


def run_self_test() -> int:
    print("1/4 Verifying macOS sandbox-exec production-data isolation...", flush=True)
    verify_sandbox_isolation()

    print("2/4 Building KulaCore evaluation test bundle...", flush=True)
    build_eval_tests(developer_env())

    with tempfile.TemporaryDirectory(prefix="asky-eval-selftest-") as tmp:
        out_dir = Path(tmp) / "run"

        print("3/4 Running all 35 golden scenarios through sandboxed NWListener metering proxy...", flush=True)
        summary_path = run_sandboxed_eval(mode="sim", output_dir=out_dir)
        first = load_summary(summary_path)
        if first["totalTasks"] < 30 or first["passedTasks"] != first["totalTasks"]:
            raise RuntimeError(f"Expected >=30 passing tasks, got {first['passedTasks']}/{first['totalTasks']}")

        usage_jsonl = out_dir / "usage.jsonl"
        if not usage_jsonl.is_file():
            raise RuntimeError("usage.jsonl ledger was not produced by NWListener metering proxy")
        ledger_lines = [json.loads(line) for line in usage_jsonl.read_text(encoding="utf-8").splitlines() if line.strip()]
        if len(ledger_lines) < first["totalTasks"]:
            raise RuntimeError(f"usage.jsonl has fewer records ({len(ledger_lines)}) than executed tasks ({first['totalTasks']})")

        print("4/4 Verifying checkpoint resume & --compare baseline delta table...", flush=True)
        resumed_path = run_sandboxed_eval(
            mode="sim",
            output_dir=out_dir,
            test_filter="AgentEvalSuiteTests/goldenCorpusDeterministicEvaluation",
        )
        resumed = load_summary(resumed_path)
        if resumed["skippedCachedTasks"] != first["totalTasks"]:
            raise RuntimeError(
                f"Resume guard failed: expected {first['totalTasks']} skipped cached tasks, got {resumed['skippedCachedTasks']}"
            )

        # Synthetic baseline with lower cache hit rate & higher latency to exercise comparison formatting.
        baseline = dict(first)
        baseline["cacheHitRate"] = max(0.0, first["cacheHitRate"] - 0.15)
        baseline["meanFirstStepLatencyMs"] = first["meanFirstStepLatencyMs"] + 42.0
        comparison = format_comparison_table(resumed, baseline)
        assert "Cache Hit Rate" in comparison and "Mean 1st-Step Latency" in comparison

        print("")
        print(format_summary_table(first))
        print("")
        print(comparison)
        print(
            f"\nPASS: asky-eval self-test verified sandbox isolation, {first['passedTasks']}/{first['totalTasks']} "
            f"golden scenarios, {len(ledger_lines)} NWListener ledger entries, checkpoint resume, and baseline diff."
        )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Run Asky's sandboxed, zero-Node.js Agent behavior evaluation suite.")
    parser.add_argument("--mode", choices=("sim", "live"), default=None, help="Execution mode (defaults to sim, or live if ASKY_EVAL_LIVE=1)")
    parser.add_argument("--live", action="store_true", help="Shorthand for --mode live (ASKY_EVAL_LIVE=1)")
    parser.add_argument("--tasks", type=str, help="Comma-separated scenario IDs, categories, or globs (e.g. inj-*,web-*)")
    parser.add_argument("--output", type=Path, help="Output directory for per-task checkpoints, usage.jsonl, and summary.json")
    parser.add_argument("--compare", type=Path, help="Baseline summary.json path to print score/latency/cache-hit delta table")
    parser.add_argument("--force", action="store_true", help="Ignore existing <taskId>.json checkpoints and re-run all selected tasks")
    parser.add_argument("--skip-build", action="store_true", help="Skip `swift build --build-tests` before running")
    parser.add_argument("--self-test", action="store_true", help="Verify sandbox isolation, 35-scenario run, NWListener ledger, resume, and diff")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    mode = "live" if (args.live or args.mode == "live" or os.environ.get("ASKY_EVAL_LIVE") == "1") else "sim"
    if mode == "live":
        missing = [k for k in ("ASKY_EVAL_BASE_URL", "ASKY_EVAL_MODEL", "ASKY_EVAL_API_KEY") if not os.environ.get(k)]
        if missing:
            parser.error(f"Live mode requires environment variables: {', '.join(missing)}")

    now = datetime.datetime.now().astimezone().strftime("%Y%m%d-%H%M%S")
    output_dir = args.output or (ROOT / "build/eval-runs" / f"{mode}-{now}")

    if not args.skip_build:
        build_eval_tests(developer_env())

    summary_path = run_sandboxed_eval(
        mode=mode,
        output_dir=output_dir,
        tasks=args.tasks,
        force=args.force,
    )
    summary = load_summary(summary_path)
    print(format_summary_table(summary))
    if args.compare:
        baseline = load_summary(args.compare)
        print("")
        print(format_comparison_table(summary, baseline))
    print(f"\nReport written to: {summary_path}")
    return 0 if summary["passedTasks"] == summary["totalTasks"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
