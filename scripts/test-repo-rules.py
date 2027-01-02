#!/usr/bin/env python3
"""Unit tests for repository rules and release scripts."""
from __future__ import annotations

import importlib.util
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS_DIR))

import release_version  # noqa: E402
import signing  # noqa: E402

spec = importlib.util.spec_from_file_location('check_repo_rules', SCRIPTS_DIR / 'check-repo-rules.py')
assert spec and spec.loader
rules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rules)


class SettingsTagShapeTests(unittest.TestCase):
    def errors(self, source, name='Settings/Pages/Example.swift'):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / 'App/Sources' / name
            path.parent.mkdir(parents=True)
            path.write_text(source)
            return rules.check_settings_tag_shapes(root)

    def test_rejects_inline_and_indirect_pills(self):
        for snippet in (
            'Text(title).background(fill, in: Capsule())',
            'Text(title).clipShape(\n SwiftUI.Capsule(style: .continuous))',
            'Text(title).background { Capsule().fill(tint) }',
            'let badge = Capsule()\nText(title).overlay(badge.strokeBorder())',
            'Text(title).background(color, in: .capsule)',
            'Text(title).clipShape(.capsule(style: .circular))',
            'InlineStatusPill(title: status)',
            'OnboardingCapsule(.granted)',
            'RoundedRectangle(cornerRadius: 999)',
            'Text(status).cornerRadius(99)',
            'RoundedRectangle(cornerRadius: metrics.height / 2)',
            'RoundedRectangle(cornerRadius: tagHeight * 0.5)',
        ):
            with self.subTest(snippet=snippet):
                self.assertTrue(any('[E45]' in e for e in self.errors(snippet)))

    def test_compact_controls_in_settings_and_onboarding(self):
        for path in ('Settings/Pages/Example.swift', 'Onboarding/OnboardingWindow.swift'):
            for snippet in (
                'SettingsButton(title, minimumWidth: 76) {}',
                'Button("Connect") { connect() }.frame(width: 80)',
                'SettingsStatusBadge(title: status).frame(height: 26)',
                'struct SettingsButton: View { Text(title).frame(width: 64, height: SettingsMetrics.buttonHeight) }',
                'SettingsButton(title) { doWork() }.disabled(busy).frame(width: 72)',
                'Button { save() } label: { Text(title).frame(minWidth: 88) }',
                'SettingsStatusBadge(title: value).overlay { shape.strokeBorder(color) }',
                'DSTag(title: source).frame(minWidth: 99)',
                'struct CustomBadge: View { Text(title).background(fill) }',
                'struct SettingsStatusBadge: View { Text(title).overlay(shape.stroke(tint)) }',
                'struct SettingsMetrics { static let badgeHeight: CGFloat = 26 }',
                'struct SettingsMetrics { static let buttonHeight: CGFloat = 32 }',
                'OnboardingCapsule(.connect)',
            ):
                with self.subTest(path=path, snippet=snippet):
                    self.assertTrue(any('[E45]' in e for e in self.errors(snippet, path)))
            self.assertEqual([], self.errors("""
                SettingsButton(title) { save() }.fixedSize(horizontal: true, vertical: false)
                TextField(title, text: $value).frame(width: 260)
                Button { reload() } label: { Image(name).frame(width: 16, height: 16) }
                SettingsStatusBadge(title: value, tone: .positive)
            """, path))

    def test_shared_controls_reject_rims_wrong_shapes_and_inconsistent_metrics(self):
        for name, changes in {
            'SettingsControls': [
                ('DSRadius.shape(DSRadius.sm)', 'RoundedRectangle(cornerRadius: 7)'),
                ('.background(fill, in: shape)', '.overlay { shape.strokeBorder(fill) }'),
                ('.background(fill, in: shape)', '.frame(width: 72)'),
                ('SettingsActionStyle(prominent:', 'OldStyle(prominent:'),
            ],
            'SettingsMetrics': [
                ('DSRadius.shape(DSRadius.sm)', 'RoundedRectangle(cornerRadius: 6)'),
                ('badgeInset: CGFloat = 8.5', 'badgeInset: CGFloat = 8'),
                ('buttonInset: CGFloat = 12', 'buttonInset: CGFloat = 10'),
                ('buttonIconInset: CGFloat = 10', 'buttonIconInset: CGFloat = 8.5'),
                ('badgeHeight: CGFloat = 20', 'badgeHeight: CGFloat = 22'),
                ('buttonHeight: CGFloat = 24', 'buttonHeight: CGFloat = 28'),
            ],
            'DSDialogShell': [('style: .dialogCancel', 'style: .secondary'),
                                         ('style: .dialogSubmit', 'style: .primaryAccent'),
                                         ('modifiers == .command', 'modifiers.isEmpty'),
                              ('dialogShortcut: primary.shortcut', 'dialogShortcut: .enter')],
        }.items():
            path = (f'DesignSystem/Blocks/{name}.swift' if name == 'DSDialogShell'
                    else f'Settings/Components/{name}.swift')
            source = (SCRIPTS_DIR.parent / 'App/Sources' / path).read_text()
            self.assertEqual([], self.errors(source, path))
            if name in ('SettingsControls', 'SettingsMetrics'):
                self.assertTrue(self.errors(source.replace('DSRadius.sm', 'DSRadius.md'), path))
                self.assertTrue(self.errors(source.replace('DSRadius.shape(DSRadius.sm)', 'Capsule(style: .continuous)'), path))
            for old, new in changes:
                with self.subTest(name=name, change=new):
                    self.assertIn(old, source)
                    self.assertTrue(self.errors(source.replace(old, new), path))

    def test_rejects_retired_native_dialog_buttons(self):
        path = 'NativeGlassBackground.swift'
        source = (SCRIPTS_DIR.parent / 'App/Sources' / path).read_text()
        self.assertEqual([], self.errors(source, path))
        self.assertTrue(self.errors(source + '\nfinal class LegacyCompatibleButton: NSButton {}', path))
        self.assertFalse(self.errors(source + '\n// class LegacyCompatibleButton: NSButton {}', path))

    def test_action_outline_overrides_are_forbidden(self):
        for name in ('Settings/Pages/Example.swift', 'Onboarding/OnboardingWindow.swift'):
            for modifier in ('.border(color)', '.overlay(shape.stroke(color))', '.background { shape.strokeBorder(color) }'):
                self.assertTrue(self.errors('SettingsButton(title) { save() }' + modifier, name))
            self.assertFalse(self.errors('TextField(title, text: $value).overlay(shape.stroke(color))', name))

    def test_exceptions_are_scoped_to_control_and_use(self):
        path = 'Settings/Components/SettingsSearchField.swift'
        field = 'struct SettingsPageSearch: View { let surfaceShape = Capsule() }'
        self.assertEqual([], self.errors(field, path))
        self.assertTrue(self.errors(field))
        self.assertTrue(self.errors(field.replace('SettingsPageSearch', 'NewBadge'), path))
        self.assertTrue(self.errors(field.replace('}', 'Text(title).background(fill, in: Capsule()) }'), path))
        button = 'struct SettingsIconButton: View { Image(name).contentShape( Capsule() ) }'
        self.assertTrue(self.errors(button, 'Settings/Components/SettingsControls.swift'))
        self.assertEqual([], self.errors('Text(message).background(fill, in: Capsule())', 'ClipboardStatusToast.swift'))

    def test_about_progress_bars_do_not_exempt_status_tags(self):
        path = 'Settings/Pages/About/AboutUpdateProgressView.swift'
        bar = ('Capsule(style: .circular)\n.fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))'
               '\n.frame(width: 2.5, height: height)')
        view = 'struct AboutUpdateProgressView: View { ' + bar + ' }'
        self.assertEqual([], self.errors(view, path))
        self.assertTrue(self.errors(view.replace('2.5', '26'), path))
        self.assertTrue(self.errors(view.replace('AboutUpdateProgressView', 'OtherView'), path))
        self.assertTrue(self.errors(view.replace('}', 'Text(title).clipShape(Capsule(style: .circular)) }'), path))

    def test_allows_tags_native_controls_literals_and_comments(self):
        self.assertEqual([], self.errors("""
            SettingsStatusBadge(title: status, tone: .positive)
            DSTag(title: source)
            Toggle(title, isOn: $enabled).toggleStyle(.settingsSwitch)
            Circle().fill(tint)
            Text("Capsule()").background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            // Capsule()
            /* .clipShape(.capsule) */
        """))


class NeutralActionMenuTests(unittest.TestCase):
    def errors(self, source):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / 'App/Sources/Settings/Pages/Example.swift'
            path.parent.mkdir(parents=True)
            path.write_text(source)
            return rules.check_neutral_action_menus(root)

    def test_control_and_dialog_colors(self):
        for snippet in (
            'Button("删除", role: .destructive) {}', 'SettingsButton(title, role:\n ButtonRole.destructive) {}',
            'alert.addButton(withTitle: title).hasDestructiveAction = shouldDelete',
            '.action(title, icon: "trash", destructive: true) {}',
            'Button { remove() } label: { Image(mingCute: "trash").foregroundStyle(ThemeColor.kTextNegative) }',
            'SettingsButton(L10n.text("清空")) {}\n.tint(Color.red)',
            'Button(action: unbind) { Label("移除", systemImage: "minus") }.foregroundColor(.red)',
            'Button { deleteAvatar() } label: { Circle().fill(ThemeColor.kBackgroundNegative) }',
            'Image("trash").foregroundStyle(.red)',
            'Button(action: run) { Text(title) }.tint(.red).help("删除")',
            'MenuRow(title: "清空", color: .red)',
            'MenuRow(title: "删除", color: DSColor.Text.danger)',
            'SettingsButton("清空") {}.background(DSColor.Surface.tagDanger)',
            'MenuRow(title: title, color: DSColor.Text.alertDestructive)',
            'SettingsButton(title) {}.background(DSColor.Surface.alertDestructiveHover)',
            'DSButton(title: title, style: .alertDestructive) {}',
            'struct MoreActionRowLabel: View { Image(icon).foregroundStyle(isTrash ? .kIconSubtle : .kText) }',
        ):
            with self.subTest(snippet=snippet):
                self.assertTrue(any('[E44]' in e for e in self.errors(snippet)))

    def test_unshared_menu_rows(self):
        for snippet in (
            'struct CustomMenuRow: View { var body: some View { Button(title) {} } }',
            'ActionMenuRows { Button("Clear") { run() } }',
            'struct ActionsPopoverRow: View { HStack { Text(title) }.onTapGesture { run() } }',
            'var moreMenu: some View { VStack { Button { run() } label: { HStack { Text(title) } } } }',
            'func menuItem(_ title: String) -> some View { Button(title) {}.padding(8) }',
            'content.popover(isPresented: $show) { VStack { Button("删除") {} }.padding() }',
        ):
            with self.subTest(snippet=snippet):
                self.assertTrue(self.errors(snippet))

    def test_neutral_controls_and_independent_errors(self):
        self.assertEqual(self.errors("""
            // Button(role: .destructive) {}
            let sample = "role: .destructive"
            Button("删除") {}.foregroundStyle(ThemeColor.kText)
            Text(error).foregroundStyle(ThemeColor.kTextNegative)
            let permission: MCPToolPermission = .destructive
            alert.hasDestructiveAction = false
            var moreMenu: some View { ActionMenuRows { ActionMenuButton(title: title, icon: .glyph("trash")) {} } }
            content.popover(isPresented: $show) { Text(detail) }
            content.contextMenu { Button("移除") {} }
        """), [])


