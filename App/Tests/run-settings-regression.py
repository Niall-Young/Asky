#!/usr/bin/env python3
"""Compile the actual chat model and window against the products of the documented Debug build."""
import os
import platform
from pathlib import Path
from regression_resources import built_app_link_args, copy_core_resources, isolated_environment
import subprocess
import sys
import plistlib
import shutil
import tempfile

root = Path(__file__).resolve().parents[2]
if "--plugin-install-dialog" in sys.argv:
    sys.argv.extend(["--plugin-tabs", "--offscreen"])
if "--dialogs-only" in sys.argv and "--design-system-storybook" not in sys.argv:
    sys.argv.append("--design-system-storybook")
if any(mode in sys.argv for mode in ("--action-menus", "--form-polish", "--launcher-visuals", "--settings-scroll-samples", "--hotkey-recorder", "--input-centering")) and "--script-commands" not in sys.argv:
    sys.argv.append("--script-commands")
derived_data = Path(os.environ.get("ASKY_DERIVED_DATA", os.environ.get("KULAHERE_DERIVED_DATA", root / "build/DerivedData")))
products = derived_data / "Build/Products/Debug"
if not (products / "Search.o").exists():
    sys.exit("Build the Debug app with the README command first.")

def check_storybook_structure():
    """Guard against controls that do not appear in an idle offscreen snapshot."""
    source = root / "App/Sources/DesignSystem"
    cells = (source / "Components/DSCells.swift").read_text()
    compact = cells.split("struct DSCompactListRow:", 1)[1]
    remove = cells.split("struct DSRemoveButton:", 1)[1].split("struct DSCompactListRow:", 1)[0]
    table = (source / "Blocks/DSCommandTableBlock.swift").read_text()
    recorder = (source / "Components/DSHotKeyField.swift").read_text()
    path = (source / "Components/DSFields.swift").read_text().split("struct DSPathField:", 1)[1].split("struct DSMultilineField:", 1)[0]
    controls = (source / "Components/DSControls.swift").read_text()
    values = (source / "Components/DSValueControls.swift").read_text()
    disclosure = (source / "Components/DSDisclosure.swift").read_text()
    gallery = (source / "Storybook/DSComponentGallery.swift").read_text()
    focus = (source / "Components/DSControlFocus.swift").read_text()
    overview = (source / "Blocks/DSOverviewBlocks.swift").read_text()
    typography = (source / "Tokens/DSTypography.swift").read_text()
    popover = (source / "Components/DSHotkeyRecorderPopover.swift").read_text()
    fields = (source / "Components/DSFields.swift").read_text()
    def field_body(name):
        return fields.partition("struct " + name)[2].partition("\n}")[0]

    inputs = [field_body(name) for name in ("DSInput:", "DSPathField:", "DSMultilineField:", "DSSelect<")]
    field_button = field_body("DSFieldButton:")
    checks = {
        "compact rows reveal only minus": "DSRemoveButton(" in compact and 'Image(systemName: "minus")' in remove
            and "DSColor.Surface.action" in remove and "DSColor.Interaction.actionHover" in remove
            and "DSColor.Interaction.actionPressed" in remove and ".buttonPressScale(pressed)" in remove
            and not any(word in compact + remove for word in ('"trash"', '"folder.open"', "DSButton(")),
        "browse action has no fill": 'Image(mingCute: "folder", size: DSSizing.folder)' in path and ".background" not in path and ".fill(" not in path,
        "headerless module": "DSCommandColumns" not in table.split("case let .module", 1)[1].split("case let .groups", 1)[0],
        "command columns": "DSCheckbox(" in table and not any(word in table for word in ('"类型"', '"Type"', "DSSwitch(", "sourceColumn")),
        "anchored hotkey recorder": "recordsInline" not in recorder and "Recording…" not in recorder
            and "DSHotkeyRecorderPopover: NSPanel" in popover and "addChildWindow" in popover
            and "DSKeycaps(shortcut: Panel.escape)" in popover and 'DSLabel(destination.title)' in popover
            and 'DSLabel(L10n.text("关闭"))' in popover and "Button(action: cancel)" in popover,
        "hotkey hover and clear": 'Image(systemName: "xmark")' in recorder and "if reveal" in recorder
            and "Button(action: clear)" in recorder and 'placeholder: "Add Hotkey"' in recorder,
        "field variants": all("var variant: DSFieldVariant = .settings" in body
            and ".fieldChrome(variant, focused: focused," in body for body in inputs) and "variant: .launcher" in gallery,
        "field button variant": "let variant: DSFieldVariant" in field_button
            and ".fieldChrome(variant, focused: false," in field_button and ".dsControlFocus(" in field_button,
        "popover material": ".nativeGlassBackground(" in popover and "legacyBehindWindowBlur: true" in popover
            and "accessibilityReduceTransparency" in popover and "dsGlassOverride" in popover,
        "one outlined keycap style": ".strokeBorder(DSColor.Border.keycap, lineWidth: DSBorderWidth.regular)" in recorder
            and "Surface.keycap" not in recorder + popover
            and "previewOutline" not in recorder + gallery and "Suggested Hotkeys" not in gallery
            and "Image(systemName: name).font(DSTypography.keySymbol)" in recorder
            and "size: 10.5, weight: .medium" in typography,
        "custom focus": ".focusEffectDisabled()" in focus and ".focusEffectDisabled()" in values
            and "Ellipse().strokeBorder(DSColor.Interaction.focusRing" in values
            and ".dsControlFocus(" in recorder and ".dsControlFocus(" in controls
            and all(".focusEffectDisabled()" in line or ".dsControlFocus(" in line
                    for file in source.rglob("*.swift") for line in file.read_text().splitlines() if ".focusable(" in line),
        "inline disclosure": 'DSDisclosureCell(title: "Search Scopes"' in gallery
            and "DSDisclosureTitle(" in table and "DSDisclosureContent(" in table
            and "withAnimation(reduceMotion ? nil : DSSizing.disclosure)" in disclosure
            and ".rotationEffect(.degrees(expanded ? 90 : 0))" in disclosure
            and ".clipped()" in disclosure,
        "externally filtered command table": "var query" in table and "DSInlineSearchField" not in table
            and "Search commands" not in table + (source / "Storybook/DSBlockGallery.swift").read_text(),
        "metric display": "DSLabel(metric.value).dsTextStyle(.metricValue)" in overview
            and "case .metricValue: DINish.bold(fontSize)" in typography,
        "custom loading": "DSLoadingIndicator(" in controls and "ProgressView(" not in controls
            and "DSLoadingSheen(" in controls and "Syncing" in gallery and "Saving" in gallery,
    }
    for name, passed in checks.items():
        if not passed:
            sys.exit("Storybook regression: " + name)


