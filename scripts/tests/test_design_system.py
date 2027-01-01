import importlib.util
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

scripts = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(scripts))
spec = importlib.util.spec_from_file_location("check_repo_rules", scripts / "check-repo-rules.py")
rules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rules)


class DesignSystemTokenTests(unittest.TestCase):
    def test_settings_row_labels_use_cell_title(self):
        source = scripts.parent / "App/Sources"
        for path, labels in (
            ("DesignSystem/Components/DSCells.swift", ["DSLabel(title)"]),
            ("Settings/Components/SettingsInputFields.swift", ["configuration.label", "DSLabel(title)"]),
            ("Settings/Components/SettingsMetrics.swift", ["DSLabel(title)"]),
            ("Settings/Pages/Extensions/WindowManagementSettingsView.swift", ["DSLabel(title)"]),
        ):
            code = rules._swift_code((source / path).read_text())
            for label in labels:
                self.assertIn(label + ".dsTextStyle(.cellTitle)", code, path)
            self.assertNotRegex(code, r"configuration\.label\.font\(")

    def test_settings_input_height(self):
        for name in ("DSInput", "DSSecureField", "DSAddressField", "DSIconInput", "DSPathField", "TextField"):
            field = name + '(text: value)' + (' {}' if name == "DSPathField" else '')
            self.assertFalse(list(rules._settings_input_violations(field + '.frame(width: 260)')))
            for override in ('.frame(height: 32)', '.frame(width: 260, height: DSSizing.formInputHeight)',
                             r'.environment(\.settingsInputHeight, 32)'):
                self.assertTrue(list(rules._settings_input_violations(field + override)), field + override)
        self.assertTrue(list(rules._settings_input_violations('SecureField(title, text: value)')))

    def test_icon_fields_and_localized_catalog(self):
        app = scripts.parent / "App"
        source = app / "Sources"
        picker = (source / "DesignSystem/Components/DSIconPicker.swift").read_text()
        self.assertIn("menuRows: AgentMenuLayout.rows", picker)
        self.assertIn("DSIconField(", (source / "Launcher/LauncherForm.swift").read_text())
        self.assertIn("DSIconField(", (source / "DesignSystem/Components/DSFields.swift").read_text())
        for path in ("Settings/Pages/Extensions/WindowRoomEditorDialog.swift",
                     "DesignSystem/Storybook/DSComponentGallery.swift",
                     "DesignSystem/Storybook/Launcher/DSLauncherDetailSample.swift"):
            self.assertIn("DSIconInput(", (source / path).read_text())
        self.assertIn("trailingAction: DSIconPicker(", (source / "Launcher/QuicklinkForm.swift").read_text())
        keys = set(re.findall(r'key: "(iconPicker\.\w+)"', picker))
        self.assertEqual(len(keys), 30)
        glyphs = re.findall(r'glyph: "(picker-\w+)"', picker)
        self.assertEqual(len(set(glyphs)), len(keys))
        for glyph in glyphs:
            asset = app / f"Assets.xcassets/MingCute-custom-{glyph}.imageset/icon.svg"
            self.assertEqual(asset.read_bytes(), (app / f"Artwork/{glyph}.svg").read_bytes())
            self.assertIn('stroke-width="1.75"', asset.read_text())
        for language in ("en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "pt"):
            table = (app / f"Resources/{language}.lproj/Localizable.strings").read_text()
            names = dict(re.findall(r'^"(iconPicker\.\w+)" = "([^"]+)";', table, re.M))
            self.assertEqual(set(names), keys, language)
            self.assertEqual(len(set(names.values())), len(keys), language)
            if language == "en":
                english = names
            else:
                self.assertFalse(names.items() & english.items(), language)

    def check(self, code, directory="DesignSystem/Components"):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "App/Sources" / directory / "Nested/Tokens.swift"
            path.parent.mkdir(parents=True)
            path.write_text(code)
            return rules.check_design_system_tokens(root)

    def test_warning_style_is_reserved_for_alert_primary(self):
        for style in (".destructive", "DSButton.Style.destructive", ".alertDestructive", "DSButton.Style.alertDestructive"):
            self.assertTrue(self.check(f'DSButton(title: label, style: {style}) {{}}'))
        self.assertFalse(self.check('DSButton(title: "Delete", style: .dialogSubmit) {}'))

    def test_dialog_gallery_uses_production_views_offline(self):
        design = scripts.parent / "App/Sources/DesignSystem"
        files = list((design / "Storybook").rglob("DSDialog*.swift"))
        gallery = "\n".join(rules._swift_code(file.read_text()) for file in files)
        for name in ("DSConfirmDialog", "DSPermissionDialog", "DSPermissionDialog.Compact",
                     "DSFormDialog", "PluginInstallDialog", "DSLinkDialog", "RaycastPasswordDialog", "DSSectionCard", "DSSelect", "DSInput"):
            self.assertRegex(gallery, re.escape(name) + r"\s*[(\{]")
        self.assertIn("simulateDrop: true", gallery)
        self.assertIn("DSDialogGallery(", (design / "Storybook/Storybook.swift").read_text())
        self.assertNotRegex(gallery, r"\b(?:Text|Button|SecureField|TextField|DSKeycaps|KeycapBadge|"
                           r"NSAlert|NSPanel|NSWindow|RoundedRectangle|Rectangle|Canvas|Image)\s*\(")
        self.assertNotRegex(gallery, r"\b(?:Keychain|SecItem\w*|URLSession|NSWorkspace|NSApp|SystemPermissions|"
                           r"AppModel|AppDialog|NSOpenPanel|NSSavePanel|FileManager|UserDefaults)\b")
        self.assertNotRegex(gallery, r"\.(?:alert|sheet|confirmationDialog|keyboardShortcut|onDrag)\s*\(")
        for name in ("DSConfirmDialog", "DSPermissionDialog"):
            source = (design / f"Blocks/{name}.swift").read_text()
            self.assertIn("DSAlertDialog(", source)
            self.assertNotIn("DSDialogShell(", source)
        self.assertIn("DSDialogShell(", (design / "Blocks/DSFormDialog.swift").read_text())
        alert = (design / "Blocks/DSAlertDialog.swift").read_text()
        self.assertNotRegex(alert, r"DSSectionCard|DSCell\(|Border\.divider|Divider\(")
        self.assertIn("DSColor.Surface.alertDetail", alert)
        self.assertIn("AskyScrollView { detailRows }", alert)
        self.assertIn("prominent ? (destructivePrimary ? .alertDestructive", alert)
        permission = (design / "Blocks/DSPermissionDialog.swift").read_text()
        self.assertIn("subtitle: step.status", permission)
        self.assertNotIn("DSTag(", permission)
        self.assertIn("DSAlertInput(", (design / "Blocks/DSLinkDialog.swift").read_text())
        adapter = (design / "Blocks/DSSettingsDialogTemplate.swift").read_text()
        self.assertIn("DSFormDialog(", adapter)
        self.assertNotIn("DSButton(", adapter)

    def test_text_only_form_dialog_titles(self):
        for name in ("DSFormDialog", "DSSettingsDialogTemplate", "DSDialogShell"):
            for example in ("var iconAsset: String?", "let headerIcon: AnyView?",
                            'HStack { Image("star"); DSLabel(title) }',
                            'Label(title, systemImage: "star")', "titleIcon?.frame(width: 16)"):
                with self.subTest(name=name, example=example):
                    errors = self.check(f"struct {name}<Content: View>: View {{ {example} }}")
                    self.assertTrue(any("[E46] Form dialog titles" in issue for issue in errors))
            self.assertTrue(self.check(f'{name}(title: title, icon: appIcon) {{ fields }}', "Settings/Pages/Model"))
            self.assertFalse(self.check(f'{name}(title: title) {{ DSCell(title: value, icon: icon) {{}} }}'))
        self.assertFalse(self.check('DSAlertDialog(title: title, artwork: artwork) { Image("app") }'))

    def test_forbidden_styles(self):
        for code in (
            "NSFont.systemFont(ofSize: 14)", "let font = Font.system(size: 12)",
            "layer.cornerRadius = 4", "layer.borderWidth = 0.75", "Color(0xFF00FF)", "Color.blue",
            "Color(red: 1)", "Color(white: 0)", "NSColor(calibratedRed: 0)",
            'let rgb = "#1aB"', '"#12345678"', "#hex", "Color.black.opacity(0.2)",
            "Color . white . opacity (1)", "Color.primary.opacity(0.7)",
            ".font(\n.system(size: 12))", ".lineSpacing(4)", ".shadow(radius: 6)",
            ".blur( /* comment */ radius: 2)", "RoundedRectangle(cornerRadius: radius)",
            ".stroke(lineWidth: 0.5)", "Color.init(\nred: 0)", ".cornerRadius(8)",
        ):
            with self.subTest(code=code):
                errors = self.check("// demo\n" + code)
                self.assertEqual(1, len(errors), errors)
                self.assertIn("Tokens.swift:2: [E46]", errors[0])

    def test_inline_shapes_and_card_insets(self):
        for directory in ("Settings/Components", "Settings/Pages/Calendar", "DesignSystem/Blocks"):
            for code in ("button.clipShape(Circle())", "label.background(fill, in: Circle())",
                         "DSFormCardBlock(inset: DSSpacing.md) {}", "DSDivider(inset: 12)",
                         "row.padding(.horizontal, 12).dsRowBoundary()"):
                with self.subTest(directory=directory, code=code):
                    self.assertTrue(self.check(code, directory))
            self.assertFalse(self.check("DSSectionCard(inset: DSSpacing.cardRowHorizontalPadding) {}", directory))

    def test_record_rows_use_standard_cells(self):
        source = scripts.parent / "App/Sources"
        pages = source / "Settings/Pages/Extensions"
        for file, row in (("CommandsAndAliasesTable", "LauncherCatalogRow"),
                          ("WindowRoomsSection", "WindowRoomSettingsRow")):
            text = rules._swift_code((pages / (file + ".swift")).read_text())
            body = text.split("struct " + row, 1)[1].split("\n}", 1)[0]
            self.assertIn("DSCell(title:", body)
            self.assertNotIn(".frame(height: DSSizing.commandRow)", body)
            self.assertNotIn(".padding(.horizontal", body.split("var body: some View {", 1)[1].split("\n    }", 1)[0])
        cells = rules._swift_code((source / "DesignSystem/Components/DSCells.swift").read_text())
        self.assertIn("DSCellLayout(multiline:", cells)
        self.assertIn(".padding(.horizontal, DSSpacing.cardRowHorizontalPadding)", cells)
        self.assertIn("multiline ? nil : DSSizing.cellSingleHeight", cells)

    def test_command_disabled_appearance_is_shared(self):
        source = scripts.parent / "App/Sources"
        table = (source / "DesignSystem/Blocks/DSCommandTableBlock.swift").read_text()
        self.assertIn(".dsCommandAppearance(enabled: command.enabled)", table)
        self.assertIn("DSColor.Interaction.disabledOpacity", table)
        self.assertIn(".grayscale(", table)
        pages = source / "Settings/Pages"
        for name in ("Shortcuts/ShortcutsSettingsView", "Extensions/CommandsAndAliasesTable",
                     "Extensions/WindowManagementSettingsView", "Extensions/WindowRoomsSection",
                     "Extensions/ContactsExtensionSettingsView", "DataAndMCP/ExternalMCPToolsSection"):
            with self.subTest(name=name):
                self.assertIn(".dsCommandAppearance(enabled:", (pages / (name + ".swift")).read_text())
        rooms = (pages / "Extensions/WindowRoomsSection.swift").read_text()
        self.assertIn("SettingsRowActions(items: menuItems", rooms)
        self.assertNotIn("DSCheckbox(", rooms)
        self.assertIn("ForEach(app.preferences.windowRooms)", rooms)
        self.assertNotIn("DSNavigationCell(", rooms)
        self.assertNotIn("LauncherCatalogEmpty(", rooms)

    def test_minimum_text_size(self):
        for directory in ("DesignSystem/Tokens", "DesignSystem/Components", "Settings/Pages/Shortcuts", "Settings/Chrome"):
            for code in ("NSFont.systemFont(ofSize: 11.5)", "Text(title).font(.system(size: 9))",
                         'Font.custom("Title", fixedSize: 10)', "let fontSize: CGFloat = 11",
                         "Font.system(size: [10, 14, 17][index])", "Spec(fontSize: 11)",
                         "var fontSize: CGFloat { switch self { case .caption: 11 } }"):
                with self.subTest(directory=directory, code=code):
                    self.assertTrue(any("at least 12 pt" in issue for issue in self.check(code, directory)))
        self.assertFalse(self.check("""
            // .system(size: 9)
            static let keySymbol = Font.system(size: 10.5, weight: .medium)
            let font = NSFont.systemFont(ofSize: 12)
            let sample = "fontSize = 9"
            Image(mingCute: "x", size: 10)
        """, "DesignSystem/Tokens"))
        self.assertTrue(self.check(".font(.system(size: 11))", "Settings/Pages/Future"))

    def test_all_settings_pages_and_dialogs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pages = root / "App/Sources/Settings/Pages/Extensions"
            pages.mkdir(parents=True)
            for name in ("Other", "CommandsAndAliasesTable"):
                (pages / (name + ".swift")).write_text("let fontSize = 11")
            errors = rules.check_design_system_tokens(root)
            self.assertEqual(len(errors), 2)
            for name in ("CommandsAndAliasesTable", "Other"):
                self.assertTrue(any(name + ".swift" in error for error in errors))
            dialog = root / "App/Sources/Settings/Components/SettingsDialog.swift"
            dialog.parent.mkdir(parents=True)
            dialog.write_text('DSButton(title: label, icon: glyph) {}')
            self.assertTrue(any("SettingsDialog.swift" in error and "text-only" in error
                                for error in rules.check_design_system_tokens(root)))

    def test_shared_tokens(self):
        self.assertFalse(self.check("""
            // .font(.system(size: 12)) #aabbcc
            /* .blur(radius: 12) */
            let sample = "Color(red: 1)"
            Text(title).dsTextStyle(.body, color: DSColor.Text.primary)
            RoundedRectangle(cornerRadius:
                DSRadius.concentric(outer: DSRadius.xl, inset: DSSpacing.xs))
                .stroke(DSColor.Border.default, lineWidth: /* a */ DSBorderWidth.thin)
                .dsElevation(.menu)
        """))

    def test_shapes_and_native_editors(self):
        for code in ("DSRadius.pill", "Circle()", "Capsule()", ".background(x, in: .capsule)",
                     "struct DSButton { if style == .iconOnly { Circle() } }",
                     'TextField("", text: $value).textFieldStyle(.plain)\n.dsTextStyle(.control)',
                     'SecureField("", text: $value).baselineOffset(2)'):
            with self.subTest(code=code):
                self.assertTrue(self.check(code))
        self.assertFalse(self.check("""
            struct DSSwitch { DSRadius.pill.fill(color) }
            struct DSButton { if style == .liquidGlassCircle { Circle() } else { DSRadius.shape(DSRadius.sm) } }
            TextField("", text: $value).font(Font(DSTypography.Token.control.font))
        """))

    def test_metric_display(self):
        for code in ("Font(DINish.bold(42))", "label.font(DSTypography.metric)", 'Font.custom("DINish", size: 42)'):
            self.assertTrue(self.check(code, "DesignSystem/Blocks"))
        self.assertFalse(self.check("DSLabel(value).dsTextStyle(.metricValue).monospacedDigit()"))
        self.assertFalse(self.check("DINish.bold(fontSize)", "DesignSystem/Tokens"))

    def test_optional_binding_projection(self):
        for directory in ("DesignSystem", "DesignSystem/Tokens", "DesignSystem/Blocks",
                          "DesignSystem/Storybook", "DesignSystem/Components"):
            for code in ("Binding($draft)", "Binding.init( /* note */ \n$command.instructions)",
                         "SwiftUI.Binding<String>(self.$draft)", "Binding(optionalText)"):
                with self.subTest(directory=directory, code=code):
                    errors = self.check("// editor\n" + code, directory)
                    self.assertEqual(1, len(errors), errors)
                    self.assertIn("Tokens.swift:2: [E46]", errors[0])
        self.assertFalse(self.check("""
            // Binding($draft)
            let example = "Binding($optional)"
            let field = Binding<String>(get: { draft ?? value }, set: { draft = $0 })
        """))
        self.assertFalse(self.check("Binding($draft)", "Settings/Pages"))

    def test_ai_scenes_cannot_draw_substitutes(self):
        for code in (
            'struct Replacement: View { var body: some View { EmptyView() } }',
            'struct CodeSample<T>: SwiftUI.View {}', 'Text(highlighted)', 'Grid { GridRow {} }',
            'DSAIQuoteBlock(title: title)', 'DSAIModelMenuBlock(levels: values)',
            'DSAIMediaTile(name: file)', 'Image(nsImage: thumbnail)', 'NSVisualEffectView()',
            'AgentView(model: data).overlay { menu }', 'host.layer?.shadowOpacity = alpha',
            'AgentView(model: data).shadow(color: ink, radius: radius)', 'view.dsElevation(.menu)',
            'AgentModel(app: app)', 'AppModel.active', 'Keychain()', 'URLSession.shared',
            'ChatImageGallery(images: images)', 'ChatLinkCard(url: address)',
        ):
            with self.subTest(code=code):
                self.assertTrue(self.check(code, "DesignSystem/Storybook/AI"))
        self.assertFalse(self.check('AgentView(model: data) // Text(title)', "DesignSystem/Storybook/AI"))

    def test_ai_tab_hosts_the_production_tree(self):
        source = scripts.parent / "App/Sources"
        design = source / "DesignSystem"
        gallery = "\n".join(rules._swift_code(file.read_text()) for file in (design / "Storybook/AI").rglob("*.swift"))
        self.assertFalse(list(rules._ai_storybook_violations(gallery)))
        self.assertEqual(gallery.count("AgentView(model:"), 1)
        self.assertIn("AgentWindowController.makeSurface(", gallery)
        controller = (source / "Agent/AgentWindowController.swift").read_text()
        self.assertIn("AgentView(model:", controller)
        self.assertIn("FrostedWindowChrome.makeSurface(host, size: size)", controller)
        self.assertIn("FrostedWindowChrome.install(host, in: w)", controller)
        notes = (source / "Notepad/NotepadWindow.swift").read_text()
        self.assertIn("FrostedWindowChrome.install(host, in: panel)", notes)
        surfaces = rules._swift_code((source / "SurfaceWindow.swift").read_text())
        chrome = surfaces.partition("enum FrostedWindowChrome {")[2].partition("\n}")[0]
        self.assertIn("let surface = makeSurface(host, size: window.contentLayoutRect.size)", chrome)
        self.assertIn("window.contentView = surface", chrome)
        self.assertIn("updateCorners(of: surface)", chrome)
        production = "\n".join(rules._swift_code(file.read_text()) for file in (source / "Agent").rglob("*.swift"))
        for file in (design / "AI").rglob("*.swift"):
            for declaration in re.findall(r'\bstruct\s+(DSAI\w+)', rules._swift_code(file.read_text())):
                self.assertIn(declaration, production, f"{declaration} has no production caller")

    def test_only_icon_buttons_take_icons(self):
        self.assertTrue(self.check('DSButton(title: title,\n icon: glyph) {}'))
        self.assertFalse(self.check('DSButton(title: title, style: .iconOnly, icon: glyph) {}'))
        self.assertFalse(self.check('DSButton(title: title, loading: busy) {}'))

    def test_feedback_actions_and_geometry(self):
        for code in (
            'struct QuickActionBubble { var status: some View { Text(message) } }',
            'struct QuickActionBubble { var status: some View { DSFeedback().background(Capsule()) } }',
            'struct ErrorBanner { Text(message + " · " + retry) }',
            'struct CustomToast { Text("•"); Button(title, action: retry) }',
            'struct WindowRoomHUD { let radius = min(size.width, size.height) / 2 }',
            'class QuickActionRunner { updateCorners(radius: shell, circular: true) }',
            'struct QuickActionBubble { var body: some View { DSFeedback().background(Capsule()) } }',
            'struct ToastAction { Button(title) {}.underline() }',
        ):
            with self.subTest(code=code):
                self.assertTrue(self.check(code, "QuickActions"))
        self.assertFalse(self.check("""
            struct QuickActionBubble {
                var status: some View { DSFeedback(message: message) } // ·
                var preview: some View { icon.contentShape(Capsule()) }
            }
        """, "QuickActions"))
        source = scripts.parent / "App/Sources"
        for name in ("QuickActions/QuickActionBubble.swift", "ClipboardStatusToast.swift",
                     "DesignSystem/Storybook/DSComponentGallery.swift"):
            self.assertRegex(rules._swift_code((source / name).read_text()), r"\bDSFeedback\s*\(")

    def test_launcher_styles(self):
        path = "DesignSystem/Launcher"
        for code in ("Color.blue", ".font(.system(size: 14.5))", "DINish.bold(36)",
                     "Binding($draft)", "RoundedRectangle(cornerRadius: 10)", ".stroke(lineWidth: 1)"):
            with self.subTest(code=code):
                self.assertEqual(len(self.check(code, path)), 1)
        self.assertFalse(self.check("""
            DSRadius.shape(DSRadius.launcherRow).fill(DSColor.Launcher.selected)
            DSLabel(title).launcherText(.title)
        """, path))

    def test_launcher_gallery_uses_production_views(self):
        source = scripts.parent / "App/Sources"
        gallery = source / "DesignSystem/Storybook/Launcher"
        samples = "\n".join(rules._swift_code(p.read_text()) for p in gallery.glob("*.swift"))
        # Fixtures may provide data and closures, but never recreate the visual controls.
        for view in ("DSLauncherShell", "DSLauncherCommandBar", "LauncherSearchField", "ResultRow",
                     "MenuItemResultRow", "DSLauncherFooter", "DSLauncherActionPanel", "DSLauncherListDetail",
                     "ContactPreview", "PluginList", "DSIconPicker", "DSLauncherAnswerPair",
                     "LauncherFormLayout", "PluginFields", "SearchEmptyState", "DSLauncherPermissionRow",
                     "ClipboardStatusToast"):
            with self.subTest(view=view):
                self.assertRegex(samples, rf"\b{view}\s*[({{]")
                self.assertNotRegex(samples, rf"\bstruct\s+{view}\b")
        self.assertNotRegex(samples, r"\b(?:TextField|SecureField|TextEditor|Image|RoundedRectangle|Button)\s*[({]")
        self.assertNotRegex(samples, r"\.(?:shadow|blur|glassEffect|scaleEffect|rotationEffect|strokeBorder)\s*\(")

    def test_form_label_color_and_cell_boundary(self):
        source = scripts.parent / "App/Sources"
        tokens = (source / "DesignSystem/Tokens/DSColor.swift").read_text()
        self.assertIn("static let formLabel = tertiary", tokens)
        self.assertNotIn("launcherLabel", tokens)
        cells = (source / "DesignSystem/Components/DSCells.swift").read_text()
        self.assertIn("DSLabel(title).dsTextStyle(.cellTitle).lineLimit(1)", cells)
        self.assertNotIn("Text.formLabel", cells)
        self.assertIn("color: Color = DSColor.Text.primary", (source / "DesignSystem/Tokens/DSTypography.swift").read_text())
        for file, label in (
            ("Launcher/LauncherSingleColumn", "configuration.label.launcherText(.form)"),
            ("Agent/CardTemplates/ChatCardSurfaces", "Text(label).font(.system(size: 13, weight: .medium))"),
        ):
            with self.subTest(file=file):
                self.assertIn(label + ".foregroundStyle(DSColor.Text.formLabel)", (source / (file + ".swift")).read_text())
        scene = (source / "Settings/Pages/Extensions/WindowRoomEditorDialog.swift").read_text()
        self.assertIn("DSFormLabel(axis)", scene)
        self.assertIn("DSFormLabel(label)", scene)
        controls = (source / "DesignSystem/Components/DSControls.swift").read_text()
        self.assertIn('DSFormLabel(L10n.text("位置"))', controls)
        inspector = (source / "Screenshot/ScreenshotBeautifyInspector.swift").read_text()
        self.assertIn("DSFormLabel(title)", inspector)
        self.assertIn('DSFormLabel(L10n.text("自定义颜色"))', inspector)
        fields = (source / "DesignSystem/Components/DSFields.swift").read_text()
        self.assertIn("DSLabel(title).dsTextStyle(.body, color: DSColor.Text.formLabel)", fields)
        self.assertIn("configuration.label.dsTextStyle(.cellTitle, color: DSColor.Text.formLabel)",
                      (source / "Settings/Components/HorizontalForm.swift").read_text())
        self.assertNotIn("Text(field.label)", (source / "Launcher/PluginFields.swift").read_text())
        self.assertIn("DSFormLabel(", (source / "DesignSystem/Storybook/DSComponentGallery.swift").read_text())

    def test_form_label_gate(self):
        for color in ("primary", "secondary"):
            for sample in (
                'struct CustomFormLabel: View { var body: some View { DSLabel(title).dsTextStyle(.body, color: DSColor.Text.%s) } }',
                'func fieldLabel() -> some View { Text(name).foregroundStyle(DSColor.Text.%s) }',
                'LauncherFormLabel(title).fixedSize().foregroundColor(DSColor.Text.%s)',
                'DSLabel(name).dsTextStyle(.body, color: DSColor.Text.%s)\nSpacer()\nDSInput(text: $name)',
                'Text(title).foregroundStyle(DSColor.Text.%s)\nSpacer(minLength: 0)\nDSSwitch(title: title, isOn: $enabled)',
            ):
                self.assertTrue(any("[E46] Use DSColor.Text.formLabel" in e for e in self.check(sample % color, "Launcher")))
        switch_row = 'HStack { DSLabel(title).dsTextStyle(.cellTitle)\nSpacer()\nDSSwitch(title: title, isOn: $on) }'
        self.assertTrue(list(rules._form_label_violations(switch_row)))
        self.assertFalse(list(rules._form_label_violations(
            switch_row + '.frame(height: DSSizing.cellSingleHeight).dsRowBoundary()')))
        self.assertFalse(self.check('DSCell(title: name) { DSLabel(value).dsTextStyle(.control, color: DSColor.Text.primary) }'))
        self.assertFalse(self.check('struct FormLabel: View { var body: some View { DSLabel(title).dsTextStyle(.body, color: DSColor.Text.formLabel) } }'))

    def test_launcher_form_surface_and_label_ownership(self):
        source = scripts.parent / "App/Sources"
        forms = (source / "DesignSystem/Launcher/DSLauncherForms.swift").read_text()
        self.assertIn("DSLabel(title).launcherText(.form)", forms)
        self.assertIn(".foregroundStyle(DSColor.Text.formLabel)", forms)
        self.assertIn("spacing: DSLauncherSizing.labelGap", forms)
        self.assertIn("LabeledContent { value } label: { LauncherFormLabel(title) }", forms)
        self.assertIn(".fieldChrome(.launcher, focused: focused, hovered: false)", forms)
        self.assertIn("label.launcherFieldSurface(", (source / "FormPickerOverlay.swift").read_text())
        launcher = source / "Launcher"
        plugin = (launcher / "PluginFields.swift").read_text()
        self.assertIn("LauncherField(title)", plugin)
        self.assertIn("columnNode(child", plugin)
        self.assertEqual(plugin.count("showsLabel: false"), 2)
        self.assertNotIn("if singleColumn", plugin)
        self.assertNotIn("Text(field.label)", plugin.split('case "editor":')[-1])
        for file in ("QuickActionForm", "QuicklinkForm", "PluginFields", "LauncherForm",
                     "ContactForm", "LauncherCalendarView", "WindowRoomCaptureForm"):
            with self.subTest(file=file):
                text = (launcher / (file + ".swift")).read_text()
                self.assertNotRegex(rules._swift_code(text), r"\bLabeledContent\s*[({]")
                if file in ("QuickActionForm", "QuicklinkForm"):
                    self.assertIn("LauncherFormLabel(", text)
        self.assertIn("PluginFields(", (launcher / "SnippetForm.swift").read_text())
        self.assertIn(".fieldChrome(.launcher, focused: isFocused", (launcher / "LauncherForm.swift").read_text())

    def test_scope(self):
        code = ".shadow(radius: 3)"
        for directory in ("DesignSystem/Blocks", "DesignSystem/Storybook", "DesignSystem/Launcher", "DesignSystem/AI", "Settings/Pages"):
            self.assertTrue(self.check(code, directory))
        for directory in ("DesignSystem/Tokens", "DesignSystem/ComponentsOld"):
            self.assertFalse(self.check(code, directory))
        with patch.object(rules, "_DESIGN_SYSTEM_V2_PATHS", ("Settings/Pages/V2",)):
            self.assertTrue(self.check(code, "Settings/Pages/V2"))


if __name__ == "__main__":
    unittest.main()
