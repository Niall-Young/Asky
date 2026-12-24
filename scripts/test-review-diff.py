#!/usr/bin/env python3
"""Unit tests for scripts/review-diff.py."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPTS_DIR = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('review_diff', SCRIPTS_DIR / 'review-diff.py')
assert spec and spec.loader
rd = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = rd
spec.loader.exec_module(rd)


class ReviewDiffTests(unittest.TestCase):
    def test_parse_unified_diff_added_lines(self):
        diff = (
            'diff --git a/App/Sources/Foo.swift b/App/Sources/Foo.swift\n'
            '--- a/App/Sources/Foo.swift\n'
            '+++ b/App/Sources/Foo.swift\n'
            '@@ -10,2 +10,3 @@\n'
            ' unchanged\n'
            '-removed\n'
            '+let a = NSLocalizedString("新键", comment: "")\n'
            '+let b = 2\n'
        )
        added = rd._parse_unified_diff_added_lines(diff)
        self.assertEqual(
            added['App/Sources/Foo.swift'],
            [(11, 'let a = NSLocalizedString("新键", comment: "")'), (12, 'let b = 2')],
        )

    def test_localization_ratchet_catches_only_newly_added_missing_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            en = root / 'App/Resources/en.lproj'
            en.mkdir(parents=True)
            (en / 'Localizable.strings').write_text('"已存在" = "Exists";\n', encoding='utf-8')
            (en / 'QuickActions.strings').write_text('"置入" = "Insert";\n', encoding='utf-8')

            added = {
                'App/Sources/Demo.swift': [
                    (1, 'let ok1 = NSLocalizedString("已存在", comment: "")'),
                    (2, 'let ok2 = L10n.text("置入", table: .quickActions)'),
                    (3, 'let bad1 = NSLocalizedString("漏翻的新文案", comment: "")'),
                    (4, 'let bad2 = L10n.text("漏翻的快捷操作", table: .quickActions)'),
                    (5, 'let bad3 = Text("未入表中文")'),
                    (6, '// Text("注释不算")'),
                ]
            }
            errs = rd.check_added_lines_localization_ratchet(root, added)
            self.assertEqual(len(errs), 3)
            self.assertTrue(any('漏翻的新文案' in e for e in errs))
            self.assertTrue(any('漏翻的快捷操作' in e for e in errs))
            self.assertTrue(any('未入表中文' in e for e in errs))

    def test_antipattern_guard_catches_cgevent_tap_without_synthetic_filter(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            p = root / 'App/Sources/QuickActions/Tap.swift'
            p.parent.mkdir(parents=True)
            p.write_text('let port = CGEvent.tapCreateForPid(pid: 1, ...)\n', encoding='utf-8')
            errs = rd.check_added_lines_antipatterns(
                root, {'App/Sources/QuickActions/Tap.swift': [(1, 'let port = CGEvent.tapCreateForPid(pid: 1, ...)')]}
            )
            self.assertEqual(len(errs), 1)
            self.assertIn('syntheticEventUserData', errs[0])

    def test_rejects_new_appkit_scrollers_only_in_app_code(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            rel = 'App/Sources/Panel.swift'
            path = root / rel
            path.parent.mkdir(parents=True)
            code = '''old.hasVerticalScroller = true
                scroll.hasVerticalScroller =
                    enabled
                scroll.hasHorizontalScroller = true
                scroll.hasVerticalScroller = false
                scroll.installAskyScrollIndicator(axes: .vertical)
                // scroll.hasVerticalScroller = true
                let sample = "scroll.hasHorizontalScroller = true"
                if scroll.hasVerticalScroller == true { return }
            '''
            path.write_text(code, encoding='utf-8')
            entries = list(enumerate(code.splitlines(), 1))[2:]
            errors = rd.check_added_lines_antipatterns(root, {rel: entries})
            self.assertEqual(len(errors), 2)
            self.assertIn('Panel.swift:2:', errors[0])
            self.assertIn('Panel.swift:4:', errors[1])
            self.assertTrue(all('installAskyScrollIndicator' in error for error in errors))

    def test_hotspot_routing_emits_checklists_and_targeted_tests(self):
        changed = [
            'App/Sources/QuickActions/QuickActionBubble.swift',
            'App/Sources/Settings/Architecture/ShortcutCoordinator.swift',
        ]
        matched = rd.match_hotspots(changed)
        ids = {rule.id for rule, _ in matched}
        self.assertIn('H1-quick-actions', ids)
        self.assertIn('H3-shortcuts', ids)
        tests = rd.collect_required_tests(matched, changed)
        self.assertTrue(any('ClipboardPasteTargetTests' in t for t in tests))
        self.assertTrue(any('--local-shortcuts --shortcut-conflicts' in t for t in tests))
        self.assertIn('./scripts/check.sh', tests)

    def test_screenshot_and_mcp_hotspots_route_each_path_and_deduplicate_tests(self):
        groups = {
            'H12-screenshot': (
                ['App/Sources/Screenshot/Pin.swift', 'Packages/KulaCore/Sources/ScreenshotCore/Scroll.swift'],
                ['Screenshot'],
                ['.screenSaver', 'Space', 'editor-return', '.copyOnly', '0o600', '16_000', '64 MP',
                 '.buffered', '8192', '32 MP', 'LRU', 'removeAll()'],
            ),
            'H13-external-mcp': (
                ['Packages/KulaCore/Sources/ToolService/ExternalMCPOAuth.swift',
                 'Packages/KulaCore/Sources/MCPGateway/Socket.swift',
                 'Packages/KulaCore/Sources/MCPLink/Client.swift', 'MCPBridge/Package.swift'],
                ['ExternalMCP', 'MCPGateway'],
                ['socket', 'cooperative pool', 'idle', 'proxy', 'OAuth', 'SSRF', 'cli_*', 'readOnlyHint', 'process tree'],
            ),
        }
        changed = [p for paths, _, _ in groups.values() for p in paths]
        changed += ['App/Sources/ScreenshotOther.swift', 'Packages/KulaCore/Tests/MCPLink/Client.swift']
        matched = rd.match_hotspots(changed)
        tests = rd.collect_required_tests(matched, changed)
        for name, (paths, filters, terms) in groups.items():
            rule, hits = next(pair for pair in matched if pair[0].id == name)
            self.assertEqual(hits, paths)
            for term in terms:
                self.assertIn(term, ' '.join(rule.checklist))
            for pattern in filters:
                self.assertEqual(tests.count(f'(cd Packages/KulaCore && swift test --filter {pattern})'), 1)


if __name__ == '__main__':
    unittest.main()