def check_mcp_settings_structure():
    """Keep status badges on the detail page and permission tags on the tool rows."""
    pages = root / "App/Sources/Settings/Pages/DataAndMCP"
    rows = (pages / "ExternalMCPRow.swift").read_text()
    navigation = rows.partition("struct MCPNavigationRow")[2]
    if not navigation or any(marker in navigation for marker in (
        "DSTag(", "SettingsTag(", "SettingsStatusBadge(", "ExternalMCPStatusLabel(",
        '"已启用"', '"未启用"', '"已停用"',
    )):
        sys.exit("MCP regression: navigation rows must omit enablement badges")
    for name in ("ExternalMCPEditor", "MCPClientDialogs"):
        editor = (pages / (name + ".swift")).read_text()
        if "DSSegmentedControl(" not in editor or "SettingsSegmentedControl(" in editor:
            sys.exit(f"MCP regression: {name} must use the shared design system picker")
    permission = (pages / "ExternalMCPToolsSection.swift").read_text().partition("extension ExternalMCPTool")[0]
    if "DSTag(" not in permission or "SettingsTag(" in permission:
        sys.exit("MCP regression: tool permissions must use the design system tag")


def check_shortcuts_structure():
    settings = root / "App/Sources/Settings"
    page = (settings / "Pages/Shortcuts/ShortcutsSettingsView.swift").read_text()
    menu = (settings / "Components/SettingsListMenu.swift").read_text()
    if "line.3.horizontal.decrease.circle" in page or '"line.3.horizontal.decrease"' not in page:
        sys.exit("Keep one unframed filter icon for both selection states")
    if "SettingsChoiceSearchHeader(" not in menu.partition("ScrollViewReader")[0]:
        sys.exit("Insertion menus need a fixed search header above the scrolling options")
    if any(token in page for token in ("DSSegmented", ".segmented", "shortcut-scope")):
        sys.exit("Shortcuts must stay on one page without a scope selector")
    if page.count("nested: true") < 2 or "DSCommandTableBlock.Disclosure" not in page:
        sys.exit("Both commands and in-app shortcuts need nested disclosure groups")
    if '"shortcut-filter"' not in page or "DSCheckboxGlyph" not in menu or "MenuSelectionNavigation.clampedID" not in menu:
        sys.exit("Shortcuts need the checkbox filter with bounded keyboard navigation")