class SettingsCellFeedbackTests(unittest.TestCase):
    def test_status_toasts_share_height_and_action_inset(self):
        changes = [
            ('DesignSystem/Tokens/DSMetrics.swift', 'singleLineHeight: CGFloat = 40', 'singleLineHeight: CGFloat = 48'),
            ('DesignSystem/Tokens/DSMetrics.swift', 'inset: CGFloat = 6', 'inset: CGFloat = 5'),
            ('DesignSystem/Components/DSFeedback.swift', '.statusToastLayout(hasAction: hasAction)', '.padding(.vertical, 15)'),
            ('DesignSystem/Components/DSFeedback.swift', '.frame(height: StatusToastLayout.contentHeight)', '.frame(height: 28)'),
            ('Screenshot/ScreenshotPinWindow.swift', '.statusToastLayout()', '.padding(.vertical, 6)'),
        ]
        for name, before, after in changes:
            with self.subTest(name=name, before=before), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                path = root / 'App/Sources' / name
                path.parent.mkdir(parents=True)
                source = (SCRIPTS_DIR.parent / 'App/Sources' / name).read_text(encoding='utf-8')
                path.write_text(source)
                self.assertEqual(rules.check_toast_actions(root), [])
                path.write_text(source.replace(before, after) + '\n// ' + before)
                self.assertTrue(any('[E43]' in e for e in rules.check_toast_actions(root)))

    def test_hud_and_toast_actions_do_not_underline(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / 'App/Sources/Feedback.swift'
            path.parent.mkdir(parents=True)
            path.write_text("""
                struct ClipboardStatusToast: View { var body: some View { Text(title).underline(isAction) } }
                struct PinHUD: View { var body: some View { Button(title) {}.underline() } }
                struct ToastActionButton: View { var body: some View { Text(title) } } // .underline()
                struct AboutPage: View { var body: some View { Text(title).underline() } }
            """)
            errors = rules.check_toast_actions(root)
            self.assertEqual(len(errors), 2, errors)
            self.assertTrue(all('[E43]' in item and 'Feedback.swift:' in item for item in errors))

    def scan(self, source, directory='Settings/Pages'):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / 'App/Sources' / directory / 'Example.swift'
            path.parent.mkdir(parents=True)
            path.write_text(source)
            return rules.check_settings_cell_feedback(root)

    def test_feedback_cannot_grow_rows_or_forms(self):
        for source in (
            'VStack { Toggle(title) {}\n if let error { Text(error) } }',
            'VStack { if let message { Text(message).foregroundStyle(ThemeColor.kTextNegative) } }',
            'struct LoginCell: View { var body: some View { if let warning { Text(warning) } } }',
            'VStack { if showsLoginItemSettingsButton { SettingsButton(title) {} } }',
            'SettingsCardRow { VStack { if !hotKeyStatus.isEmpty { Text(hotKeyStatus) } } }',
            'Section { if case .permissionDenied = state { HStack { SettingsButton(title) {} } } }',
            'VStack { switch result { case .failed(let reason): Text(reason) } }',
            'SettingsDialogCard { if let validationError { errorLabel(validationError) } }',
            'SettingsRowLabel(title: title,\n subtitle: loginStatusSubtitle?.text)',
            'SettingsCommandRow(title: title, error: shortcut.error) { controls }',
            'HStack { VStack { if let conflict = recorder.conflict { Text(conflict) } } }',
            'VStack { if\n state.unavailable { SettingsButton(title) {} } }',
        ):
            with self.subTest(source=source):
                errors = self.scan(source, 'Settings/Components')
                self.assertTrue(errors and all('[E43]' in item and 'Example.swift:' in item for item in errors), errors)

    def test_normal_content_and_non_layout_feedback(self):
        self.assertEqual(self.scan("""
            SettingsPageScrollView { if failed { HStack { Text(message); SettingsButton(title) {} } } }
            VStack {
                // if let error { Text(error) }
                /* if warning { SettingsButton(title) {} } */
                Text("if warning { Text(error) }")
                SettingsRowLabel(title: title, subtitle: description)
                HStack { if permissionDenied { SettingsButton(title) {} } }
                if let error { toast.showError(error) }
                if let status { SettingsStatusBadge(title: status, tone: .neutral) }
                if expanded { Text(detail) }
            }.overlay { if let error { Text(error) } }
        """), [])
        self.assertEqual(self.scan('VStack { if failed { Text(message) } }', 'Launcher'), [])


class ScrollEdgeFadeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.app = self.root / 'App/Sources'
        for name in rules._FADE_WRAPPERS.keys() | rules._FADE_CONTRACTS.keys():
            path = self.app / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text((rules.ROOT / 'App/Sources' / name).read_text())

    def reject(self, name, old, new):
        path = self.app / name
        source = path.read_text()
        self.assertIn(old, source)
        path.write_text(source.replace(old, new, 1))
        try:
            errors = rules.check_scroll_edge_fades(self.root)
            self.assertTrue(errors and all(name in e and '[E41]' in e for e in errors), errors)
            with patch.object(rules, 'run_all_checks', rules.check_scroll_edge_fades), \
                 patch.object(sys, 'argv', ['check-repo-rules.py', '--root', str(self.root)]), patch('sys.stderr'):
                self.assertEqual(rules.main(), 1)
        finally:
            path.write_text(source)

    def test_shared_wrappers_and_native_preview(self):
        (self.app / 'Preview.swift').write_text("""
            // ScrollView { Example() }
            let example = "NSScrollView()"
            AskyScrollView { Example() }
            let scroll = NSScrollView()
            scroll.installAskyFadingViewport()
        """)
        self.assertEqual(rules.check_scroll_edge_fades(self.root), [])

    def test_editor_and_shared_mask_are_both_required(self):
        name = 'Launcher/LauncherForm.swift'
        self.reject(name, 'LauncherScrollView(', 'ScrollView(')
        self.reject(name, '= DSLauncherEditorColumns<', '= UnmaskedColumns<')
        columns = 'DesignSystem/Launcher/DSLauncherForms.swift'
        self.reject(columns, 'LauncherEditorScrollView(width: width) {', 'Group {')
        self.reject(name, 'fadeLeadingInset: width / 2', 'fadeLeadingInset: 0')
        self.reject(name, '.frame(width: width, alignment: .center)', '.clipped()')
        self.reject(columns, '.overlay(alignment: .leading)', '.background(alignment: .leading)')
        self.reject('ScrollEdgeBlur.swift', '.padding(.leading, leadingInset)', '')
        mask = '.scrollEdgeFade(axis == .vertical ? metrics.fade : ScrollEdgeFade())'
        for replacement in ('', '.clipped()', '.mask { Color.black }', '// ' + mask):
            self.reject('FadingScrollIndicator.swift', mask, replacement)
        self.reject('Launcher/LauncherScrollView.swift', '.scrollEdgeFade(metrics.fade, leadingInset: fadeLeadingInset)', '.mask { Color.black }')
        self.reject('Settings/Components/SettingsForm.swift',
                    '.scrollEdgeFade(fade)',
                    '.clipped()')

    def test_variable_blur_and_fade_cannot_be_separated(self):
        name = 'ScrollEdgeBlur.swift'
        self.reject(name, 'ScrollEdgeBlurOverlay(spec: fade.blurSpec)', 'Color.clear')
        self.reject(name, 'fade.stops(height: geometry.size.height)', '[]')
        self.reject(name, 'layer.filters = [filter]', 'layer.filters = []')
        self.reject(name, '.allowsHitTesting(false)', '.allowsHitTesting(true)')
        self.reject('AppKitScrollIndicator.swift', 'host.spec = fade.blurSpec', 'host.spec = ScrollEdgeBlurSpec()')

    def test_form_chrome_and_compact_edges_are_required(self):
        name = 'Launcher/LauncherForm.swift'
        self.reject(name, '.padding(.bottom, -bottom)', '')
        self.reject(name, 'footerHeight: LauncherLayout.actionBarHeight,', 'footerHeight: 0,')
        self.reject('Settings/Components/SettingsSearchField.swift', 'compact: true', 'compact: false')
        self.reject('Settings/Chrome/SettingsSidebar.swift',
                    '.scrollEdgeFade(fade)', '')
        self.reject('Agent/TranscriptView.swift', '.scrollEdgeFade(fade)', '')

    def test_storybook_preserves_bottom_fade(self):
        self.reject('DesignSystem/Storybook/Storybook.swift', 'AskyScrollView { pages }', 'AskyScrollView(fadesBottom: false) { pages }')
        self.reject('FadingScrollIndicator.swift', 'fadesBottom: Bool = true', 'fadesBottom: Bool = false')
        self.reject('Launcher/LauncherForm.swift', 'LauncherScrollView(headerHeight:',
                    'LauncherScrollView(fadesBottom: false, headerHeight:')

    def test_viewports_reach_the_divider(self):
        self.reject('LauncherActions.swift', 'rows: rows)\n            LauncherActionsSearchFooter', 'rows: rows).padding(.bottom, 8) LauncherActionsSearchFooter')
        self.reject('ClipboardDetailView.swift', '.padding(.bottom, -GlassWindowLayout.contentInset)', '')
        self.reject('Launcher/LauncherScrollView.swift', '.padding(.bottom, -dividerInset)', '')

    def test_open_and_overlapping_edges_fade_to_the_rim(self):
        name = 'ScrollEdgeBlur.swift'
        self.reject(name, 'footer > 0 ? footer : exposed', 'footer')
        self.reject(name, '1 - strength * ramp(t)', '1 - strength * t')
        self.reject(name, '(height - fadeStartY) * t', '(height - fadeStartY) * 0.2 * t')
        self.reject('Agent/TranscriptView.swift', 'preserveHeader: true', 'preserveHeader: false')

    def test_settings_only_fade_under_header(self):
        settings = 'Settings/Components/SettingsForm.swift'
        self.reject(settings, 'header: header, fadesBottom: header == 0)', 'header: header)')
        self.reject(settings, 'fadesBottom: header == 0', 'fadesBottom: false')
        self.reject(settings, 'installAskyFadingViewport(header: header, fadesBottom: header == 0)',
                    'installAskyFadingViewport(header: header)')
        self.reject('Settings/Chrome/SettingsSidebar.swift', '.scrollEdgeFade(fade)',
                    '.scrollEdgeFade(fade, clearTop: Self.searchBottom)')
        self.reject('ScrollEdgeBlur.swift', 'compact: compact, fadesBottom: fadesBottom)',
                    'compact: compact, fadesBottom: false)')
        self.reject('ScrollEdgeBlur.swift', 'fadesBottom && bottomProgress', 'bottomProgress')
        self.reject('ScrollEdgeBlur.swift', 'fadesBottom: Bool = true', 'fadesBottom: Bool = false')
        self.reject(settings, '.scrollEdgeFade(fade)', '.scrollEdgeFade(fade, clearTop: topInset)')
        self.reject('ScrollEdgeBlur.swift', 'clearEnd: min(end, headerRim)',
                    'clearEnd: 88')

    def test_nested_or_adjacent_viewports_cannot_borrow_a_mask(self):
        (self.app / 'Launcher/Detail.swift').write_text("""
            AskyScrollView { SwiftUI.ScrollView { Row() }.clipped() }
            let first = NSScrollView()
            let second = NSScrollView.init(frame: .zero)
            second.installAskyFadingViewport()
            first.installAskyScrollIndicator()
            List { Row() }
        """)
        errors = rules.check_scroll_edge_fades(self.root)
        self.assertEqual(len(errors), 3, errors)
        for line in [2, 3, 7]:
            self.assertTrue(any(f'Detail.swift:{line}: [E41]' in e for e in errors), errors)


class FormContractTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for rel in rules._FORM_CONTRACTS:
            path = self.root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text((rules.ROOT / rel).read_text())

    def reject(self, filename, old, new):
        path = next(self.root.rglob(filename))
        original = path.read_text()
        self.assertIn(old, original)
        path.write_text(original.replace(old, new, 1))
        try:
            errors = rules.check_form_choices_and_aliases(self.root)
            self.assertTrue(errors and all('[E42]' in item for item in errors), errors)
        finally:
            path.write_text(original)

    def test_shared_controls(self):
        self.assertEqual(rules.check_form_choices_and_aliases(self.root), [])
        self.reject('SettingsChoiceMenu.swift', 'Bool { canFocus }', 'Bool { false }')
        self.reject('QuicklinkApplicationPicker.swift', 'canFocus: enabled', 'canFocus: false')
        self.reject('SettingsDialog.swift', 'FormKeyLoop.controls', 'legacy.controls')
        self.reject('LauncherPanelController.swift', 'FormKeyLoop.handle', 'legacy.handle')
        self.reject('FormKeyLoop.swift', 'view is SettingsChoiceAnchorView', 'false')

    def test_localized_alias_subtitles(self):
        for lang in rules.BUNDLED_LANGUAGES:
            rel = Path('App/Resources', lang + '.lproj', 'Localizable.strings')
            (self.root / rel).parent.mkdir(parents=True)
            (self.root / rel).write_text((rules.ROOT / rel).read_text())
        self.assertEqual(rules.check_form_choices_and_aliases(self.root), [])
        path = self.root / 'App/Resources/en.lproj/Localizable.strings'
        path.write_text(path.read_text().replace('Run local scripts with aliases', 'Run local scripts with keywords'))
        self.assertIn('[E42]', rules.check_form_choices_and_aliases(self.root)[0])

    def test_alias_storage_and_copy(self):
        self.reject('ScriptCommandStore.swift', 'var title:', 'var keyword: String?\n    var title:')
        self.reject('SettingsPreferences.swift', 'try c.encode(scriptAliases,', 'try c.encode(other,')
        self.reject('SettingsPreferences.swift', 'try c.encode(scriptHotKeys,', 'try c.encode(other,')
        path = self.root / 'App/Resources/zh-Hans.lproj/Commands.strings'
        path.parent.mkdir(parents=True)
        path.write_text('"别名" = "关键词（可选）";')
        self.assertIn('[E42]', rules.check_form_choices_and_aliases(self.root)[0])


class MoreActionsScrollTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for name in rules._MENU_FILES:
            path = self.root / 'App/Sources' / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text((rules.ROOT / 'App/Sources' / name).read_text())

    def reject(self, name, old, new):
        path = self.root / 'App/Sources' / name
        source = path.read_text()
        self.assertIn(old, source)
        path.write_text(source.replace(old, new, 1))
        try:
            errors = rules.check_more_actions_scroll(self.root)
            self.assertTrue(errors and all('[E40]' in item for item in errors), errors)
            with patch.object(rules, 'run_all_checks', rules.check_more_actions_scroll), \
                 patch.object(sys, 'argv', ['check-repo-rules.py', '--root', str(self.root)]), \
                 patch('sys.stderr'):
                self.assertEqual(rules.main(), 1)
        finally:
            path.write_text(source)

    def test_gated_keyboard_and_search(self):
        self.assertEqual(rules.check_more_actions_scroll(self.root), [])

    def test_menu_cannot_wrap(self):
        for bad in ('destination(actionSelection, count: count)', '(actionSelection + delta + count) % count',
                    'actionSelection == count - 1 ? 0 : next'):
            self.reject('Launcher/LauncherModel+Navigation.swift', 'actionSelection = next', 'actionSelection = ' + bad)
        self.reject('Launcher/LauncherTypeMenu.swift', 'highlighted = next', 'highlighted = rows[(i + 1) % rows.count]')
        self.reject('MenuSelectionNavigation.swift', 'return min(max(next, 0), count - 1)', 'return next % count')

    def test_no_manual_wrap_before_clamp(self):
        self.reject('MenuSelectionNavigation.swift', 'let (next, overflow)',
                    'if current == 0 && delta < 0 { return count - 1 }; let (next, overflow)')
        self.reject('Launcher/LauncherTypeMenu.swift', 'highlighted = next',
                    'highlighted = next == rows.last ? rows.first : next')
        self.reject('Agent/AgentComposerView.swift', 'next != mentionSelectionIndex', 'true')
        self.reject('Launcher/LauncherModel+Navigation.swift', 'selection = order[next]',
                    'selection = order[next == order.count - 1 ? 0 : next]')

    def test_window_menus_share_navigation_and_search(self):
        for name in rules._APP_MENU_HEADERS:
            self.reject(name, 'LauncherAppMenuOverlay(', 'CustomOverlay(')
        self.reject('Launcher/LauncherAppMenu.swift', '!items[$0].disabled', 'true')
        self.reject('Launcher/LauncherAppMenu.swift', 'SearchableActionsMenu(', 'CustomMenu(')

    def test_menu_edges_must_not_reveal_again(self):
        for name, (_, current) in rules._MORE_KEYS.items():
            self.reject(name, 'next != ' + current, 'true')
            self.reject(name, 'actionNavigation.revealFromKeyboard(next)',
                        'actionNavigation.revealFromKeyboard(next); actionNavigation.revealFromKeyboard(next)')
        self.reject('Launcher/LauncherTypeMenu.swift', 'next != highlighted', 'true')

    def test_settings_more_scroll_only_after_keyboard_move(self):
        name = 'Settings/Components/SettingsMoreMenu.swift'
        self.reject(name, 'placement.isScrollable, nextPosition != currentPos', 'placement.isScrollable')
        self.reject(name, 'hoveredID = id', 'hoveredID = id; navigation.revealFromKeyboard(id)')
        self.reject(name, 'highlightedID = ids[nextPosition]', 'highlightedID = ids.first')

    def test_random_identity(self):
        for bad in ('let id = UUID()', 'var id: UUID { UUID.init() }'):
            self.reject('LauncherActions.swift', 'var id: Kind { kind }', bad)
        self.reject('LauncherActions.swift', 'ForEach(Self.rows(actions))', 'ForEach(actions, id: UUID())')

    def test_selection_and_hover_cannot_scroll(self):
        self.reject('MoreActionsList.swift', 'onChange(of: navigation)', 'onChange(of: selection)')
        self.reject('MoreActionsList.swift', 'MoreActionsRowID(request.row)', 'MoreActionsRowID(selection)')
        self.reject('LauncherActions.swift', 'MoreActionsList(viewport:',
                    'rows().onChange(of: selection) { proxy.scrollTo(selection) }\nMoreActionsList(viewport:')
        self.reject('ContentPreviewWindow.swift', '.background(MoreActionPointer',
                    '.onHover { proxy.scrollTo(index) }.background(MoreActionPointer')

    def test_passive_tracking_cannot_navigate(self):
        self.reject('MoreActionsList.swift', '.mouseMoved, .inVisibleRect', '.mouseEnteredAndExited, .inVisibleRect')
        self.reject('LauncherModel.swift', 'var actionSelection = 0',
                    'var actionSelection = 0 { didSet { actionNavigation.revealFromKeyboard(actionSelection) } }')
        self.reject('ClipboardWindow.swift', 'controller.performSelectedAction(index)',
                    'controller.actionNavigation.revealFromKeyboard(index)')

    def test_menu_targets_keep_focus_clear(self):
        self.reject('MoreActionsList.swift', 'MenuScrollReader { proxy in', 'ScrollViewReader { proxy in')
        self.reject('AgentCapabilityTagSupport.swift', '.menuScrollTarget(option.id)', '.id(option.id)')
        self.reject('Launcher/LauncherTypeMenu.swift', '.onMenuPointerMove(index: index)', '.onHover')
        self.reject('Settings/Components/SettingsSearchField.swift', 'var boundsVerticalScroll = true',
                    'var boundsVerticalScroll = false')

    def test_geometry_and_elastic_overshoot(self):
        self.reject('MoreActionsList.swift', 'boundsVerticalScroll: true', 'boundsVerticalScroll: false')
        self.reject('Settings/Components/SettingsSearchField.swift', 'boundsVerticalScroll: boundsVerticalScroll',
                    'boundsVerticalScroll: false')
        self.reject('FadingScrollIndicator.swift', 'verticalScrollElasticity = .none', 'verticalScrollElasticity = .allowed')
        self.reject('MoreActionsList.swift', '.frame(height: viewport)',
                    '.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }')


class LauncherFooterTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.path = self.root / rules._LAUNCHER_FORM
        self.path.parent.mkdir(parents=True)
        self.source = (SCRIPTS_DIR.parent / rules._LAUNCHER_FORM).read_text()

    def test_shared_edges(self):
        self.path.write_text(self.source)
        self.assertEqual(rules.check_launcher_form_footer(self.root), [])

    def test_edge_overrides(self):
        padding = '.padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)'
        for before, after in (
            ('var isPrompt', 'var trailingInset = GlassWindowLayout.edgeInset\n    var isPrompt'),
            ('var isPrompt', 'let leadingInset: CGFloat\n    var isPrompt'),
            ('var isPrompt', 'let footerInset: CGFloat\n    var isPrompt'),
            ('var isPrompt', 'let actionBarInset: CGFloat\n    var isPrompt'),
            (padding, '.padding(.trailing, 55) // ' + padding),
            (padding, padding + '\n            .padding(.leading, 4)'),
            (padding, '.padding([.horizontal, .bottom], 8)'),
            (padding, padding + '.offset(x: -12)'),
        ):
            with self.subTest(change=after):
                self.assertIn(before, self.source)
                self.path.write_text(self.source.replace(before, after, 1))
                errors = rules.check_launcher_form_footer(self.root)
                self.assertEqual(len(errors), 1, errors)
                self.assertIn('[E39]', errors[0])


class LauncherLinkTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for path in rules._LINK_FILES:
            dest = self.root / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text((SCRIPTS_DIR.parent / path).read_text())

    def test_valid_routes(self):
        self.assertEqual(rules.check_launcher_deep_links(self.root), [])

    def test_omissions(self):
        for index, before, after in (
            (0, 'switch target {', 'switch target { default: return nil'),
            (0, 'return .init(.snippet, id)', 'return nil'),
            (0, 'return .init(.command, "files", query: id)', 'return .init(.command, "ghost", query: id)'),
            (1, 'case AppModel.quicklinkCreate.0:', 'case "missing":'),
            (9, '("newChat",', '("future",'),
            (0, 'case .systemSetting:', 'case .unused:'),
            (0, 'asky://settings/', 'asky://unhandled/'),
            (1, 'case .windowCommand:', 'case .missing:'),
            (1, 'case .windowCommand:', 'case .windowCommand: return nil'),
            (12, 'case app, file,', 'case future, app, file,'),
            (2, 'matches(.copyCommandLink)', 'false'),
            (3, 'case shortcut, application', 'case shortcut, application, future'),
            (4, 'case "screenshot":', 'case "missing":'),
            (4, 'case "note":', 'case "removed":'),
            (5, 'AskyCommandLink.Kind.allCases', '[]'),
            (5, 'case .plugin:', 'case .missing:'),
            (7, 'commandDispatcher.open(link)', 'return'),
            (8, 'SystemActionCatalog.all', '[]'),
        ):
            with self.subTest(before=before):
                path = self.root / rules._LINK_FILES[index]
                text = path.read_text()
                self.assertIn(before, text)
                path.write_text(text.replace(before, after))
                self.assertTrue(rules.check_launcher_deep_links(self.root))
                path.write_text(text)

    def test_new_result(self):
        path = self.root / rules._LAUNCHER / 'NewResult.swift'
        path.write_text('SearchResult(source: .keyword, target: TargetRef(kind: "new-command", identifier: id))')
        self.assertTrue(any('new-command' in error for error in rules.check_launcher_deep_links(self.root)))


class SigningTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.app = Path(tmp.name) / 'Asky.app'
        self.runtime = self.app / 'Contents/XPCServices/AskyPluginRuntime.xpc'
        self.runtime.mkdir(parents=True)

    def test_signs_sandboxed_runtime_before_host(self):
        with patch.object(signing, 'check_identity', return_value=signing.RELEASE_IDENTITY), \
                patch.object(signing.subprocess, 'run') as run:
            signing.sign_bundle(self.app, 'certificate')
        signed = [call.args[0] for call in run.call_args_list if '--sign' in call.args[0]]
        self.assertEqual([cmd[-1] for cmd in signed], [str(self.runtime), str(self.app)])
        for cmd, path in zip(signed, ('PluginService/Runtime.entitlements', 'App/Asky.entitlements')):
            self.assertEqual(cmd[cmd.index('--sign') + 1], 'certificate')
            self.assertEqual(cmd[cmd.index('--options') + 1], 'runtime')
            self.assertIn('--timestamp', cmd)
            self.assertEqual(cmd[cmd.index('--entitlements') + 1], str(SCRIPTS_DIR.parent / path))

    def test_release_checks_signed_entitlements(self):
        sandbox = {'com.apple.security.app-sandbox': True}
        debug = {'com.apple.security.get-task-allow': True}
        for runtime, host, error in (
            ({**sandbox, **debug}, {}, 'get-task-allow'),
            ({}, {}, 'sandboxed'),
            (sandbox, debug, 'get-task-allow'),
        ):
            with self.subTest(runtime=runtime, host=host), \
                    patch.object(signing.subprocess, 'check_output', side_effect=[
                        plistlib.dumps(runtime), plistlib.dumps(host)]), \
                    self.assertRaisesRegex(SystemExit, error):
                signing.verify_release_entitlements(self.app)

    @staticmethod
    def _project_entitlements_bytes(repo_root: Path, rel_path: str) -> bytes:
        path = repo_root / rel_path
        if path.is_file():
            return path.read_bytes()
        project_yml = (repo_root / 'project.yml').read_text(encoding='utf-8')
        props: dict[str, object] = {}
        in_entitlements = False
        matched_path = False
        in_properties = False
        props_indent = -1
        for line in project_yml.splitlines():
            stripped = line.strip()
            if not stripped or stripped.startswith('#'):
                continue
            indent = len(line) - len(line.lstrip(' '))
            if stripped == 'entitlements:':
                in_entitlements = True
                matched_path = False
                in_properties = False
                continue
            if in_entitlements and not in_properties:
                if stripped == f'path: {rel_path}':
                    matched_path = True
                    continue
                if matched_path and stripped == 'properties:':
                    in_properties = True
                    props_indent = indent
                    continue
            elif in_properties:
                if indent <= props_indent:
                    break
                if ':' in stripped:
                    key, raw_value = stripped.split(':', 1)
                    key = key.strip().strip('"\'')
                    raw_value = raw_value.strip().strip('"\'')
                    if raw_value.lower() == 'true':
                        props[key] = True
                    elif raw_value.lower() == 'false':
                        props[key] = False
                    else:
                        props[key] = raw_value
        if not matched_path:
            raise FileNotFoundError(f'Missing {rel_path} and no matching entitlements block in project.yml')
        return plistlib.dumps(props)

    def test_release_accepts_project_entitlements(self):
        with patch.object(signing.subprocess, 'check_output', side_effect=[
            self._project_entitlements_bytes(SCRIPTS_DIR.parent, path)
            for path in ('PluginService/Runtime.entitlements', 'App/Asky.entitlements')
        ]) as read:
            signing.verify_release_entitlements(self.app)
        self.assertEqual([call.args[0][-1] for call in read.call_args_list], [str(self.runtime), str(self.app)])


class CardTemplateRuleTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, path, source):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source, encoding='utf-8')

    def errors(self, text, name='ChatReviewCard.swift'):
        self.write('App/Sources/' + name, text)
        errors = rules.check_chat_card_templates(self.root)
        self.assertTrue(all('[E36]' in error for error in errors))
        return '\n'.join(errors)

    def test_shell_is_required_per_type_even_with_a_valid_neighbor(self):
        self.assertIn('ChatWildCard must compose', self.errors('''
            struct ChatSafeCard: View { var body: some View { ChatCardShell(identifier: "ok") { header } } }
            struct ChatWildCard: View { var body: some View { Text("no shell") } }
        ''', 'Unrelated.swift'))

    def test_raw_material_cannot_hide_behind_a_filename_or_comments(self):
        errors = self.errors('''let shape = UnevenRoundedRectangle(cornerRadii: radii)
            .fill(SolidWindowPalette /* bypass */ .chatBubble(scheme))''', 'Other.swift')
        self.assertIn('Other.swift:2: [E36]', errors)
        self.assertIn('grouped corners', self.errors('UnevenRoundedRectangle(cornerRadii: radii)'))
        self.assertIn('bottom inset', self.errors('content.padding(.bottom, 12)'))

    def test_unprefixed_agent_card_and_shared_copy_bar_are_covered(self):
        self.assertIn('must compose', self.errors('struct ReceiptCard: View { var body: some View { header } }',
                                                  'Agent/Receipt.swift'))
        self.assertIn('iconActions', self.errors('Button("Copy", action: copy)', 'ChatRichBlockActionBar.swift'))

    def test_shell_and_token_geometry_cannot_regress(self):
        shell = 'Agent/CardTemplates/ChatCardShell.swift'
        self.assertIn('bottom inset', self.errors('content.padding(.bottom, 12)', shell))
        self.assertEqual('', self.errors('header.padding(.bottom, headerGap)\n'
                                         'shell.padding(.bottom, ChatCardTokens.bottomPadding)', shell))
        values = dict(standardMaxWidth=360, outerCornerRadius=24, linkedCornerRadius=6, horizontalPadding=16,
                      bottomPadding=16, dividerHeight=1, headerIconSize=24)
        tokens = '\n'.join(f'static let {k}: CGFloat = {v}' for k, v in values.items())
        path = 'Agent/CardTemplates/ChatCardTokens.swift'
        self.assertEqual('', self.errors(tokens, path))
        self.assertIn('bottomPadding', self.errors(tokens.replace('bottomPadding: CGFloat = 16',
                                                                  'bottomPadding: CGFloat = 12'), path))

    def test_link_cover_exception_is_path_scoped(self):
        stage = 'UnevenRoundedRectangle(cornerRadii: radii).fill(ChatCardTokens.background(scheme))'
        self.assertEqual('', self.errors(stage, 'ChatLinkCard.swift'))
        self.assertIn('grouped corners', self.errors(stage, 'Other/ChatLinkCard.swift'))

    def test_destructive_actions_fail_even_in_diff_templates(self):
        for style in ('.foregroundColor(.red)', '.background(Color.red)', '.tint( .red )',
                      '.foregroundStyle(ThemeColor.kTextNegative)', '.buttonStyle(.destructive)'):
            with self.subTest(style=style):
                self.assertIn('[E36]', self.errors('ChatCardActionButton(title: "删除") {}' + style,
                                                   'Agent/CardTemplates/ChatCardDiffView.swift'))
        self.assertIn('primary or secondary', self.errors('Button(role: .destructive) {}'))

    def test_diff_semantics_and_footer_titles_are_allowed(self):
        self.assertEqual('', self.errors('''
            case .removed: ThemeColor.kTextNegative.color(for: scheme)
            case .added: ThemeColor.kTextPositive.color(for: scheme)
            ChatCardHeaderTrailing.iconActions([.copy(text: after, accessibilityLabel: L10n.text("复制新内容"))])
        ''', 'Agent/CardTemplates/ChatCardDiffView.swift'))
        self.assertEqual('', self.errors('''
            struct ChatReviewCard: View {
                var body: some View {
                    ChatCardShell(identifier: "sample") {
                        ChatCardHeader(title: .plain(title), icon: .dataSource(.memory), trailing: .badge("修改"))
                    } footer: {
                        .passive(.single(.init(title: "复制内容", identifier: "copy", action: copy)))
                    }.contextMenu { Button("Copy", action: copy) }
                }
            }
            // Image(mingCute: "copy")
            /* Button("复制") { } */
            let example = "Color.red, .destructive, SolidWindowPalette.chatBubble(scheme)"
        '''))

    def test_header_escape_hatches_are_rejected(self):
        for source in ('Image(\n mingCute: "copy", size: 24)', 'Button("Copy", action: copy)',
                       'Button(\n NSLocalizedString("复制新内容", comment: "")) { copy() }',
                       'Button { copy() } label: { Text(L10n.text("复制")) }'):
            with self.subTest(source=source):
                self.assertIn('[E36]', self.errors('var header: some View { ' + source + ' }'))
        self.assertIn('closed enums', self.errors('struct ChatCardHeader<I: View>: View {}',
                                                  'Agent/CardTemplates/ChatCardSlots.swift'))

    def test_titles_are_clean_without_restricting_body_questions_or_extensions(self):
        for text in ('创建？', 'What?', '同步！', 'Done!', '完成。', 'Done.', '日期 · 天气', '¿Crear'):
            with self.subTest(text=text):
                self.assertIn('punctuation', self.errors(f'ChatCardHeader(title: .plain("{text}"))'))
        self.assertIn('typed ChatCardTitle', self.errors('ChatCardHeader(title: "文件")'))
        self.assertEqual('', self.errors('ChatCardHeader(title: .fileName("v1.2.md"))\nText("可以吗？")'))
        self.assertIn('punctuation', self.errors('let headerTitle: String = "修改？"', 'Agent/ApprovalCardPresentation.swift'))

    def test_multiline_and_indirect_card_titles(self):
        self.assertIn('punctuation', self.errors('ChatCardHeader(title: .plain(\n L10n.text("继续？")))'))
        self.assertIn('punctuation', self.errors('let title = "进度 · 天气"\nChatCardHeader(title: .plain(title))'))
        self.assertIn('punctuation', self.errors('var categoryTitle: String {\n return "完成!"\n}', 'ToolResultCardView.swift'))

    def test_confirmation_and_translated_titles(self):
        name = 'ConfirmationCenter.swift'
        self.assertIn('punctuation', self.errors('func title(for request: Request) { ["notes": "确认？"] }', name))
        self.write('App/Resources/en.lproj/Localizable.strings', '"修改" = "Edit?";')
        self.assertIn('Localizable.strings', self.errors('func title(for request: Request) { ["key": "修改"] }', name))
        self.write('App/Resources/en.lproj/Localizable.strings', '"修改" = "Edit";')
        self.assertEqual('', self.errors('func title(for request: Request) { ["key": "修改"] }', name))

    def test_header_group_counts_top_level_actions_only(self):
        for values in ('', 'a, b, c, d', '.copy(text: x, accessibilityLabel: y), a, b, c,'):
            self.assertIn('one to three', self.errors(f'.iconActions([{values}])'))
        self.assertEqual('', self.errors('.iconActions([.action(symbol: "x", accessibilityLabel: "a,b", action: { f(a,b) }), b, c,])'))
        self.assertIn('dynamic header', self.errors('struct ChatRichBlockActionBar {}', 'ChatRichBlockActionBar.swift'))

    def test_decisions_and_passive_buttons_have_fixed_emphasis(self):
        for args in ('primary: a, primary: b, secondary: []', 'primary: a, secondary: [b,c,d]'):
            self.assertIn('one primary', self.errors(f'.decision({args})'))
        self.assertIn('ChatCardFooter', self.errors('ChatCardAction(title: x, role: .primary)'))
        self.assertIn('Passive footers', self.errors('.passive(.stacked(a, b, c))'))
        self.assertEqual('', self.errors('.decision(primary: a, secondary: [.init(title: b, action: run), c])'))
        self.assertIn('Only the first', self.errors('return [(a, .primary), (b, .primary)]',
                                                   'Agent/CardTemplates/ChatCardActions.swift'))

    def test_body_styles_and_shared_fade(self):
        self.assertIn('shared ChatCardBody', self.errors('content.mask(LinearGradient(stops: []))'))
        self.assertEqual('', self.errors('content.chatCardBody(.openContent)'))
        self.assertIn('four shared', self.errors('let stops = [Stop(location: 0.2)]',
                                                'Agent/CardTemplates/ChatCardBody.swift'))
        self.write('App/Sources/ChatFormView.swift', 'struct ChatFormView { /* .interactiveForm */ }')
        self.assertIn('interactiveForm', '\n'.join(rules.check_chat_card_templates(self.root)))

    def test_unknown_kinds_cannot_be_swallowed(self):
        self.assertIn('default branch', self.errors('switch source { case .web: .link; default: nil }',
                                                    'DataSourceIcon.swift'))
        self.assertIn('default branch', self.errors('switch field.type { default: EmptyView() }', 'ChatFormView.swift'))

    def test_catalog_checks_raw_and_grouped_cases_without_counting_examples(self):
        self.write('Packages/KulaCore/Sources/Contracts/ToolResultCard.swift',
                   'enum Kind: CaseIterable { case note, memory } struct Action { enum Kind { case copy } }')
        self.write('Packages/KulaCore/Sources/Contracts/Tools.swift', 'enum DataSourceID: CaseIterable { case web }')
        self.write('App/Sources/ChatForm.swift', 'enum Kind: String, CaseIterable { case range = "time_range" }')
        catalog = 'App/Tests/ChatCardCatalogRegression.swift'
        self.write(catalog, 'card("sample", .note, .notes) // field(.range, "time")')
        errors = rules.check_chat_card_templates(self.root)
        self.assertEqual(len(errors), 3)
        self.assertIn('samples: memory.', errors[0])
        self.assertIn('samples: range.', errors[1])
        self.assertIn('samples: web.', errors[2])
        self.write(catalog, '''card("sample", .note, .notes)
            card("second", .memory, .memory)
            field(.range, "time")
            let tools = [.web: "web_search"]''')
        self.assertEqual([], rules.check_chat_card_templates(self.root))
        renderer = 'App/Sources/ToolResultCardView.swift'
        self.write(renderer, 'switch model.kind { case .note: contents }')
        self.assertIn('rendering cases: memory', rules.check_chat_card_templates(self.root)[0])
        self.write(renderer, 'switch model.kind { case .note, .memory: contents }')
        self.assertEqual([], rules.check_chat_card_templates(self.root))


class ProtocolRuleTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for rel in (rules._PROTOCOL_SOURCE, rules._PROTOCOL_TEST, *rules._PROTOCOL_ROUTES):
            self.write(rel, (rules.ROOT / rel).read_text(encoding='utf-8'))

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')

    def errors(self):
        return rules.check_reply_protocol(self.root)

    def test_e37_registered_prompts_and_safe_routes(self):
        self.write('Extra/Prompt.swift', 'let p = "<asky-reaction>👍</asky-reaction><think>private</think>"')
        self.write('Resources/Prompts/form.md', '```asky-form\n{}\n```')
        self.write('App/Sources/View.swift', '// Text(item.text)\nText(AgentReplyProtocol.visible(item.text))')
        self.assertEqual(self.errors(), [])

    def test_e37_unknown_tags_and_prompt_containers(self):
        self.write('Extra/Prompt.swift', 'let p = "<asky-foo>👍</asky-foo><private_task>abc</private_task>"')
        self.write('Nested/Prompts/rules.txt', '```asky-new_form\nsecret\n```')
        self.write('Other/Model.swift', 'let p = "</asky-future>"')
        self.write('Extra/Client.swift', 'let systemPrompt = "<private_block>abc</private_block><no_output/>"')
        errors = self.errors()
        self.assertEqual(len(errors), 6, errors)
        for name in ('asky-foo', 'private_task', 'asky-new_form', 'asky-future', 'private_block', 'no_output'):
            self.assertTrue(any('[E37]' in e and name in e for e in errors))

    def test_e37_private_regex_and_raw_sinks(self):
        self.write('App/Sources/Agent/Another.swift', '''let pattern = #"^<asky-reaction>(.*)</asky-reaction>$"#
            let re = try Regex("<asky-form>")
            MessageClipboard.copy(item.text)
            ChatMarkdownView(text: message.text)
            preview.showCode(text: reply.text)
        ''')
        errors = self.errors()
        self.assertEqual(len(errors), 5, errors)
        self.assertTrue(all('[E37]' in e for e in errors))

    def test_e37_bypassed_routes_missing_handler_and_missing_test(self):
        for rel, before, after in [
            ('App/Sources/Agent/AgentReplyNotifications.swift', 'AgentReplyProtocol.visible(body)', 'body'),
            ('App/Sources/Agent/ReplyBubbleStream.swift', 'AgentMessageSplit.preview(source)', '[source]'),
            ('App/Sources/ChatShareCard.swift', 'ChatFormParser.parse(text, streaming: false)', '[text]'),
            ('App/Sources/ChatMarkdownTableView.swift', 'headers: tableData.headers,', 'headers: raw,'),
            ('App/Sources/ChatMarkdownView.swift', 'showCode(text: codeContent,', 'showCode(text: raw,'),
            (rules._PROTOCOL_SOURCE, 'case .reaction:', 'case .think:'),
            (rules._PROTOCOL_TEST, 'AgentReplyTag.allCases', '[.form]'),
        ]:
            path = self.root / rel
            original = path.read_text(encoding='utf-8')
            self.write(rel, original.replace(before, after) + '\n// ' + before)
            self.assertTrue(any(str(rel) in e and '[E37]' in e for e in self.errors()), rel)
            self.write(rel, original)

    def test_e7_translated_readme_and_nested_guides(self):
        for rel in ('README.zh-CN.md', 'App/.agent-guides/chat.md', 'Packages/KulaCore/AGENTS.md'):
            self.write(rel, 'Run scripts/not-present.py and App/Tests/check-localization.py')
        self.write('App/Tests/check-localization.py', '')
        errors = rules.check_doc_script_references(self.root)
        self.assertEqual(len(errors), 3, errors)
        self.assertTrue(all('scripts/not-present.py' in e for e in errors))
        self.write('scripts/not-present.py', '')
        self.assertEqual(rules.check_doc_script_references(self.root), [])

    def test_required_paths_cannot_disappear_silently(self):
        self.assertEqual(rules.check_rule_targets(rules.ROOT), [])
        errors = rules.check_rule_targets(self.root)
        for gate in ('E5', 'E17', 'E28', 'E35', 'E36'):
            self.assertTrue(any('[' + gate + ']' in e for e in errors), gate)

    def test_relocated_components_and_duplicate_basenames(self):
        for rel, snippet, check in [
            ('Packages/KulaCore/Sources/DirectActions/Other/Terminal.swift', 'let p = Process()', rules.check_toolservice_boundary),
            ('App/Sources/Agent/Bubbles.swift', 'struct X: View { var body: some View { Data(contentsOf: url) } }', rules.check_toolservice_boundary),
            ('App/Sources/Settings/Plugins/UI.swift', 'executeTool()', rules.check_plugin_settings_isolation),
            ('App/Sources/Agent/SurfaceWindow.swift', 'NSGlassEffectView()', rules.check_glass_surface_invariants),
            ('App/Sources/Agent/BrandColor.swift', 'Color(red: 0, green: 0, blue: 0)', rules.check_color_token_discipline),
            ('App/Sources/SentMessageCards.swift', 'struct SentHeroImageCard: View { image.shadow(radius: 2) }', rules.check_sent_card_invariants),
            ('App/Sources/HotKeyManager.swift', 'func syncAll() { try HotKey() }', rules.check_shortcut_coordination_invariants),
            ('App/Sources/AgentModel+AttachmentsAndCards.swift', 'NSWorkspace.shared.open(url)', rules.check_wkwebview_preview_security),
            ('App/Sources/Launcher/Controls.swift', 'struct ModelPicker: View { let i = k % xs.count }', rules.check_menu_navigation_and_settings_bindings),
            ('App/Sources/Agent/Row.swift', 'ChatReplyView(active: !model.isRunning)', rules.check_subagent_and_parallel_invariants),
        ]:
            self.write(rel, snippet)
            self.assertTrue(any(rel in e for e in check(self.root)), rel)


