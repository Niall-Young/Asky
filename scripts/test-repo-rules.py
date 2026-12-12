#!/usr/bin/env python3
"""Unit tests for scripts/check-repo-rules.py and scripts/release_version.py."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest

SCRIPTS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS_DIR))

import release_version  # noqa: E402

spec = importlib.util.spec_from_file_location('check_repo_rules', SCRIPTS_DIR / 'check-repo-rules.py')
assert spec and spec.loader
rules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rules)


class RepoRulesTests(unittest.TestCase):
    def test_e1_toolservice_boundary_catches_direct_system_calls(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / 'App/Sources/Bad.swift'
            target.parent.mkdir(parents=True)
            target.write_text('let s = EKEventStore()\nlet p = Process()\n', encoding='utf-8')
            errs = rules.check_toolservice_boundary(root)
            self.assertEqual(len(errs), 2)
            self.assertTrue(any('EKEventStore' in e for e in errs))
            self.assertTrue(any('Process' in e for e in errs))

    def test_e2_trailing_chinese_period_caught_and_mid_sentence_allowed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            strings = root / 'App/Resources/zh-Hans.lproj/Localizable.strings'
            strings.parent.mkdir(parents=True)
            strings.write_text(
                '"ok" = "第一句。第二句";\n"bad" = "结尾有句号。";\n',
                encoding='utf-8',
            )
            errs = rules.check_no_trailing_chinese_period(root)
            self.assertEqual(len(errs), 1)
            self.assertIn('bad', errs[0])

    def test_e3_plugin_settings_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ps = root / 'App/Sources/PluginSettings.swift'
            ps.parent.mkdir(parents=True)
            ps.write_text('let _ = executeTool("foo")\n', encoding='utf-8')
            errs = rules.check_plugin_settings_isolation(root)
            self.assertEqual(len(errs), 1)

    def test_e4_glass_surface_invariants(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/LauncherView.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text('let g = NSGlassEffectView()\nview.blendMode(.destinationOut)\n', encoding='utf-8')
            errs = rules.check_glass_surface_invariants(root)
            self.assertEqual(len(errs), 2)

    def test_e5_launcher_icon_invariants(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tile = root / 'App/Sources/LauncherIconTile.swift'
            tile.parent.mkdir(parents=True)
            tile.write_text('enum LauncherIconTile { static let cornerRadius: CGFloat = 8 }\n// .continuous\n', encoding='utf-8')
            errs = rules.check_launcher_icon_invariants(root)
            self.assertEqual(len(errs), 2)

    def test_e5_rejects_fully_saturated_quit_icon(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            func = root / 'App/Sources/LauncherFunctionIcon.swift'
            func.parent.mkdir(parents=True)
            func.write_text(
                'enum ToolIconPalette { static let red = Color(.sRGB, red: 1, green: 0, blue: 0, opacity: 1) }\n',
                encoding='utf-8',
            )
            errs = rules.check_launcher_icon_invariants(root)
            self.assertTrue(any('ToolIconPalette.red' in e for e in errs))

    def test_e5_plugin_icons_must_use_mingcute(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            func = root / 'App/Sources/LauncherFunctionIcon.swift'
            func.parent.mkdir(parents=True)
            func.write_text(
                'enum ToolIconPalette { static let red = Color(.sRGB, red: 226 / 255, green: 72 / 255, blue: 72 / 255, opacity: 1) }\n'
                'let bad = Image(systemName: "moon.stars")\n',
                encoding='utf-8',
            )
            ext = root / 'App/Sources/Settings/Pages/Extensions/WindowRoomSettingsViews.swift'
            ext.parent.mkdir(parents=True)
            ext.write_text('let bad = Image(systemName: "terminal")\n', encoding='utf-8')
            manifest = root / 'scripts/mingcute-icons.json'
            manifest.parent.mkdir(parents=True)
            manifest.write_text('{"symbols": {"folder": "folder"}}\n', encoding='utf-8')
            mingcute = root / 'App/Sources/MingCute.swift'
            mingcute.write_text('enum MingCute { static let assets = [\n        "folder": "MingCute-folder",\n    ] }\n', encoding='utf-8')
            sa = root / 'Packages/KulaCore/Sources/ToolService/SystemActionCatalog.swift'
            sa.parent.mkdir(parents=True)
            sa.write_text('let a = SystemAction(sfSymbol: "unmapped.icon")\n', encoding='utf-8')
            errs = rules.check_launcher_icon_invariants(root)
            self.assertTrue(any('LauncherFunctionIcon.swift' in e and 'Image(systemName:)' in e for e in errs))
            self.assertTrue(any('WindowRoomSettingsViews.swift' in e and 'Image(systemName:)' in e for e in errs))
            self.assertTrue(any('unmapped.icon' in e and 'mingcute-icons.json' in e for e in errs))
            self.assertTrue(any('unmapped.icon' in e and 'MingCute.swift' in e for e in errs))

    def test_e6_homebrew_cask(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cask = root / 'Casks/asky.rb'
            cask.parent.mkdir(parents=True)
            cask.write_text('sha256 :no_check\nurl "https://example.com/releases/latest/a.dmg"\n', encoding='utf-8')
            errs = rules.check_homebrew_cask(root)
            self.assertEqual(len(errs), 3)

    def test_release_version_patch_increment_without_carry(self):
        self.assertEqual(release_version.next_patch_version('0.0.9'), '0.0.10')
        self.assertEqual(release_version.next_patch_version('0.3.17'), '0.3.18')
        release_version.validate_release_version('0.3.18', '0.3.17')
        with self.assertRaises(ValueError):
            release_version.validate_release_version('0.4.0', '0.3.17')
        release_version.validate_release_version('0.4.0', '0.3.17', allow_version_jump=True)

    def test_e9_press_feedback_is_forbidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/Bad.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text(
                'struct S: ButtonStyle {\n'
                '    func makeBody(configuration: Configuration) -> some View {\n'
                '        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)\n'
                '    }\n'
                '}\n'
                'let a = view.buttonStyle(.plain)\n'
                'let b = view.glassPointerFeedback(pressed: true, in: Circle())\n',
                encoding='utf-8',
            )
            errs = rules.check_no_press_feedback(root)
            self.assertEqual(len(errs), 3)

    def test_e9_allows_hover_only_feedback(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            good = root / 'App/Sources/Good.swift'
            good.parent.mkdir(parents=True)
            good.write_text(
                '// pressing must stay static\n'
                'let a = view.buttonStyle(.pressless)\n'
                'let b = view.glassHoverFeedback(in: Circle())\n'
                'let c = view.scaleEffect(hovered ? 1.14 : 1)\n',
                encoding='utf-8',
            )
            self.assertEqual(rules.check_no_press_feedback(root), [])

    def test_e8_core_localization_parity(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            res = root / 'Packages/KulaCore/Sources/Contracts/Resources'
            for lang in rules.BUNDLED_LANGUAGES:
                p = res / f'{lang}.lproj/Core.strings'
                p.parent.mkdir(parents=True)
                if lang == 'en':
                    p.write_text('"计数 %d" = "Count %@";\n', encoding='utf-8')
                else:
                    p.write_text('"计数 %d" = "ok %d";\n', encoding='utf-8')
            errs = rules.check_core_localization_parity(root)
            self.assertEqual(len(errs), 1)
            self.assertIn('format arguments differ', errs[0])

    def test_e10_color_token_discipline_rejects_bare_and_raw_colors(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/ChatFormView.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text(
                'let a = Text("x").foregroundStyle(.secondary)\n'
                'let b = Text("y").foregroundStyle(.primary)\n'
                'let c = Color.primary.opacity(0.08)\n'
                'let d = Color(white: 0.22)\n'
                'let e = Color(.sRGB, red: 0.1, green: 0.2, blue: 0.3)\n'
                'let f = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)\n'
                'let g = SettingsPalette.focusBorder(.light)\n',
                encoding='utf-8',
            )
            errs = rules.check_color_token_discipline(root)
            self.assertEqual(len(errs), 7)
            self.assertTrue(any('.secondary' in e for e in errs))
            self.assertTrue(any('.primary' in e for e in errs))
            self.assertTrue(any('Color.primary.opacity' in e for e in errs))
            self.assertTrue(any('Color(white:' in e for e in errs))
            self.assertTrue(any('Color(.sRGB' in e for e in errs))
            self.assertTrue(any('NSColor(srgbRed:' in e for e in errs))
            self.assertTrue(any('SettingsPalette' in e for e in errs))

    def test_e10_color_token_discipline_allows_tokens_and_scoped_exemptions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            good = root / 'App/Sources/ChatFormView.swift'
            good.parent.mkdir(parents=True)
            good.write_text(
                'let a = Text("x").foregroundStyle(ThemeColor.kTextSubtle)\n'
                'let b = Text("y").foregroundStyle(ThemeColor.kText)\n'
                'let c = SolidWindowPalette.focusBorder(.light)\n'
                'let d = BrandTheme.shared.color.color(for: .light)\n',
                encoding='utf-8',
            )
            palette = root / 'App/Sources/SurfaceWindow.swift'
            palette.write_text(
                'enum SolidWindowPalette { static let c = Color(.sRGB, red: 0.1, green: 0.1, blue: 0.1) }\n',
                encoding='utf-8',
            )
            markdown = root / 'App/Sources/ChatMarkdownView.swift'
            markdown.write_text(
                'private enum ChatSyntaxPalette {\n'
                '    static func hex() -> NSColor { NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1) }\n'
                '}\n',
                encoding='utf-8',
            )
            self.assertEqual(rules.check_color_token_discipline(root), [])

            # Adding a raw color outside ChatSyntaxPalette in ChatMarkdownView.swift must still be caught.
            markdown.write_text(
                markdown.read_text(encoding='utf-8')
                + 'let leaked = Color(red: 0.1, green: 0.2, blue: 0.3)\n',
                encoding='utf-8',
            )
            errs = rules.check_color_token_discipline(root)
            self.assertEqual(len(errs), 1)
            self.assertIn('ChatMarkdownView.swift', errs[0])

    def test_e11_filename_middle_truncation_rejects_tail_and_implicit_tail(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/BadFileCard.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text(
                'let a = Text(card.fileName)\n'
                '    .font(.system(size: 14))\n'
                '    .lineLimit(1)\n'
                '    .truncationMode(.tail)\n'
                'let b = Text(folder.lastPathComponent)\n'
                '    .lineLimit(2)\n'
                'let c = Text(name)\n'
                '    .fileNameLineLimit(1)\n'
                '    .truncationMode(.head)\n',
                encoding='utf-8',
            )
            errs = rules.check_filename_middle_truncation(root)
            self.assertEqual(len(errs), 3)

    def test_e11_filename_middle_truncation_allows_middle_and_non_file_tail(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            good = root / 'App/Sources/GoodFileCard.swift'
            good.parent.mkdir(parents=True)
            good.write_text(
                'let a = Text(card.fileName)\n'
                '    .font(.system(size: 14))\n'
                '    .fileNameLineLimit(1)\n'
                'let b = Text(folder.lastPathComponent)\n'
                '    .lineLimit(2)\n'
                '    .truncationMode(.middle)\n'
                'let c = Text(summaryText)\n'
                '    .lineLimit(2)\n'
                '    .truncationMode(.tail)\n',
                encoding='utf-8',
            )
            self.assertEqual(rules.check_filename_middle_truncation(root), [])

    def test_e4_glass_surface_invariants_covers_split_launcher_directory(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/Launcher/LauncherResultListView.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text('view.blendMode(.destinationOut)\n', encoding='utf-8')
            errs = rules.check_glass_surface_invariants(root)
            self.assertEqual(len(errs), 1)
            self.assertIn('LauncherResultListView.swift', errs[0])

    def test_e12_app_localization_parity_catches_missing_tables_keys_and_l10n_drift(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            res = root / 'App/Resources'
            for lang in rules.BUNDLED_LANGUAGES:
                lang_dir = res / f'{lang}.lproj'
                lang_dir.mkdir(parents=True)
                (lang_dir / 'Localizable.strings').write_text('"好" = "OK";\n', encoding='utf-8')
                if lang != 'fr':
                    if lang == 'en':
                        (lang_dir / 'Snippets.strings').write_text('"新建片段" = "New Snippet";\n"多余" = "Extra";\n', encoding='utf-8')
                    else:
                        (lang_dir / 'Snippets.strings').write_text('"新建片段" = "ok";\n', encoding='utf-8')
            swift = root / 'App/Sources/Sample.swift'
            swift.parent.mkdir(parents=True)
            swift.write_text(
                'let a = L10n.text("新建片段", table: .snippets)\n'
                'let b = L10n.text("不存在的键", table: .snippets)\n',
                encoding='utf-8',
            )
            errs = rules.check_app_localization_parity(root)
            self.assertTrue(any('fr.lproj' in e and 'tables differ' in e for e in errs))
            self.assertTrue(any('不存在的键' in e and 'Snippets.strings' in e for e in errs))

    def test_e12_app_localization_parity_passes_for_aligned_tables(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            res = root / 'App/Resources'
            for lang in rules.BUNDLED_LANGUAGES:
                lang_dir = res / f'{lang}.lproj'
                lang_dir.mkdir(parents=True)
                (lang_dir / 'Localizable.strings').write_text('"计数 %d" = "Count %d";\n', encoding='utf-8')
                (lang_dir / 'SystemActions.strings').write_text('"深色模式" = "Dark Mode";\n', encoding='utf-8')
            swift = root / 'App/Sources/Sample.swift'
            swift.parent.mkdir(parents=True)
            swift.write_text('let title = L10n.text("深色模式", table: .systemActions)\n', encoding='utf-8')
            self.assertEqual(rules.check_app_localization_parity(root), [])


if __name__ == '__main__':
    unittest.main()