if "--command-rows" in sys.argv:
    check_shortcuts_structure()
if "--external-mcp-tools" in sys.argv:
    check_mcp_settings_structure()
if "--design-system-storybook" in sys.argv and "--dialogs-only" not in sys.argv:
    check_storybook_structure()

environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()

sources = [path for path in sorted((root / "App/Sources").rglob("*.swift"))
           if path.stem != "AskyApp"]
command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6",
           "-sdk", sdk, "-target", platform.machine() + "-apple-macos14.0", "-I", str(products)]
if "--status-menu" not in sys.argv or "--release-menu" not in sys.argv:
    command += ["-D", "DEBUG"]
command += ["-external-plugin-path", "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins#/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/bin/swift-plugin-server"]
maps = derived_data / "Build/Intermediates.noindex/GeneratedModuleMaps"
for path in sorted(maps.glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(path)]
for relative in ["swift-cmark/src/include", "swift-cmark/extensions/include"]:
    command += ["-I", str(derived_data / "SourcePackages/checkouts" / relative)]
test_source = ("DesignSystemRegression.swift" if "--design-system-storybook" in sys.argv else
               "SettingsInteractionRegression.swift" if "--settings-interactions" in sys.argv else
               "ScriptCommandsRegression.swift" if "--script-commands" in sys.argv else
               "VoiceInputRegression.swift" if "--voice-input" in sys.argv else
               "MemoryPagesRegression.swift" if "--memory-pages" in sys.argv else
               "SettingsCellRegression.swift" if "--cell-layout" in sys.argv else
               "AboutSettingsRegression.swift" if "--about-page" in sys.argv else
               "PluginSettingsRegression.swift" if "--plugin-tabs" in sys.argv else
               "LocalShortcutsRegression.swift" if "--local-shortcuts" in sys.argv or "--shortcut-conflicts" in sys.argv else "SettingsRegression.swift")
test_files = [root / "App/Tests" / test_source]
if test_source in ("SettingsRegression.swift", "SettingsInteractionRegression.swift", "PluginSettingsRegression.swift"):
    test_files.append(root / "App/Tests/SettingsControlRegression.swift")
if test_source == "LocalShortcutsRegression.swift":
    test_files.append(root / "App/Tests/RecommendedShortcutsRegression.swift")
if test_source in ("DesignSystemRegression.swift", "ScriptCommandsRegression.swift", "LocalShortcutsRegression.swift",
                   "SettingsInteractionRegression.swift"):
    test_files.append(root / "App/Tests/OffscreenWindowRenderer.swift")
if test_source in ("SettingsRegression.swift", "SettingsInteractionRegression.swift", "ScriptCommandsRegression.swift"):
    test_files.append(root / "App/Tests/ToastActionRegression.swift")
if "--settings-interactions" in sys.argv:
    tour = root / "App/Sources/Onboarding"
    window = (tour / "OnboardingWindow.swift").read_text()
    glass = window.split("struct OnboardingGlass<", 1)[1].split("\n}", 1)[0]
    action = (tour / "OnboardingStyle.swift").read_text().split("struct OnboardingAction:", 1)[1].split("\n}", 1)[0]
    controls = window + action + (tour / "OnboardingLauncherPreview.swift").read_text()
    if "scope: .control" not in glass or any(effect in controls for effect in (".shadow(", ".dsElevation(")):
        sys.exit("Onboarding glass controls must use the native control surface without additional shadows")
    test_files += [root / "App/Tests/SelectFocusRegression.swift",
                   root / "App/Tests/SettingsDocumentationRegression.swift",
                   root / "App/Tests/MenuMorphRegression.swift",
                   root / "App/Tests/SettingsPrecisionRegression.swift",
                   root / "App/Tests/RaycastImportRegression.swift",
                   root / "App/Tests/OnboardingRegression.swift",
                   root / "Packages/KulaCore/Tests/DirectActionsTests/RaycastFixture.swift"]