class RepoRulesTests(unittest.TestCase):
    def test_voice_permissions_require_app_descriptions_and_every_locale(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            project = root / 'project.yml'
            project.write_text('  Other:\n    info:\n        NSMicrophoneUsageDescription: Other\n'
                               '  Asky:\n    info:\n        NSMicrophoneUsageDescription: ""\n'
                               '        NSSpeechRecognitionUsageDescription: Speech\n'
                               '    entitlements:\n        com.apple.security.device.audio-input: false\n')
            table = root / 'App/Resources/en.lproj/InfoPlist.strings'
            table.parent.mkdir(parents=True)
            table.write_text('"NSMicrophoneUsageDescription" = "Record";\n')
            errors = rules.check_voice_permissions(root)
            self.assertEqual(len(errors), 2 + len(rules.BUNDLED_LANGUAGES) * 2 - 1)
            self.assertTrue(any('en.lproj' in e and 'NSSpeechRecognitionUsageDescription' in e for e in errors))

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
            ps = root / 'App/Sources/Settings/Pages/Extensions/PluginExtensionSettingsView.swift'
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

    def test_e5_validates_multiline_settings_buttons(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / 'App/Sources/Settings/Example.swift'
            source.parent.mkdir(parents=True)
            (root / 'scripts').mkdir()
            (root / 'scripts/mingcute-icons.json').write_text('{"symbols":{"lock":"lock"}}')
            (root / 'App/Sources/MingCute.swift').write_text('    "lock": "MingCute-lock",\n')
            source.write_text('SettingsButton(\n    L10n.text("Open"),\n    systemImage: "missing") {}\n'
                              'SettingsIconButton(systemImage: "lock") {}\n')
            errors = rules.check_launcher_icon_invariants(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("Example.swift:3: unregistered settings MingCute icon 'missing'", errors[0])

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

    def test_e14_back_surfaces_are_scoped(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for file, token in (
                ('LauncherView.swift', '.contentShape(Rectangle())'),
                ('Settings/Chrome/SettingsSubpageNavigation.swift', '.settingsHeaderCircle()'),
                ('Settings/Chrome/SettingsSubpageNavigation.swift', '.nativeGlassBackground(in: Circle()'),
                ('Onboarding/OnboardingWindow.swift', 'OnboardingGlass(shape: Circle())'),
                ('Onboarding/OnboardingWindow.swift', '.nativeGlassBackground(in: shape'),
            ):
                with self.subTest(file=file, token=token):
                    path = root / 'App/Sources' / file
                    path.parent.mkdir(parents=True, exist_ok=True)
                    source = (SCRIPTS_DIR.parent / 'App/Sources' / file).read_text()
                    path.write_text(source)
                    self.assertEqual(rules.check_back_button_surfaces(root), [])
                    path.write_text(source.replace(token, '.background(Color.clear)'))
                    self.assertTrue(rules.check_back_button_surfaces(root))
                    path.unlink()

    def test_e9_press_feedback_is_forbidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/Bad.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text(
                'struct S: ButtonStyle {\n'
                '    func makeBody(configuration: Configuration) -> some View {\n'
                '        configuration.label\n'
                '            .opacity(configuration.isPressed ? 0.8 : 1)\n'
                '            .scaleEffect(configuration.isPressed ? 0.95 : 1)\n'
                '    }\n'
                '}\n'
                'let a = view.buttonStyle(.plain)\n'
                'let b = view.glassPointerFeedback(pressed: true, in: Circle())\n',
                encoding='utf-8',
            )
            errs = rules.check_no_press_feedback(root)
            self.assertEqual(len(errs), 4)

    def test_e9_allows_hover_and_centralized_press_scale(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            good = root / 'App/Sources/Good.swift'
            good.parent.mkdir(parents=True)
            good.write_text(
                '// pressing may only use centralized press-down scale\n'
                'struct SharedStyle: ButtonStyle {\n'
                '    func makeBody(configuration: Configuration) -> some View {\n'
                '        configuration.label.buttonPressScale(configuration.isPressed)\n'
                '    }\n'
                '}\n'
                'let a = view.buttonStyle(.pressless)\n'
                'let b = view.buttonStyle(.pressScale)\n'
                'let c = view.glassHoverFeedback(in: Circle())\n'
                'let d = view.scaleEffect(hovered ? 1.14 : 1)\n',
                encoding='utf-8',
            )
            primitive = root / 'App/Sources/GlassPointerFeedback.swift'
            primitive.write_text(
                'struct PressTrackingButtonStyle: ButtonStyle {\n'
                '    func makeBody(configuration: Configuration) -> some View {\n'
                '        configuration.label.onChange(of: configuration.isPressed) { _, _ in }\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            self.assertEqual(rules.check_no_press_feedback(root), [])

    def test_e9_only_allows_the_shared_settings_action_phase(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, signal in [('Settings/Components/SettingsControls.swift', 'configuration.isPressed'),
                                 ('NativeGlassBackground.swift', 'isHighlighted')]:
                path = root / 'App/Sources' / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(f'SettingsActionPhase(pressed: {signal}, hovered: hovered)')
                self.assertEqual(bool(rules.check_no_press_feedback(root)), signal == 'isHighlighted')
                path.write_text(f'view.opacity({signal} ? 0.5 : 1)')
                self.assertTrue(rules.check_no_press_feedback(root))
                path.unlink()

    def test_e9_rejects_settings_cell_hover(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'App/Sources/Settings/Pages/Example.swift'
            path.parent.mkdir(parents=True)
            for example in [
                'Button { add() } label: { HStack { Text(name); Spacer() }.settingsCardRow() }\n'
                '.buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: false))',
                'Button(action: copy) { HStack { Text(prompt) }.settingsCardRow().contentShape(Rectangle()) }\n'
                '.buttonStyle(.pressless).background(ThemeColor.kInteractionHover.opacity(hovered ? 1 : 0))\n'
                '.onHover { hovered = $0 }',
                'SettingsCardRow { content }.background { if inside { Rectangle().fill(color) } }\n'
                '.onHover { inside = $0 }',
                'row.settingsCardRow().glassHoverFeedback(in: Rectangle())',
                'SettingsCardRow { HStack { title; Spacer() }.background(hovered ? fill : .clear) }',
                'SettingsDialogCard { Button("Add", action: add).buttonStyle(SettingsChoiceRowButtonStyle()) }',
                'func settingsCardRow() -> some View { frame(maxWidth: .infinity).background(hoverFill) }',
                'CustomView().overlay { if hovered { shape.fill(color) } }.settingsCardRow()',
                'SettingsDialogCard { HStack { label; Spacer() }.settingsRowHoverFill(active) }',
                'SettingsForm { Section { SettingsNavigationRow(title) {}.buttonStyle(GlassRowButtonStyle()) } }',
                'struct AuthorLinkRow: View { var body: some View { Button(action: go) { HStack { title; Spacer() } }\n'
                '.buttonStyle(CustomHoverStyle()) } }',
            ]:
                with self.subTest(example=example):
                    path.write_text(example, encoding='utf-8')
                    errors = rules.check_no_press_feedback(root)
                    self.assertEqual(len(errors), 1, errors)
                    self.assertIn('E9 grouped Settings cell', errors[0])

    def test_e9_preserves_menu_sidebar_and_independent_control_hover(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / 'App/Sources/Settings/Components/Example.swift'
            path.parent.mkdir(parents=True)
            path.write_text(
                'SettingsDialogCard { SettingsCardRow { HStack { Text(name); Spacer()\n'
                'Button { add() } label: { Image(symbol).glassHoverFeedback(in: Circle()) }\n'
                '.buttonStyle(.pressScale) } }.onHover { showActions = $0 } }\n'
                'Section { HStack { label; Spacer(); Button(action: go) { HStack { icon; title } }\n'
                '.buttonStyle(SolidActionButtonStyle()) }.contextMenu {\n'
                'Button(action: go) { HStack { title; Spacer() } }.buttonStyle(GlassRowButtonStyle()) } }\n'
                'SettingsCommandRow(title: name) {}.overlay { if hovered { SettingsButton(title) {} } }\n'
                'Button { go() } label: { HStack { title }.settingsCardRow() }.buttonStyle(.pressless)\n'
                'Button(action: select) { HStack { title } }.buttonStyle(SettingsChoiceRowButtonStyle(keyboardHighlighted: true))\n'
                'HStack { sidebarItem }.background(hovered ? highlight : .clear).onHover { hovered = $0 }\n'
                '/* content.settingsCardRow().settingsRowHoverFill(true) */\n'
                'let sample = "content.settingsCardRow().background(hoverFill)"\n',
                encoding='utf-8',
            )
            (root / 'App/Sources/Launcher.swift').write_text(
                'Section { HStack { title }.background(hoverFill) }', encoding='utf-8')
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

    def test_e13_textview_cursor_guard_catches_raw_and_unguarded_subclasses(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad = root / 'App/Sources/BadEditor.swift'
            bad.parent.mkdir(parents=True)
            bad.write_text(
                'let s = NSTextView.scrollableTextView()\n'
                'final class LeakyTextView: NSTextView {\n'
                '    override func cursorUpdate(with event: NSEvent) {\n'
                '        super.cursorUpdate(with: event)\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            errs = rules.check_textview_cursor_guard(root)
            self.assertEqual(len(errs), 3)
            self.assertTrue(any('raw NSTextView' in e for e in errs))
            self.assertTrue(any('cursorUpdate' in e for e in errs))
            self.assertTrue(any('mouseMoved' in e for e in errs))

    def test_e13_textview_cursor_guard_allows_guarded_subclass(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            good = root / 'App/Sources/GoodEditor.swift'
            good.parent.mkdir(parents=True)
            good.write_text(
                'final class SafeTextView: NSTextView {\n'
                '    override func cursorUpdate(with event: NSEvent) {\n'
                '        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }\n'
                '        super.cursorUpdate(with: event)\n'
                '    }\n'
                '    override func mouseMoved(with event: NSEvent) {\n'
                '        guard !ActionArrowCursor.applyIfCovered(event, in: window) else { return }\n'
                '        super.mouseMoved(with: event)\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            self.assertEqual(rules.check_textview_cursor_guard(root), [])

    def test_e14_liquid_glass_morphing_and_nonkey_panel_invariants(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            menu = root / 'App/Sources/BadMenu.swift'
            menu.parent.mkdir(parents=True)
            menu.write_text(
                'let a = view.glassEffectTransition(.matchedGeometry)\n'
                'let b = view.glassEffectID("id", in: ns)\n'
                'view.interactiveGlassSurface(in: Circle(), followsLiquidGlassSetting: true)\n'
                'let glass = SurfaceCompatibility.state.liquidGlassEnabled\n'
                'final class FloatingPanel: SurfacePanel {\n'
                '    override var canBecomeKey: Bool { false }\n'
                '}\n',
                encoding='utf-8',
            )
            errs = rules.check_liquid_glass_morphing_invariants(root)
            self.assertEqual(len(errs), 5)
            self.assertTrue(any('GlassScope' in e for e in errs))
            self.assertTrue(any('backdrop preference' in e for e in errs))
            self.assertTrue(any('.matchedGeometry' in e for e in errs))
            self.assertTrue(any('.glassEffectID' in e for e in errs))
            self.assertTrue(any('FloatingPanel' in e for e in errs))

    def test_e15_sent_card_invariants_rejects_shadow_hover_lift_and_recolor(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cards = root / 'App/Sources/ComposerCardViews.swift'
            cards.parent.mkdir(parents=True)
            cards.write_text(
                'private struct SentDogEarNoteCard: View {\n'
                '    @State var hovering = false\n'
                '    var body: some View {\n'
                '        Color.clear\n'
                '            .shadow(radius: 4)\n'
                '            .offset(y: hovering ? -1.5 : 0)\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            link = root / 'App/Sources/ChatLinkCard.swift'
            link.write_text(
                'struct ChatLinkCard: View {\n'
                '    var body: some View {\n'
                '        Color.clear.glassHoverFeedback(in: shape)\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            errs = rules.check_sent_card_invariants(root)
            self.assertEqual(len(errs), 3)

    def test_e16_all_more_menus_require_launcher_action_icon_view(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cases = [
                (
                    root / 'App/Sources/LauncherActions.swift',
                    'struct LauncherActionsMenu: View {\n'
                    '    var body: some View {\n'
                    '        HStack { ICON\n            Text(action.localizedTitle) }\n'
                    '    }\n'
                    '}\n',
                ),
                (
                    root / 'App/Sources/ClipboardWindow.swift',
                    'struct ClipboardActionsMenu: View {\n'
                    '    var body: some View {\n'
                    '        HStack { ICON\n            Text("Copy") }\n'
                    '    }\n'
                    '}\n',
                ),
                (
                    root / 'App/Sources/ContentPreviewWindow.swift',
                    'struct PreviewActionBar: View {\n'
                    '    private var menu: some View {\n'
                    '        HStack(spacing: 8) {\n'
                    '            ICON\n'
                    '            Text("Copy")\n'
                    '        }\n'
                    '    }\n'
                    '}\n',
                ),
            ]
            for path, template in cases:
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(
                    template.replace('ICON', 'LauncherActionIconView(icon: .mingCute("copy"), size: 18)'),
                    encoding='utf-8',
                )
            self.assertEqual(len(rules.check_more_actions_menu_invariants(root)), 0)

            for path, template in cases:
                path.write_text(template.replace('ICON', ''), encoding='utf-8')
            errs = rules.check_more_actions_menu_invariants(root)
            self.assertEqual(len(errs), 3)
            self.assertTrue(all('[E16]' in err for err in errs))

    def test_e16_footer_styles_and_shared_menu_row(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sources = root / 'App/Sources'
            (sources / 'Launcher').mkdir(parents=True)
            form = sources / 'Launcher/LauncherForm.swift'
            actions = sources / 'LauncherActions.swift'
            form.write_text('struct LauncherFormLayout<Content: View>: View {'
                            ' LauncherActionLabel(title: "取消", shortcut: "Esc", actionIcon: .mingCute("xmark")) }')
            actions.write_text('struct MoreActionRowLabel: View { HStack { Text(title) } }\n'
                               'actionButton(primary, style: .leading(primary.actionIcon))\n'
                               'switch model.secondaryActionPresentation { case .direct(let action):\n'
                               ' actionButton(action, style: .leading(action.actionIcon)) }')
            self.assertEqual(len(rules.check_more_actions_menu_invariants(root)), 3)
            form.write_text('struct LauncherFormLayout<Content: View>: View {'
                            ' LauncherActionLabel(title: "取消", shortcut: "Esc") }')
            actions.write_text(actions.read_text().replace('Text(title)', 'LauncherActionIconView(icon: icon, size: 18)')
                               .replace('.leading(action.actionIcon)', '.textOnly'))
            self.assertEqual(rules.check_more_actions_menu_invariants(root), [])

    def test_e17_shortcut_coordination_catches_unhandled_case_and_unchecked_sync(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            coord = root / 'App/Sources/Settings/Architecture/ShortcutCoordinator.swift'
            coord.parent.mkdir(parents=True)
            coord.write_text(
                'enum ShortcutBindingID: Hashable {\n'
                '    case global(GlobalHotKeySlot)\n'
                '    case orphanFeature(String)\n'
                '}\n'
                'struct ShortcutCoordinator {\n'
                '    private nonisolated static func conflict(in preferences: SettingsPreferences, for target: ShortcutBindingID, candidate: LauncherActionShortcut) -> String? {\n'
                '        if case .global(let current) = target { return nil }\n'
                '        return nil\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            app = root / 'App/Sources/AskyApp.swift'
            app.write_text(
                'final class AppDelegate {\n'
                '    private func syncPluginHotKeys() {\n'
                '        _ = try HotKey(keyCode: 1, modifiers: 2) {}\n'
                '    }\n'
                '}\n',
                encoding='utf-8',
            )
            ext = root / 'App/Sources/Settings/Pages/Extensions/WindowManagementSettingsView.swift'
            ext.parent.mkdir(parents=True)
            ext.write_text('let b = SettingsIconButton(systemImage: "xmark") {}\n', encoding='utf-8')
            errs = rules.check_shortcut_coordination_invariants(root)
            self.assertEqual(len(errs), 3)
            self.assertTrue(any('orphanFeature' in e for e in errs))
            self.assertTrue(any('syncPluginHotKeys' in e for e in errs))
            self.assertTrue(any('SettingsIconButton' in e for e in errs))

    def test_e18_window_and_dialog_invariants(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sw = root / 'App/Sources/Settings/Chrome/SettingsWindow.swift'
            sw.parent.mkdir(parents=True)
            valid = (
                'window.isOpaque = false\nwindow.backgroundColor = .clear\n'
                'WindowSurface.clipFrame(frameView, radius: LauncherLayout.shellCornerRadius, circular: true)\n'
                'class SettingsDetailBackgroundView: NSView {\n'
                '    layer?.isOpaque = true\n    layer?.backgroundColor = color\n}\n'
                'class SettingsSplitView: NSSplitView {\n'
                '    override var dividerColor: NSColor { color }\n}\n'
                'let s = SettingsSplitView()\n'
            )
            sw.write_text(valid, encoding='utf-8')
            self.assertEqual(rules.check_window_and_dialog_invariants(root), [])
            for broken in (valid.replace('.clear', '.white'), valid.replace('isOpaque = true', 'isOpaque = false'),
                           valid.replace('override var dividerColor', 'var otherColor'),
                           valid.replace('LauncherLayout.shellCornerRadius', '12'),
                           valid.replace('WindowSurface.clipFrame', 'clipContent'),
                           valid + 'view.layer?.cornerRadius = LauncherLayout.shellCornerRadius'):
                sw.write_text(broken, encoding='utf-8')
                self.assertEqual(len(rules.check_window_and_dialog_invariants(root)), 1)
            sw.write_text(valid.replace('window.isOpaque = false', 'window.isOpaque = true'), encoding='utf-8')
            dm = root / 'App/Sources/AppDialogModifier.swift'
            dm.write_text('isPresented = false\nonResponse(0)\n', encoding='utf-8')
            sb = root / 'App/Sources/Settings/Chrome/SettingsSidebar.swift'
            sb.write_text('let v = SettingsTile(tab: tab)\n', encoding='utf-8')
            app = root / 'App/Sources/AskyApp.swift'
            app.write_text('let item = menu.addItem(withTitle: "Settings", action: nil, keyEquivalent: ",")\n', encoding='utf-8')
            errs = rules.check_window_and_dialog_invariants(root)
            self.assertEqual(len(errs), 4)

    def test_e19_concurrency_and_plist_safety(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ek = root / 'Packages/KulaCore/Sources/Adapters/EventKitTools.swift'
            ek.parent.mkdir(parents=True)
            ek.write_text('ek.store.fetchReminders(matching: pred) { rs in _ = rs }\n', encoding='utf-8')
            (root / 'project.yml').write_text('name: Asky\n', encoding='utf-8')
            errs = rules.check_concurrency_and_plist_safety(root)
            self.assertEqual(len(errs), 3)
            self.assertTrue(any('@Sendable' in e for e in errs))
            self.assertTrue(any('NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac' in e for e in errs))
            self.assertTrue(any('NSBluetoothAlwaysUsageDescription' in e for e in errs))

    def test_e20_unlocalized_errors_and_core_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # Copy helper module into temp root so E20 exercises real unlocalized_error_literals
            helper_dst = root / 'App/Tests/swift_source_strings.py'
            helper_dst.parent.mkdir(parents=True)
            helper_dst.write_text((SCRIPTS_DIR.parent / 'App/Tests/swift_source_strings.py').read_text(encoding='utf-8'), encoding='utf-8')
            core_strings = root / 'Packages/KulaCore/Sources/Contracts/Resources/zh-Hans.lproj/Core.strings'
            core_strings.parent.mkdir(parents=True)
            core_strings.write_text('"已知键" = "Known";\n', encoding='utf-8')
            swift = root / 'Packages/KulaCore/Sources/ToolService/Sample.swift'
            swift.parent.mkdir(parents=True)
            swift.write_text(
                'let a = ToolError(.adapterFailure, "未本地化的中文错误")\n'
                'let b = CoreLocalization.text("不存在的核心键")\n'
                'let c = CoreLocalization.text("已知键")\n',
                encoding='utf-8',
            )
            errs = rules.check_unlocalized_errors_and_core_keys(root)
            self.assertEqual(len(errs), 2)
            self.assertTrue(any('未本地化的中文错误' in e for e in errs))
            self.assertTrue(any('不存在的核心键' in e for e in errs))


class SwiftSafetyTests(unittest.TestCase):
    def check(self, swift, path='App/Sources/Sample.swift'):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / path
            target.parent.mkdir(parents=True)
            target.write_text(swift, encoding='utf-8')
            return rules.check_swift_safety(root)

    def test_e21_checks_each_override_separately(self):
        errors = self.check('''
            final class Editor: NSTextView {
                override func didChangeText() { guard !hasMarkedText() else { return } }
                override func keyDown(with e: NSEvent) {
                    // if composing { return }
                    print("if hasMarkedText()")
                    submit()
                }
            }
            class Second: AppKit.NSTextView {
                override func didChangeText() { /* guard !composing */ update() }
                override func keyDown(with e: NSEvent) { if self.composing { return } }
            }
        ''')
        self.assertEqual(len(errors), 2)
        self.assertIn('[E21] Editor.keyDown', errors[0])
        self.assertIn('[E21] Second.didChangeText', errors[1])

    def test_e21_readonly_and_unrelated_types(self):
        self.assertEqual(self.check('''
            class Preview: NSTextView {
                init() { self.isEditable = false }
                override func keyDown(with event: NSEvent) { copy() }
            }
            class Window: NSWindow { override func keyDown(with event: NSEvent) {} }
            class Input: NSTextView { override func draw(_ rect: NSRect) {} }
        '''), [])
        self.assertEqual(self.check('class Editor: NSTextView { override func didChangeText() {} }',
                                    'Packages/KulaCore/Sources/Test.swift'), [])

    def test_e21_notepad_delegation_needs_a_real_guard(self):
        self.assertEqual(len(self.check('''
            class NotepadTextView: NSTextView {
                override func didChangeText() {
                    super.didChangeText()
                    applyTypographyToStorage()
                }
                func applyTypographyToStorage() { markdown.render(in: self) }
            }
        ''', 'App/Sources/Notepad/NotepadEditorView.swift')), 1)

    def test_e22_both_positions_and_string_inference(self):
        errors = self.check('''
            func select(_ label: String) {
                let emoji = "👨‍👩‍👧"
                let range = NSRange(location: label.count,
                                    length: emoji.count)
                let other = NSRange(location: 0, length: text.count)
            }
        ''', 'Packages/KulaCore/Sources/Feature.swift')
        self.assertEqual(len(errors), 3)
        for error, name in zip(errors, ['label', 'emoji', 'text']):
            self.assertIn('[E22]', error)
            self.assertIn(name + '.utf16.count', error)

    def test_e22_permits_utf16_nsstring_collections_and_comments(self):
        self.assertEqual(self.check('''
            let text: [String] = []
            let label: String = "abc"
            NSRange(location: text.count, length: label.utf16.count)
            NSRange(location: items.count, length: (label as NSString).length)
            NSRange(label.startIndex..., in: label)
            // NSRange(location: label.count, length: 0)
            let sample = "NSRange(location: label.count, length: 0)"
        '''), [])

    def test_e24_rejects_native_scroll_views_even_when_the_indicator_is_hidden(self):
        errors = self.check('''ScrollView(.vertical, showsIndicators: actions.count > maxVisibleRows) { rows }
            SwiftUI.ScrollView { rows }.scrollIndicators(.never)
            ScrollView.init(.horizontal, showsIndicators: false) { tiles }
            List(items) { item in row(item) }
            AskyScrollView { content }.scrollIndicators(.visible)
        ''')
        self.assertEqual(len(errors), 5)
        for line, error in enumerate(errors, 1):
            self.assertIn(f'Sample.swift:{line}: [E24]', error)
            self.assertIn('AskyScrollView', error)

    def test_e24_checks_each_scroll_view_and_its_own_modifiers(self):
        errors = self.check('''ScrollView {
                ScrollView { rows.background(ScrollIndicatorProbe(target: target)) }
                    .settingsScrollIndicator(target: target)
            }
            ScrollView { rows.background(ScrollIndicatorProbe(target: target)) }
                .scrollIndicators(.never)
                .overlayPreferenceValue(Key.self) { _ in FadingScrollIndicator(offset: y) }
            ScrollView { other }.overlay { content.scrollIndicators(.never) }
        ''')
        self.assertEqual(len(errors), 2)
        self.assertIn('Sample.swift:1: [E24]', errors[0])
        self.assertIn('Sample.swift:8: [E24]', errors[1])

    def test_e24_allows_shared_scroll_views_and_ignores_noncode(self):
        self.assertEqual(self.check('''
            ScrollViewReader { proxy in AskyScrollView(.horizontal) { rows } }
            SettingsScrollView { content }
            LauncherScrollView { content }
            // ScrollView { rows }
            /* List { rows } */
            let example = "ScrollView { rows }.scrollIndicators(.visible)"
            ScrollView(.horizontal) {
                rows.background(ScrollIndicatorProbe(target: t))
            }.scrollIndicators(.never).overlay { FadingScrollIndicator(offset: x) }
        '''), [])
        self.assertEqual(self.check('ScrollView { rows }', 'Packages/KulaCore/Sources/Feature.swift'), [])

    def test_e25_rejects_hover_driven_scrolling_across_row_builders(self):
        for modifier in ['onHover', 'onContinuousHover(coordinateSpace: .local)']:
            errors = self.check('''struct Picker: View {
                var body: some View {
                    results.onChange(of: model.index, initial: true) { _, index in
                        if index == 0 { proxy.scrollTo(top) } else { proxy.scrollTo(index) }
                    }
                }
                func row() -> some View {
                    label.MODIFIER { inside in if inside { model.index = index } }
                }
            }'''.replace('MODIFIER', modifier))
            self.assertEqual(len(errors), 1)
            self.assertIn('Sample.swift:3: [E25]', errors[0])

    def test_e25_allows_independent_navigation_and_hover(self):
        self.assertEqual(self.check('''
            struct Menu: View {
                var body: some View {
                    rows.onHover { if $0 { model.index = index; model.keyboard = nil } }
                        .onChange(of: model.index) { updateHighlight() }
                        .onChange(of: model.keyboard) { if let id = $1 { proxy.scrollTo(id) } }
                        .onChange(of: model.revision) { proxy.scrollTo(model.index) }
                }
            }
            struct Other: View {
                var body: some View { rows.onChange(of: model.index) { proxy.scrollTo($1) } }
            }
        '''), [])

    def test_e23_checks_each_channel_before_wait(self):
        errors = self.check('''
            func run() {
                let p = Process(), out = Pipe(), err = Pipe()
                p.standardOutput = out; p.standardError = err
                try p.run()
                _ = try out.fileHandleForReading.readToEnd()
                // err.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                _ = err.fileHandleForReading.readDataToEndOfFile()
            }
            func second() {
                let p = Process()
                p.standardOutput = Pipe()
                p.waitUntilExit()
            }
        ''', 'MCPBridge/Sources/Runner.swift')
        self.assertEqual(len(errors), 2)
        self.assertIn('[E23] drain standardError', errors[0])
        self.assertIn('[E23] drain standardOutput', errors[1])

    def test_e23_allows_drained_redirected_and_unrelated_processes(self):
        self.assertEqual(self.check('''
            func run() {
                let p = Process(), out = Pipe(), err = Pipe()
                p.standardOutput = out; p.standardError = err
                err.fileHandleForReading.readabilityHandler = { handle in consume(handle.availableData) }
                let reader = out.fileHandleForReading
                _ = reader.readDataToEndOfFile()
                p.waitUntilExit()
            }
            func launch() {
                let p = Process(), out = Pipe()
                p.standardOutput = out
                another.waitUntilExit()
            }
            func unrelated() {
                let p = Process()
                p.standardError = FileHandle.nullDevice
                p.waitUntilExit()
            }
        '''), [])

    def test_e26_rejects_missing_window_surface_background_per_call_site(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / 'App/Sources'
            app.mkdir(parents=True)
            (app / 'SurfaceWindow.swift').write_text(
                (Path(__file__).resolve().parent.parent / 'App/Sources/SurfaceWindow.swift').read_text(encoding='utf-8'),
                encoding='utf-8',
            )
            (app / 'Overlay.swift').write_text('''
                import SwiftUI
                struct ReusableToolbar: View {
                    var body: some View { Text("Toolbar") }
                }
                struct BadMenu: View {
                    var body: some View { Text("Menu") }
                }
                final class Controller {
                    func showGood(panel: SurfacePanel) {
                        let view = ReusableToolbar().windowSurfaceBackground(in: Capsule())
                        panel.setSurface(view, size: .zero, cornerRadius: 20, glass: true)
                    }
                    func showMissing(panel: SurfacePanel) {
                        let view = ReusableToolbar()
                        panel.setSurface(view, size: .zero, cornerRadius: 20, glass: true)
                    }
                    func showGlassWindow(panel: NSPanel) {
                        let host = NSHostingView(rootView: BadMenu())
                        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: 16)
                    }
                    func showOpaque(panel: SurfacePanel) {
                        panel.setSurface(ReusableToolbar(), size: .zero, cornerRadius: 12, glass: false)
                    }
                }
            ''', encoding='utf-8')
            errors = rules.check_glass_surface_fallback_invariants(root)
            self.assertEqual(len(errors), 2, errors)
            self.assertTrue(any('Overlay.swift:' in e and 'setSurface' in e for e in errors), errors)
            self.assertTrue(any('Overlay.swift:' in e and 'WindowSurface.glassContentView' in e for e in errors), errors)

    def test_e26_tracks_toast_background_through_custom_host(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / 'App/Sources'
            app.mkdir(parents=True)
            source = SCRIPTS_DIR.parent / 'App/Sources'
            for name in ('SurfaceWindow.swift', 'ClipboardStatusToast.swift'):
                (app / name).write_text((source / name).read_text(encoding='utf-8'), encoding='utf-8')
            toast = app / 'DSFeedback.swift'
            toast.write_text((source / 'DesignSystem/Components/DSFeedback.swift').read_text(encoding='utf-8'))
            self.assertEqual(rules.check_glass_surface_fallback_invariants(root), [])
            toast.write_text(toast.read_text(encoding='utf-8').replace('.windowSurfaceBackground(', '.background('),
                             encoding='utf-8')
            errors = rules.check_glass_surface_fallback_invariants(root)
            self.assertTrue(any('ClipboardStatusToast.swift:' in e and 'setSurface' in e for e in errors), errors)

    def test_e26_accepts_paired_view_structs_and_rejects_empty_legacy_container(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / 'App/Sources'
            app.mkdir(parents=True)
            (app / 'SurfaceWindow.swift').write_text('''
                final class LegacySurfaceContainerView: NSView {
                    private(set) weak var hostedContent: NSView?
                    var extraOverlaySubviews: [NSView] { subviews.filter { $0 !== hostedContent } }
                }
            ''', encoding='utf-8')
            (app / 'GoodChrome.swift').write_text('''
                import SwiftUI
                struct Chrome<Content: View>: View {
                    let content: Content
                    var body: some View { content.windowSurfaceBackground(in: RoundedRectangle(cornerRadius: 16)) }
                }
                final class Host {
                    func install(window: NSWindow) {
                        let host = NSHostingView(rootView: Chrome(content: Text("ok")))
                        window.contentView = WindowSurface.glassContentView(host, cornerRadius: 16)
                    }
                }
            ''', encoding='utf-8')
            errors = rules.check_glass_surface_fallback_invariants(root)
            self.assertTrue(any('LegacySurfaceContainerView' in e for e in errors), errors)
            self.assertFalse(any('GoodChrome.swift' in e for e in errors), errors)


class RuntimeSafetyTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def swift(self, code, path='App/Sources/Example.swift'):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(code, encoding='utf-8')

    def assertLines(self, check, rule, lines):
        errors = check(self.root)
        self.assertEqual([e.split(': ')[0] for e in errors],
                         [f'App/Sources/Example.swift:{line}' for line in lines], errors)
        self.assertTrue(all(f': [{rule}] ' in e for e in errors), errors)

    def test_e27_tracks_nested_executor_boundaries_and_exact_lines(self):
        self.swift('''func run() async throws {
            DispatchQueue.global(qos: .utility).async {
                p.waitUntilExit()
                Task { if ready { try input.readToEnd() } }
            }
            defer { p.waitUntilExit() }
            try await blockingWork { try input.readToEnd() }
            Task.detached(priority: .utility) { input.readDataToEndOfFile() }
            Task(operation: { p.waitUntilExit() })
            Task<Void, Never>(priority: .low) { p.waitUntilExit() }
        }
        actor Worker { func read() { try? input.readToEnd() } }
        ''')
        self.assertLines(rules.check_cooperative_pool_blocking, 'E27', [4, 6, 8, 9, 10, 12])

    def test_e27_skips_default_closures_before_async_signature(self):
        self.swift('''func run(cb: () -> Void = {}) async { p.waitUntilExit() }
            func load<T: Sendable>(_ value: T, cb: () -> Void = { done() })
                async throws -> Data? { try input.readToEnd() }
            func worker(cb: () async -> Void = {}) { p.waitUntilExit() }
        ''')
        self.assertLines(rules.check_cooperative_pool_blocking, 'E27', [1, 3])

    def test_e27_allows_blocking_workers_and_ignores_noncode(self):
        self.swift('''func worker(callback: () async -> Void) { p.waitUntilExit() }
            func run() async {
                // p.waitUntilExit()
                let sample = "input.readToEnd()"
                Task { queue.async { p.waitUntilExit() } }
                Task.detached { queue.sync(execute: { try? input.readToEnd() }) }
                await blockingWork { if ready { try? input.readToEnd() } }
                /* } p.waitUntilExit() */
            }
        ''')
        self.assertEqual(rules.check_cooperative_pool_blocking(self.root), [])

    def test_e27_e29_source_roots_and_test_exclusion(self):
        for folder in ['App/Sources', 'Packages/KulaCore/Sources', 'MCPBridge/Sources', 'App/Tests']:
            self.swift('Task { p.waitUntilExit() }; Darwin.kill(pid, SIGKILL)', f'{folder}/ProcessSupport.swift')
        e27_errors = rules.check_cooperative_pool_blocking(self.root)
        self.assertEqual(len(e27_errors), 3, e27_errors)
        self.assertFalse(any('Tests/' in e for e in e27_errors))
        e29_errors = rules.check_subprocess_tree_termination(self.root)
        # 3 files x (raw kill + non-allowlisted waitUntilExit) = 6 errors; Tests/ excluded.
        self.assertEqual(len(e29_errors), 6, e29_errors)
        self.assertFalse(any('Tests/' in e for e in e29_errors))

    def test_e28_checks_both_entry_points_and_each_nested_file_url(self):
        self.swift('''let view = WKWebView()
            // config.allowsContentJavaScript = false
            let text = "config.userContentController.add(rules)"
            view.loadFileURL(file, allowingReadAccessTo: file)
            view.loadFileURL(resolve(file),
                allowingReadAccessTo: resolve(file).deletingLastPathComponent())
            view.loadFileURL(resolved, allowingReadAccessTo: parent)
        ''')
        self.assertLines(rules.check_wkwebview_preview_security, 'E28', [1, 1, 5, 7])
        self.swift('''config.defaultWebpagePreferences.allowsContentJavaScript = false
            view.loadFileURL(file, allowingReadAccessTo: file)''')
        self.assertLines(rules.check_wkwebview_preview_security, 'E28', [2])
        self.swift('''config.userContentController.add(rules)
            let view = WKWebView(frame: .zero, configuration: config)''')
        self.assertLines(rules.check_wkwebview_preview_security, 'E28', [2])

    def test_e28_accepts_local_and_shared_policy_only_when_used(self):
        policy = '''enum HTMLPreviewPolicy {
            static func apply(_ config: WKWebViewConfiguration, rules: WKContentRuleList) {
                config.defaultWebpagePreferences.allowsContentJavaScript = false
                config.userContentController.add(rules)
            }
        }'''
        self.swift(policy, 'App/Sources/Policy.swift')
        preview = '''let view = WKWebView(frame: .zero, configuration: config)
            view.loadFileURL(resolved, allowingReadAccessTo: resolved)'''
        self.swift(preview)
        self.assertLines(rules.check_wkwebview_preview_security, 'E28', [1, 1])
        self.swift('HTMLPreviewPolicy.apply(config, rules: rules)\n' + preview)
        self.assertEqual(rules.check_wkwebview_preview_security(self.root), [])
        self.swift(policy + preview)
        self.assertEqual(rules.check_wkwebview_preview_security(self.root), [])

    def test_e28_rejects_message_handlers_and_incomplete_blockers(self):
        source = '''let view = WKWebView(frame: .zero, configuration: config)
            config.defaultWebpagePreferences.allowsContentJavaScript = false
            let source = #"""
            [{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}}]
            """#
            let rules = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: source)
            config.userContentController.add(self, name: "handler")
            view.loadFileURL(file, allowingReadAccessTo: file)
        '''
        self.swift(source)
        self.assertLines(rules.check_wkwebview_preview_security, 'E28', [3, 1])
        self.swift(source.replace('^https?:', '.*').replace('self, name: "handler"', 'rules'))
        self.assertEqual(rules.check_wkwebview_preview_security(self.root), [])

    def test_e29_exact_module_paths_and_raw_signals(self):
        for path in ('DirectActions/ProcessSupport.swift', 'DirectActions/Terminal.swift', 'ToolService/PluginProcess.swift'):
            self.swift('kill(pid, SIGKILL)', f'Packages/KulaCore/Sources/{path}')
        self.swift('''PluginProcessTree.terminate(process)
            killpg(group, SIGTERM)
            // kill(pid, 0)
            let sample = "Darwin.kill(pid, SIGKILL)"
            func kill() {}
            kill(pid, SIGTERM)
            Darwin.kill(pid, SIGKILL)
            skill(pid)
            worker.kill()
            self.kill(pid)
            worker . kill(pid)
            Glibc.kill(pid, SIGTERM)
            Foundation.kill(pid, SIGTERM)
            C.kill(pid, SIGTERM)
            libc . kill (pid, SIGTERM)''')
        self.assertLines(rules.check_subprocess_tree_termination, 'E29', [6, 7, 12, 13, 14, 15])

    def test_e30_display_link_and_file_panels_allow_alerts(self):
        self.swift('''window.displayLink(target: proxy, selector: tick)
            panel.displayLink(
                target: self, selector: tick)
            let picker = NSOpenPanel()
            picker.runModal()
            NSSavePanel().runModal()
            func open(_ dialog: NSOpenPanel) { dialog.runModal() }
            picker.beginSheetModal(for: window) { _ in }
            picker.begin { _ in }
            let alert = NSAlert()
            alert.runModal()
            // picker.runModal()
            let sample = "window.displayLink(target: self)"
        ''')
        self.assertLines(rules.check_ui_lifecycle_and_io_hazards, 'E30', [2, 5, 6, 7])

    def test_e30_view_body_checks_io_only_inside_views(self):
        self.swift('''struct Row: SwiftUI.View {
            var body: some SwiftUI.View {
                if FileManager.default.fileExists(atPath: path) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                }
                let url = NSWorkspace.shared.urlForApplication(toOpen: link)
                Task.detached { FileManager.default.fileExists(atPath: path) }
                DispatchQueue.global().async { NSWorkspace.shared.icon(forFile: path) }
                Task { @MainActor in NSWorkspace.shared.icon(forFile: path) }
            }
            func worker() { FileManager.default.fileExists(atPath: path) }
        }
        struct Model { var body: some View { NSWorkspace.shared.icon(forFile: path) } }
        ''')
        self.assertLines(rules.check_ui_lifecycle_and_io_hazards, 'E30', [3, 4, 6, 9])

    def test_e30_requires_unconditional_click_through_on_the_same_overlay(self):
        self.swift('''func open() {
            passive.level = .screenSaver
            passive.ignoresMouseEvents = true
            overlay.level = .screenSaver
            if testing { overlay.ignoresMouseEvents = true }
            level = .screenSaver
            ignoresMouseEvents = false
            // NSApplication.didResignActiveNotification
            other.level = .screenSaver
            other.ignoresMouseEvents = true
            if interactive { other.ignoresMouseEvents = false }
        }''')
        self.assertLines(rules.check_ui_lifecycle_and_io_hazards, 'E30', [4, 6, 9])
        self.swift('''panel.level = .screenSaver
            center.addObserver(forName: NSApplication.didResignActiveNotification,
                               object: nil, queue: .main) { _ in cancel() }''')
        self.assertLines(rules.check_ui_lifecycle_and_io_hazards, 'E30', [1])
        self.swift('''panel.level = .screenSaver
            center.addObserver(forName: NSApplication.didResignActiveNotification,
                               object: nil, queue: .main) { _ in cancel() }
            workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                  object: nil, queue: .main) { _ in cancel() }''')
        self.assertEqual(rules.check_ui_lifecycle_and_io_hazards(self.root), [])

    def test_e1_direct_actions_process_and_view_data_io(self):
        self.swift('let p = Process()', 'Packages/KulaCore/Sources/DirectActions/Terminal.swift')
        self.swift('let p = Process()', 'Packages/KulaCore/Sources/DirectActions/AdHocAction.swift')
        self.swift('let data = try Data(contentsOf: url)', 'App/Sources/Settings/BackupSettingsView.swift')
        self.swift('let data = try Data(contentsOf: url)', 'App/Sources/ConfigurationBackup.swift')
        errors = rules.check_toolservice_boundary(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(any('AdHocAction.swift:1:' in e for e in errors))
        self.assertTrue(any('BackupSettingsView.swift:1:' in e for e in errors))

    def test_e10_narrowed_block_allowlist_for_surface_and_share_card(self):
        self.swift('''enum SolidWindowPalette {
            static let ok = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
        }
        struct StraySurfaceHelper {
            let bad = Color(.sRGB, red: 0.5, green: 0.5, blue: 0.5, opacity: 1)
        }''', 'App/Sources/SurfaceWindow.swift')
        self.swift('''final class ShareCardBackdropCache {
            let ok = NSColor(calibratedRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        }
        struct StrayShareWidget {
            let bad = Color(red: 0.2, green: 0.3, blue: 0.4)
        }''', 'App/Sources/ChatShareCard.swift')
        errors = rules.check_color_token_discipline(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(any('SurfaceWindow.swift:5:' in e for e in errors))
        self.assertTrue(any('ChatShareCard.swift:5:' in e for e in errors))

    def test_e27_blocks_objc_filehandle_and_async_getaddrinfo(self):
        self.swift('''func syncResolve() {
            var res: UnsafeMutablePointer<addrinfo>?
            _ = getaddrinfo("example.com", nil, nil, &res)
        }
        func asyncResolve() async {
            var res: UnsafeMutablePointer<addrinfo>?
            _ = getaddrinfo("example.com", nil, nil, &res)
        }
        func readPipe(_ handle: FileHandle) {
            _ = handle.availableData
            _ = handle.readDataToEndOfFile()
        }''')
        self.assertLines(rules.check_cooperative_pool_blocking, 'E27', [7, 10, 11])

    def test_e28_blocks_unguarded_generated_file_open(self):
        self.swift('''enum GeneratedFileService {
            static func openWithDefaultApp(_ url: URL) -> Bool {
                return NSWorkspace.shared.open(url)
            }
        }''', 'Packages/KulaCore/Sources/ToolService/GeneratedFileService.swift')
        self.swift('''func open() { _ = NSWorkspace.shared.open(url) }''', 'App/Sources/ContentPreviewWindow.swift')
        errors = rules.check_wkwebview_preview_security(self.root)
        self.assertEqual(len(errors), 3, errors)

        self.swift('''enum GeneratedFileService {
            static let blocked = ["terminal", "command", "workflow", "app", "webloc"]
            static func isDangerousToAutoOpen(_ url: URL) -> Bool { blocked.contains(url.pathExtension) }
            static func openWithDefaultApp(_ url: URL) -> Bool {
                guard !isDangerousToAutoOpen(url) else { return false }
                return NSWorkspace.shared.open(url)
            }
        }''', 'Packages/KulaCore/Sources/ToolService/GeneratedFileService.swift')
        self.swift('''func open() { _ = GeneratedFileService.openWithDefaultApp(url) }''', 'App/Sources/ContentPreviewWindow.swift')
        self.assertEqual(rules.check_wkwebview_preview_security(self.root), [])

    def test_e29_blocks_terminate_cancel_and_unlisted_wait_until_exit(self):
        self.swift('''final class AppDelegate {
            func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
                return .terminateCancel
            }
        }''', 'App/Sources/AskyApp.swift')
        self.swift('func run(_ p: Process) { p.waitUntilExit() }', 'Packages/KulaCore/Sources/ToolService/AdHocRunner.swift')
        self.swift('func run(_ p: Process) { p.waitUntilExit() }', 'Packages/KulaCore/Sources/ToolService/SystemActionSupport.swift')
        errors = rules.check_subprocess_tree_termination(self.root)
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(any('AskyApp.swift:' in e for e in errors))
        self.assertTrue(any('AdHocRunner.swift:1:' in e for e in errors))

    def test_e31_requires_minimum_interval_and_paused_on_timeline_animation(self):
        self.swift('''struct Demo: View {
            var body: some View {
                TimelineView(.animation) { _ in EmptyView() }
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { _ in EmptyView() }
                TimelineView(.animation(paused: !active)) { _ in EmptyView() }
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !active)) { _ in EmptyView() }
            }
        }''')
        self.assertLines(rules.check_animation_timeline_discipline, 'E31', [3, 4, 5])

    def test_e32_blocks_menu_modulo_wrap_and_settings_textfield_direct_binding(self):
        self.swift('''func move(_ delta: Int) {
            selected = items[(index + delta + items.count) % items.count]
        }''', 'App/Sources/SampleMenu.swift')
        self.swift('''func move(_ delta: Int) {
            selected = MenuSelectionNavigation.clampedElement(in: items, current: selected, delta: delta)
        }''', 'App/Sources/CleanPicker.swift')
        self.swift('''struct Page: View {
            var body: some View {
                SettingsTextField("Name", text: $app.settings.userName)
                TextField("Alias", text: $app.settings.alias)
                SettingsTextField("Safe", text: $draftName)
            }
        }''', 'App/Sources/Settings/SamplePageView.swift')
        errors = rules.check_menu_navigation_and_settings_bindings(self.root)
        self.assertEqual(len(errors), 3, errors)
        self.assertTrue(any('SampleMenu.swift:2:' in e for e in errors))
        self.assertTrue(any('SamplePageView.swift:3:' in e for e in errors))
        self.assertTrue(any('SamplePageView.swift:4:' in e for e in errors))

    def test_e33_blocks_strong_timer_leaking_dlopen_and_missing_memory_purges(self):
        self.swift('''final class Widget {
            func start() {
                _ = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
                _ = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
                _ = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            }
        }''', 'App/Sources/Widget.swift')
        self.swift('''enum BadBridge {
            static var handle: UnsafeMutableRawPointer? { dlopen("/usr/lib/libfoo.dylib", RTLD_LAZY) }
        }
        enum GoodBridge {
            static let handle = dlopen("/usr/lib/libfoo.dylib", RTLD_LAZY)
            static func scoped() {
                guard let h = dlopen("/usr/lib/libfoo.dylib", RTLD_LAZY) else { return }
                defer { dlclose(h) }
            }
        }''', 'Packages/KulaCore/Sources/ToolService/Bridge.swift')
        self.swift('''final class AppDelegate {
            private func handleMemoryPressure(critical: Bool) {
                ScreenshotBackdropStore.shared.purge()
            }
        }''', 'App/Sources/AskyApp.swift')
        errors = rules.check_resource_and_timer_leak_guards(self.root)
        self.assertEqual(len(errors), 5, errors)
        self.assertTrue(any('Widget.swift:3:' in e for e in errors))
        self.assertTrue(any('Widget.swift:4:' in e for e in errors))
        self.assertTrue(any('Bridge.swift:2:' in e for e in errors))
        self.assertTrue(any('PreviewGradients.purge()' in e for e in errors))
        self.assertTrue(any('ShareCardBackdropCache.shared.purge()' in e for e in errors))

    def test_e34_blocks_unsafe_string_draw_force_unwraps_and_missing_recursion_guards(self):
        self.swift('''final class BadCanvas: NSView {
            override func draw(_ dirtyRect: NSRect) {
                ("hello" as NSString).draw(at: .zero, withAttributes: [.font: NSFont(name: "Menlo", size: 12)!])
                _ = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            }
        }''', 'App/Sources/BadCanvas.swift')
        self.swift('''struct ChatMarkdownView: View { var body: some View { EmptyView() } }''',
                   'App/Sources/ChatMarkdownView.swift')
        self.swift('''struct PluginFields: View { var body: some View { EmptyView() } }''',
                   'App/Sources/Launcher/PluginFields.swift')
        errors = rules.check_gui_drawing_and_recursion_safety(self.root)
        self.assertEqual(len(errors), 5, errors)
        self.assertTrue(any('BadCanvas.swift:3:' in e and 'NSString.draw' in e for e in errors))
        self.assertTrue(any('BadCanvas.swift:3:' in e and 'NSFont(name:' in e for e in errors))
        self.assertTrue(any('BadCanvas.swift:4:' in e and 'CGEventType' in e for e in errors))
        self.assertTrue(any('ChatMarkdownView.swift' in e and 'maxNestingDepth' in e for e in errors))
        self.assertTrue(any('PluginFields.swift' in e and 'maxDepth' in e for e in errors))

    def test_e35_guards_subagent_boundaries_bounded_taskgroups_and_suspended_forms(self):
        self.swift('''actor NativeSubagentRunner {
            static let forbiddenSubagentToolNames: Set<String> = ["ask_user"]
            static func eligibleTools(from parent: [ToolDefinition]) -> [ToolDefinition] {
                parent.filter { $0.agentExposable && $0.effect == .read }
            }
            func build() { _ = definitions(catalogue, includeBuiltins: true) }
            func fanout() async {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await doWork() }
                }
            }
        }''', 'Packages/KulaCore/Sources/AgentHost/NativeSubagentRunner.swift')
        self.swift('''public struct SoulUpdateTool {
            let def = ToolDefinition(externallyExposable: true)
        }''', 'Packages/KulaCore/Sources/Adapters/SoulUpdateTool.swift')
        self.swift('''public enum Schema {
            public static let migrations: [String] = ["CREATE TABLE IF NOT EXISTS suspended_agent_tasks (id TEXT);"]
            public static func ensureRequiredTables(_ db: Database) throws {}
        }''', 'Packages/KulaCore/Sources/LocalStore/Schema.swift')
        self.swift('''public enum ManagedStorageSweeper {
            public static func sweep() {}
        }''', 'Packages/KulaCore/Sources/ToolService/ManagedStorageSweeper.swift')
        self.swift('''struct Transcript {
            func row() { _ = FormSnapshot(id: id, answers: [:], active: !isRunning && item.canAnswerForm) }
        }''', 'App/Sources/Agent/TranscriptView.swift')
        self.swift('''struct ChatBubble {
            func row() { _ = ChatReplyView(active: hasForm && !model.isRunning, submit: {}) }
        }''', 'App/Sources/Agent/ChatBubbleView.swift')

        errors = rules.check_subagent_and_parallel_invariants(self.root)
        self.assertEqual(len(errors), 9, errors)
        self.assertTrue(any('forbiddenSubagentToolNames' in e for e in errors))
        self.assertTrue(any('eligibleTools' in e for e in errors))
        self.assertTrue(any('includeBuiltins: false' in e for e in errors))
        self.assertTrue(any('ConcurrencyLimiter' in e for e in errors))
        self.assertTrue(any('SoulUpdateTool' in e for e in errors))
        self.assertTrue(any('ensureRequiredTables' in e for e in errors))
        self.assertTrue(any('ManagedStorageSweeper' in e for e in errors))
        self.assertTrue(any('TranscriptView.swift' in e for e in errors))
        self.assertTrue(any('ChatBubbleView.swift' in e for e in errors))

        self.swift('''actor NativeSubagentRunner {
            static let forbiddenSubagentToolNames: Set<String> = [
                NativeRuntime.researchSubtaskToolName, "soul_update", "ask_user",
                "file_create", "memory_save", "memory_correct", "memory_forget"
            ]
            static func eligibleTools(from parent: [ToolDefinition]) -> [ToolDefinition] {
                parent.filter {
                    $0.agentExposable && $0.effect == .read && $0.confirmation == .never
                        && !forbiddenSubagentToolNames.contains($0.name)
                }
            }
            private static func withTimeout<T: Sendable>(_ d: Duration, op: @escaping @Sendable () async throws -> T) async throws -> T {
                try await withThrowingTaskGroup(of: T.self) { group in
                    group.addTask { try await op() }
                    return try await group.next()!
                }
            }
            func build() { _ = definitions(catalogue, includeBuiltins: false) }
            func fanout() async throws {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        try await ConcurrencyLimiter.globalLeafExecutionSlots.withCancellablePermit {
                            await doWork()
                        }
                    }
                }
            }
        }''', 'Packages/KulaCore/Sources/AgentHost/NativeSubagentRunner.swift')
        self.swift('''public struct SoulUpdateTool {
            let def = ToolDefinition(externallyExposable: false)
        }''', 'Packages/KulaCore/Sources/Adapters/SoulUpdateTool.swift')
        self.swift('''public enum Schema {
            private static let suspendedDDL = """
                CREATE TABLE IF NOT EXISTS suspended_agent_tasks (id TEXT);
                """
            public static let migrations: [String] = [suspendedDDL]
            public static func ensureRequiredTables(_ db: Database) throws { try db.execute(suspendedDDL) }
        }''', 'Packages/KulaCore/Sources/LocalStore/Schema.swift')
        self.swift('''public enum ManagedStorageSweeper {
            public static func sweep(_ store: LocalStore) { _ = try? SuspendedTaskStore(store).purgeExpired() }
        }''', 'Packages/KulaCore/Sources/ToolService/ManagedStorageSweeper.swift')
        self.swift('''struct Transcript {
            func row() { _ = FormSnapshot(id: id, answers: [:], active: model.formIsActive(item.id)) }
        }''', 'App/Sources/Agent/TranscriptView.swift')
        self.swift('''struct ChatBubble {
            func row() { _ = ChatReplyView(active: hasForm && model.formIsActive(item.id), submit: {}) }
        }''', 'App/Sources/Agent/ChatBubbleView.swift')
        self.assertEqual(rules.check_subagent_and_parallel_invariants(self.root), [])


if __name__ == '__main__':
    unittest.main()
