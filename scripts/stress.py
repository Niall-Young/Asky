"""Opt-in Asky benchmarks. Keep builds outside the measured processes."""
import argparse
import datetime
import fnmatch
import json
import os
from pathlib import Path
import platform
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
CORE = ROOT / "Packages/KulaCore"
sys.path.insert(0, str(ROOT / "App/Tests/Stress"))
from build_app import build

P0 = ("clipboard", "launcher", "agent")
SUITES = {"clipboard": ["clipboard"], "launcher": ["launcher"], "agent": ["stream", "emoji", "transcript", "parallel", "voice"],
          "files": [], "storage": [], "screenshot": ["table", "ask"], "plugins": [], "soak": ["windows", "mixed"],
          "ui": ["interaction"], "scripts": ["scripts"]}
# Earlier reports have no measurements for these additions within existing suites.
ADDED_IN_047 = ("agent.engine.forms.", "agent.engine.subagents", "agent.app.parallel.", "agent.app.voice.",
                "storage.engine.sync.", "screenshot.app.table.", "screenshot.app.ask.", "soak.app.mixed.")
POLICY = """(version 1)
(allow default)
(deny network-outbound (remote ip "*:*"))
(deny file-read* file-write* (subpath (param "LIVE")) (subpath (param "ASKY")))
"""


def output(*args):
    return subprocess.check_output(args, text=True, cwd=ROOT).strip()


def system():
    return dict(macOS=platform.mac_ver()[0], cpu=output("sysctl", "-n", "machdep.cpu.brand_string"),
                ramGB=int(output("sysctl", "-n", "hw.memsize")) / 2**30, gitSHA=output("git", "rev-parse", "HEAD"),
                dirty=bool(output("git", "status", "--porcelain")), swift=output("swift", "--version").splitlines()[0],
                build={"engine": "Release", "app": "Debug objects + swiftc -Onone"})