if "--script-commands" in sys.argv:
    test_files += [root / "App/Tests/ScriptInteractionRegression.swift", root / "App/Tests/FormPolishRegression.swift",
                   root / "App/Tests/LauncherVisualRegression.swift", root / "App/Tests/HotKeyRecorderRegression.swift",
                   root / "App/Tests/InputCenteringRegression.swift"]
if "--status-menu" in sys.argv or "--dock-reopen" in sys.argv:
    # The standard regression linker omits the app entry point. Include its real delegate.
    command += ["-D", "ASKY_STATUS_MENU_TEST"]
    regression = "DockReopenRegression.swift" if "--dock-reopen" in sys.argv else "StatusMenuRegression.swift"
    test_files = [root / "App/Sources/AskyApp.swift", root / "App/Tests" / regression]
_, link_args = built_app_link_args(root, derived_data, products, sources, test_files)
if jobs := os.environ.get("ASKY_BUILD_JOBS"):
    command += ["-j", jobs]
command += link_args
output = root / "build/FormPolish" if "--form-polish" in sys.argv else root / "build"
if "ASKY_DERIVED_DATA" in os.environ:
    output = derived_data / "SettingsRegression" / test_source.removesuffix(".swift")
    (output / "build").mkdir(parents=True, exist_ok=True)
    environment.setdefault("ASKY_SCRIPT_IMAGES", str(output))
    environment.setdefault("ASKY_DS_IMAGES", str(output))
if "--settings-scroll-samples" in sys.argv:
    output = root / "build/SettingsScroll"
if "--action-menus" in sys.argv:
    output = root / "build/ActionMenus"
output.mkdir(parents=True, exist_ok=True)
binary = output / "settings-regression"
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
subprocess.run(command, env=environment, cwd=root, check=True)
bundle = output / "SettingsRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS/SettingsRegression"
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
shutil.copy2(products / "Asky.app/Contents/Resources/AskyNative.icns", bundle / "Resources/AskyNative.icns")
if "--settings-interactions" in sys.argv:
    shutil.copy2(products / "Asky.app/Contents/Resources/SettingsDocumentation-de.strings", bundle / "Resources")
for localization in (products / "Asky.app/Contents/Resources").glob("*.lproj"):
    shutil.copytree(localization, bundle / "Resources" / localization.name, dirs_exist_ok=True)
with (products / "Asky.app/Contents/Info.plist").open("rb") as source_plist:
    app_info = plistlib.load(source_plist)
activation_key = "LSBackgroundOnly" if any(flag in sys.argv for flag in (
    "--design-system-storybook", "--form-polish", "--cell-layout", "--command-rows", "--apps-and-wm",
    "--external-mcp-tools", "--system-actions-popover", "--mcp-dialogs", "--dialog-surfaces", "--plugin-install-dialog")) else "LSUIElement"
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({"CFBundleExecutable": "SettingsRegression", "CFBundleIdentifier": "app.asky.plugin-settings-regression" if "--plugin-tabs" in sys.argv else "app.asky.settings-regression",
                  "CFBundleName": "SettingsRegression", "CFBundleIconFile": "AskyNative", "CFBundleIconName": "AskyNative",
                  "CFBundleShortVersionString": app_info.get("CFBundleShortVersionString", "0.1.0"),
                  "CFBundleVersion": app_info.get("CFBundleVersion", "1"),
                  "CFBundleDevelopmentRegion": "zh-Hans", "CFBundlePackageType": "APPL", activation_key: True}, output)
# German is a layout stress fixture, separate from the shipping language catalogs.
german = bundle / "Resources/de.lproj"
if "--form-polish" in sys.argv and not (root / "App/Resources/de.lproj").is_dir():
    german.mkdir(exist_ok=True)
    with (german / "Localizable.strings").open("wb") as strings:
        plistlib.dump({"解释器": "Interpreter", "输出模式": "Ausgabemodus", "供应商": "Anbieter",
                       "模型名": "Modellname", "API 地址": "API-Adresse", "API Key": "API-Schlüssel",
                       "模型": "Modell", "思考强度": "Denkaufwand"}, strings)
