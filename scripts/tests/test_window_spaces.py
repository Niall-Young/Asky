"""Prevent regressions that bypass Mission Control and its menu bar handoff."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
SERVICE = ROOT / "Packages/KulaCore/Sources/ToolService"


class WindowSpaceSafetyTests(unittest.TestCase):
    def test_no_direct_space_writes_or_forced_activation(self):
        for path in SERVICE.glob("*.swift"):
            self.assertNotRegex(path.read_text(), r"(?:SLS|CGS)(?:Bridged|ManagedDisplaySetCurrentSpace|"
                                r"MoveWindowsToManagedSpace|SpaceCreate|SpaceDestroy|AddWindowsToSpaces|"
                                r"RemoveWindowsFromSpaces)", path.name)
        self.assertNotIn(".activate(", (SERVICE / "WindowSpaces.swift").read_text())

    def test_dynamic_error_keys_are_translated(self):
        source = (SERVICE / "WindowSpaces.swift").read_text().split("public struct ManagedSpace")[0]
        keys = set(re.findall(r'"([^"\n]*[\u4e00-\u9fff][^"\n]*)"', source))
        self.assertGreaterEqual(len(keys), 13)
        for locale in ("zh-Hans", "zh-Hant", "en", "es", "fr", "pt", "ja", "ko"):
            table = (ROOT / f"App/Resources/{locale}.lproj/Localizable.strings").read_text()
            for key in keys:
                self.assertRegex(table, rf'(?m)^"{re.escape(key)}" = "[^"]+";', locale)