def cleanup_session(sid):
    # Foundation starts child process groups. Limit cleanup to the private session
    # created by Popen, even when the wrapper receives SIGTERM during a timeout.
    groups = set()
    for line in output("/bin/ps", "-axo", "pid=,pgid=").splitlines():
        pid, group = map(int, line.split())
        if group <= 1 or group == sid or group in groups:
            continue
        try:
            if os.getsid(pid) == sid and os.getpgid(pid) == group:
                groups.add(group)
                os.killpg(group, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            continue
    return groups


def run(binary, tier, group, layer, case, artifacts=None):
    prefix = f"{group}.{layer}" + (f".{case}" if layer == "app" else "")
    print("Running", prefix, flush=True)
    with tempfile.TemporaryDirectory(prefix="asky-stress-") as tmp:
        if layer == "app":
            binary = Path(shutil.copytree(binary, Path(tmp) / "Stress.app")) / "Contents/MacOS/Stress"
        env = dict(os.environ, HOME=tmp, ASKY_STRESS_HOME=tmp, CFFIXED_USER_HOME=tmp, TMPDIR=tmp + "/", XDG_CACHE_HOME=tmp,
                   ASKY_ISOLATED_CREDENTIALS="1", SWIFT_DETERMINISTIC_HASHING="1", SWIFT_BACKTRACE="enable=no")
        support = Path.home() / "Library/Application Support"
        command = ["/usr/bin/sandbox-exec", "-D", f"LIVE={support / 'KulaHere'}", "-D", f"ASKY={support / 'Asky'}",
                   "-p", POLICY, str(binary), tier, group if group == "soak" and case == "windows" else case]
        with subprocess.Popen(command, cwd=tmp, env=env, stdout=subprocess.PIPE, text=True,
                              start_new_session=True) as proc:
            try:
                stdout, _ = proc.communicate(timeout=900)
            finally:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                survivors = cleanup_session(proc.pid) if group in ("plugins", "screenshot", "scripts") else set()
        if survivors:
            raise RuntimeError(f"{prefix} leaked process groups {survivors}")
        if artifacts and not proc.returncode:
            artifacts.mkdir(parents=True, exist_ok=True)
            for path in Path(tmp).glob("beautify-*.png"):
                shutil.copy2(path, artifacts / path.name)
        lines = [line for line in stdout.splitlines() if line.startswith("ASKY_STRESS ")]
        if proc.returncode or len(lines) != 1:
            raise RuntimeError(f"{prefix} failed ({proc.returncode})\n{stdout[-1500:]}")
        rows = json.loads(lines[0].split(" ", 1)[1])
        for row in rows:
            row["name"] = prefix + "." + row["name"]
            if row["name"] == "files.engine.ignore":
                count = 30_000 if tier == "full" else 5_000
                row["details"]["pathsPerSec"] = count * row["latency"]["opsPerSec"]
        return rows


def metrics(row):
    data = dict(row["latency"], peakMB=row["peakMB"], deltaMB=row["deltaMB"])
    if "hitch" in row:
        data["hitchMaxMs"] = row["hitch"]["maxMs"]
    for key in ("stale", "slopeMBPerCycle", "mainWakesPerSec", "cpuPercent", "peakConcurrent", "formBodies", "rowRebuilds", "sidebarBodies"):
        if key in row["details"]:
            data[key] = row["details"][key]
    return data


def assess(report, budgets, baseline=None):
    old = {}
    if baseline is not None:
        for key in ("schema", "tier", "seed"):
            if report[key] != baseline[key]:
                raise ValueError(f"Baseline {key} mismatch")
        if report["system"]["build"] != baseline["system"]["build"]:
            raise ValueError("Baseline build mismatch")
        old = {r["name"]: r for r in baseline["scenarios"]}
    previous_groups = {name.split(".")[0] for name in old}
    report["uncompared"] = []
    changes = []
    for row in report["scenarios"]:
        name = row["name"]
        measured = metrics(row)
        layer = name.split(".")[1]
        targets = dict(budgets["layers"][layer])
        for overrides in [budgets["overrides"], budgets.get(report["tier"], {})]:
            for pattern, limits in overrides.items():
                if fnmatch.fnmatchcase(name, pattern):
                    targets.update(limits)
        row["targets"] = {k: v for k, v in targets.items() if k in measured and v is not None}
        row["violations"] = [k for k, v in row["targets"].items() if measured[k] > v]
        if not baseline:
            continue
        if name not in old:
            added = baseline.get("workloadVersion", 1) == 1 and name.startswith(ADDED_IN_047)
            if name.split(".")[0] in previous_groups and not added:
                raise ValueError(f"Missing baseline for {name}")
            report["uncompared"].append(name)
            continue
        previous = metrics(old[name])
        for key in row["targets"]:
            before = previous[key]
            delta = measured[key] - before
            threshold = max(budgets["absoluteTolerance"][key], abs(before) * budgets["relativeTolerance"])
            changes.append(dict(name=name, metric=key, before=before, after=measured[key], delta=delta,
                                tolerance=threshold, regression=delta > threshold))
    if baseline and not changes:
        raise ValueError("No common scenarios")
    report["changes"] = changes


def delta_table(changes):
    lines = ["|Scenario|Metric|Before|After|Δ|Tolerance|Regression|", "|---|---|---:|---:|---:|---:|---|"]
    for c in sorted(changes, key=lambda item: (not item["regression"], -item["delta"])):
        lines.append("|{name}|{metric}|{before:.2f}|{after:.2f}|{delta:+.2f}|{tolerance:.2f}|".format(**c)
                     + ("**YES**|" if c["regression"] else "—|"))
    return "\n".join(lines)


def summary(report):
    info = report["system"]
    rows = report["scenarios"]
    lines = [f"# Asky stress · {report['tier']} · {report['suite']}", "",
             f"{report['timestamp']} · macOS {info['macOS']} · {info['cpu']} · {info['ramGB']:g} GiB",
             f"\nGit {info['gitSHA']} (dirty={info['dirty']}) · {info['swift']}",
             f"\nEngine {info['build']['engine']} · App {info['build']['app']} · seed {report['seed']}",
             f"\nWorkloads took {report['elapsedSeconds']:.1f} s excluding builds. "
             f"{sum(bool(r['violations']) for r in rows)} of {len(rows)} rows exceeded targets.",
             "", "## Largest budget overruns", ""]
    overruns = [(metrics(r)[k] / r["targets"][k] if r["targets"][k] else float("inf"), r["name"], k)
                for r in rows for k in r["violations"]]
    for ratio, name, key in sorted(overruns, reverse=True)[:10]:
        lines.append(f"- {name} · {key} · {ratio:.2f}×")
    lines += ["", "## Measurements", "",
              "Latency and main queue stalls use nearest-rank milliseconds. Memory is sampled phys_footprint in MiB. "
              "Each close row covers the whole UI session for memory and stalls, with 500 ms to settle. "
              "Its latency measures teardown only. A dash indicates no main probe. Small samples include cold costs "
              "and cannot establish stable tails. Offscreen drawing includes bitmap capture and excludes presentation.",
              "", "|Scenario|n|p50|p95|p99|Hitch max|Start|Peak|End|Δ MB|Exceeded (target)|",
              "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
    for r in rows:
        latency = r["latency"]
        hitch = f"{r['hitch']['maxMs']:.2f}" if "hitch" in r else "—"
        flags = ", ".join(f"**{k}** ({r['targets'][k]})" for k in r["violations"]) or "OK"
        lines.append(f"|{r['name']}|{latency['count']}|{latency['p50Ms']:.2f}|{latency['p95Ms']:.2f}|"
                     f"{latency['p99Ms']:.2f}|{hitch}|{r['startMB']:.1f}|{r['peakMB']:.1f}|"
                     f"{r['endMB']:.1f}|{r['deltaMB']:+.1f}|{flags}|")
    lines += ["", "## Delivery checks", ""]
    for r in rows:
        d = r["details"]
        if d.get("targetIntervalMs"):
            lines.append(f"- {r['name']} · offered {1000/d['targetIntervalMs']:.1f}/s · completed {d['wallOpsPerSec']:.1f}/s · queue delay p95 {d['queueDelayP95Ms']:.1f} ms")
        if "stale" in d:
            lines.append(f"- {r['name']} · {d['delivered']:g} batches delivered · {d['superseded']:g} suppressed · {d['stale']:g} stale")
        if "peakConcurrent" in d:
            lines.append(f"- Subagents · peak {d['peakConcurrent']:g} · {d['readsPerBatch']:g} reads per batch")
        if "lanes" in d:
            lines.append(f"- Parallel streams · {d['lanes']:g} lanes · {d['wallOpsPerSec']:,.0f} chunks/s")
        if "pathsPerSec" in d:
            lines.append(f"- File exclusions · {d['pathsPerSec']:,.0f} paths/s")
        if "slopeMBPerCycle" in d:
            samples = ", ".join(f"{d[k]:.1f}" for k in sorted(d) if k.startswith("cycle"))
            lines.append(f"- After each cycle (MiB) · {samples} · slope {d['slopeMBPerCycle']:+.2f} MiB/cycle")
        if "mainWakesPerSec" in d:
            lines.append(f"- Idle · {d['mainWakesPerSec']:.2f} main wakes/s · CPU {d['cpuPercent']:.2f}% · endpoint memory only")
    if report["suiteSeconds"]:
        lines.append("- Suite seconds · " + " · ".join(f"{key} {value:.1f}" for key, value in report["suiteSeconds"].items()))
    if report["uncompared"]:
        lines.append(f"- {len(report['uncompared'])} new scenarios have budget checks only.")
    if report["changes"]:
        lines += ["", "## Comparison", "", delta_table(report["changes"])]
    return "\n".join(lines) + "\n"


def selected(suite):
    if suite == "all":
        return tuple(SUITES)
    if suite == "p0":
        return P0
    groups = tuple(suite.split(","))
    if len(groups) != len(set(groups)) or any(group not in SUITES for group in groups):
        raise ValueError("Select all, p0 or distinct comma-separated names from " + ", ".join(SUITES))
    return groups


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tier", choices=["quick", "full"], default="quick")
    parser.add_argument("--suite", default="all", help="all, p0 or comma-separated suite names")
    parser.add_argument("--app-configuration", choices=["Debug", "Release"], default="Debug")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--compare", type=Path)
    parser.add_argument("--enforce-budgets", action="store_true")
    args = parser.parse_args()
    now = datetime.datetime.now().astimezone()
    dest = args.output or ROOT / "build/stress-reports" / now.strftime("%Y%m%d-%H%M%S")
    if args.compare and args.compare.resolve() == (dest / "report.json").resolve():
        parser.error("Choose an output directory separate from the baseline")
    baseline = json.loads(args.compare.read_text()) if args.compare else None
    budgets = json.loads(Path(__file__).with_name("stress-budgets.json").read_text())
    report = dict(schema=1, workloadVersion=2, tier=args.tier, suite=args.suite, timestamp=now.isoformat(), system=system(),
                  seed=0xA55C, scenarios=[], budgets=budgets)
    try:
        groups = selected(args.suite)
    except ValueError as exc:
        parser.error(str(exc))
    if args.app_configuration == "Release":
        if groups != ("ui",):
            parser.error("--app-configuration Release requires --suite ui")
        report["system"]["build"]["app"] = "Release objects + swiftc -O"
    scratch = ROOT / "build/stress-runner/core"
    if any(g not in ("soak", "ui", "scripts") for g in groups):
        subprocess.run(["swift", "build", "--scratch-path", str(scratch), "-c", "release",
                        "--product", "asky-stress"], cwd=CORE, check=True)
    if "screenshot" in groups:
        subprocess.run(["swift", "build", "--scratch-path", str(scratch), "-c", "release",
                        "--product", "asky-ocr"], cwd=CORE, check=True)
    engine = scratch / "release/asky-stress"
    bundle = build(args.app_configuration) if any(SUITES[g] for g in groups) else None
    report["suiteSeconds"] = {}
    start = time.monotonic()
    for group in groups:
        begin = time.monotonic()
        if group not in ("soak", "ui", "scripts"):
            report["scenarios"].extend(run(engine, args.tier, group, "engine", group))
        for case in SUITES[group]:
            report["scenarios"].extend(run(bundle, args.tier, group, "app", case, dest if group == "ui" else None))
        report["suiteSeconds"][group] = time.monotonic() - begin
    report["elapsedSeconds"] = time.monotonic() - start
    assess(report, budgets, baseline)
    dest.mkdir(parents=True, exist_ok=True)
    (dest / "report.json").write_text(json.dumps(report, ensure_ascii=False, indent=2, allow_nan=False) + "\n")
    (dest / "summary.md").write_text(summary(report))
    if baseline:
        print(delta_table(report["changes"]))
    failures = sum(bool(row["violations"]) for row in report["scenarios"])
    regressions = sum(c["regression"] for c in report["changes"])
    print(f"{dest} · {failures} rows over budget · {regressions} regressions · {report['elapsedSeconds']:.1f}s")
    return int(args.enforce_budgets and bool(failures or regressions))


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    sys.exit(main())