# Refresh the bundle signature after replacing its executable and resources.
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle.parent)], check=True)
if "--settings-interactions" in sys.argv or "--status-menu" in sys.argv or "--dock-reopen" in sys.argv:
    with tempfile.TemporaryDirectory(prefix="asky-settings-ui-") as home:
        environment.update(HOME=home, ASKY_ISOLATED_CREDENTIALS="1", CFFIXED_USER_HOME=home, TMPDIR=home + "/", XDG_CACHE_HOME=home,
                           SWIFT_BACKTRACE="enable=no")
        subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", "(zh-Hans)"],
                       env=environment, cwd=home, check=True, timeout=900)
    if "--status-menu" in sys.argv and "--release-menu" not in sys.argv:
        # Recompile the actual delegate without DEBUG, keeping the instrumented dependencies.
        subprocess.run([sys.executable, *sys.argv, "--release-menu"], check=True)
elif "--about-page" in sys.argv or "--hotkey-recorder" in sys.argv:
    environment.setdefault("ASKY_ABOUT_IMAGES", str(root / "build"))
    environment.setdefault("ASKY_SCRIPT_IMAGES", str(root / "build"))
    for language in ("zh-Hans", "en", "zh-Hant", "ja", "ko", "es", "fr", "pt"):
        with tempfile.TemporaryDirectory(prefix="asky-settings-") as home:
            environment.update(HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home + "/", XDG_CACHE_HOME=home,
                               ASKY_ISOLATED_CREDENTIALS="1", SWIFT_BACKTRACE="enable=no")
            subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", f"({language})"],
                           env=environment, cwd=home, check=True, timeout=90)
elif any(flag in sys.argv for flag in ("--plugin-install-dialog", "--app-dialogs", "--model-delete-dialog", "--mcp-dialogs", "--external-mcp-tools", "--design-system-storybook", "--apps-and-wm", "--shortcut-conflicts", "--model-check-only", "--button-states", "--dialog-surfaces", "--permission-rows", "--cell-layout", "--toast", "--system-actions-popover", "--architecture", "--module-title-collapse", "--command-rows")):
    with tempfile.TemporaryDirectory(prefix="asky-settings-rows-") as home:
        environment.update(HOME=home, ASKY_ISOLATED_CREDENTIALS="1", CFFIXED_USER_HOME=home, TMPDIR=home + "/",
                           XDG_CACHE_HOME=home, SWIFT_BACKTRACE="enable=no")
        # Rendering all four galleries in both appearances includes the full AI transcript replay.
        timeout = 300 if "--design-system-storybook" in sys.argv else 120
        subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", "(zh-Hans)"],
                       env=environment, cwd=binary.parent if 'ASKY_DERIVED_DATA' in os.environ else root, check=True, timeout=timeout)
elif "--form-polish" in sys.argv:
    environment.setdefault("ASKY_SCRIPT_IMAGES", str(root / "build"))
    icons = "--icon-picker" in sys.argv
    languages = ("zh-Hans", "en", "ja") if icons else ("zh-Hans", "en", "zh-Hant", "ja", "ko", "de", "fr", "es", "pt")
    for language in languages:
        with tempfile.TemporaryDirectory(prefix="asky-layout-") as home:
            environment.update(HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home + "/", ASKY_ISOLATED_CREDENTIALS="1",
                               ASKY_LAYOUT_LANGUAGE=language, SWIFT_BACKTRACE="enable=no")
            subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", f"({language})", *([] if icons else ["--preview-legacy-material"])],
                           env=environment, cwd=home, check=True, timeout=90)
elif "--script-commands" in sys.argv:
    with tempfile.TemporaryDirectory(prefix="asky-script-ui-") as home:
        environment.update(HOME=home, ASKY_ISOLATED_CREDENTIALS="1", CFFIXED_USER_HOME=home, TMPDIR=home + "/", XDG_CACHE_HOME=home,
                           SWIFT_BACKTRACE="enable=no")
        environment.setdefault("ASKY_SCRIPT_IMAGES", str(root / "build"))
        subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", "(zh-Hans)"],
                       env=environment, cwd=home, check=True, timeout=90)
else:
    subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
