"""Fast reporter tests. No Swift builds or workloads."""
import json
from pathlib import Path
import unittest

import stress


def report(p95=10, layer="app.clipboard.key"):
    return dict(schema=1, tier="quick", seed=1, system={"build": "debug"}, scenarios=[
        dict(name="clipboard." + layer, latency={"p95Ms": p95, "p99Ms": p95}, peakMB=100, deltaMB=-10,
             details={}, hitch={"maxMs": 12})
    ])


class ReporterTests(unittest.TestCase):
    budgets = json.loads(Path(__file__).with_name("stress-budgets.json").read_text())

    def test_target_and_regression_are_independent(self):
        current = report(16)
        stress.assess(current, self.budgets, report())
        self.assertFalse(current["scenarios"][0]["violations"])
        self.assertEqual([c["metric"] for c in current["changes"] if c["regression"]], ["p95Ms", "p99Ms"])
        self.assertIn("**YES**", stress.delta_table(current["changes"]))
        current = report(100)
        stress.assess(current, self.budgets, report(101))
        self.assertEqual(current["scenarios"][0]["violations"], ["p95Ms", "p99Ms"])
        self.assertFalse(any(c["regression"] for c in current["changes"]))

    def test_recovery_and_no_hitch(self):
        current = report(layer="app.clipboard.close")
        row = current["scenarios"][0]
        del row["hitch"]
        row["deltaMB"] = 150
        stress.assess(current, self.budgets)
        self.assertEqual(row["violations"], ["deltaMB"])
        self.assertNotIn("hitchMaxMs", row["targets"])

    def test_suites(self):
        self.assertEqual(stress.selected("p0"), ("clipboard", "launcher", "agent"))
        self.assertEqual(stress.selected("all"), stress.P0 + ("files", "storage", "screenshot", "plugins", "soak"))
        for suite in stress.SUITES:
            self.assertEqual(stress.selected(suite), (suite,))

    def test_additive_suite_still_checked(self):
        current = report()
        new = dict(report()["scenarios"][0], name="files.engine.scan", peakMB=1000)
        current["scenarios"].append(new)
        stress.assess(current, self.budgets, report())
        self.assertEqual(current["uncompared"], ["files.engine.scan"])
        self.assertIn("peakMB", new["violations"])
        self.assertTrue(current["changes"])
        with self.assertRaises(ValueError):
            stress.assess(dict(current, scenarios=[new]), self.budgets, report())

    def test_soak_checks_idle_and_growth(self):
        current = report()
        cycle = dict(current["scenarios"][0], name="soak.app.windows.cycle", details={"slopeMBPerCycle": 10})
        idle = dict(cycle, name="soak.app.windows.idle", latency={"p95Ms": 3000, "p99Ms": 3000},
                    details={"mainWakesPerSec": 100, "cpuPercent": 10})
        current["scenarios"] = [cycle, idle]
        stress.assess(current, self.budgets)
        self.assertEqual(cycle["violations"], ["slopeMBPerCycle"])
        self.assertEqual(set(idle["violations"]), {"mainWakesPerSec", "cpuPercent"})

    def test_incompatible(self):
        for old in [dict(report(), tier="full"), report(layer="engine.prune"), dict(report(), seed=2)]:
            with self.assertRaises(ValueError):
                stress.assess(report(), self.budgets, old)


if __name__ == "__main__":
    unittest.main()
