#!/usr/bin/env python3
"""Compile the actual chat model and window against the products of the documented Debug build."""
import os
import platform
from pathlib import Path
from regression_resources import built_app_link_args, copy_core_resources
import subprocess
import sys
import plistlib
import shutil
import tempfile

root = Path(__file__).resolve().parents[2]
if any(mode in sys.argv for mode in ("--action-menus", "--form-polish", "--launcher-visuals", "--settings-scroll-samples", "--hotkey-recorder", "--input-centering")) and "--script-commands" not in sys.argv:
    sys.argv.append("--script-commands")
derived_data = Path(os.environ.get("ASKY_DERIVED_DATA", os.environ.get("KULAHERE_DERIVED_DATA", root / "build/DerivedData")))
products = derived_data / "Build/Products/Debug"
if not (products / "Search.o").exists():
    sys.exit("Build the Debug app with the README command first.")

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
test_source = ("SettingsInteractionRegression.swift" if "--settings-interactions" in sys.argv else
               "ScriptCommandsRegression.swift" if "--script-commands" in sys.argv else
               "VoiceInputRegression.swift" if "--voice-input" in sys.argv else
               "MemoryPagesRegression.swift" if "--memory-pages" in sys.argv else
               "SettingsCellRegression.swift" if "--cell-layout" in sys.argv else
               "AboutSettingsRegression.swift" if "--about-page" in sys.argv else
               "PluginSettingsRegression.swift" if "--plugin-tabs" in sys.argv else
               "LocalShortcutsRegression.swift" if "--local-shortcuts" in sys.argv or "--shortcut-conflicts" in sys.argv else "SettingsRegression.swift")
test_files = [root / "App/Tests" / test_source]
if test_source in ("SettingsRegression.swift", "SettingsInteractionRegression.swift", "ScriptCommandsRegression.swift"):
    test_files.append(root / "App/Tests/ToastActionRegression.swift")
if "--settings-interactions" in sys.argv:
    test_files += [root / "App/Tests/SelectFocusRegression.swift",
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
for localization in (products / "Asky.app/Contents/Resources").glob("*.lproj"):
    shutil.copytree(localization, bundle / "Resources" / localization.name, dirs_exist_ok=True)
with (products / "Asky.app/Contents/Info.plist").open("rb") as source_plist:
    app_info = plistlib.load(source_plist)
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({"CFBundleExecutable": "SettingsRegression", "CFBundleIdentifier": "app.asky.plugin-settings-regression" if "--plugin-tabs" in sys.argv else "app.asky.settings-regression",
                  "CFBundleName": "SettingsRegression", "CFBundleIconFile": "AskyNative", "CFBundleIconName": "AskyNative",
                  "CFBundleShortVersionString": app_info.get("CFBundleShortVersionString", "0.1.0"),
                  "CFBundleVersion": app_info.get("CFBundleVersion", "1"),
                  "CFBundleDevelopmentRegion": "zh-Hans", "CFBundlePackageType": "APPL", "LSUIElement": True}, output)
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
elif any(flag in sys.argv for flag in ("--apps-and-wm", "--shortcut-conflicts", "--model-check-only", "--button-states", "--dialog-surfaces", "--permission-rows", "--cell-layout", "--toast", "--architecture", "--module-title-collapse", "--command-rows")):
    with tempfile.TemporaryDirectory(prefix="asky-settings-rows-") as home:
        environment.update(HOME=home, ASKY_ISOLATED_CREDENTIALS="1", CFFIXED_USER_HOME=home, TMPDIR=home + "/",
                           XDG_CACHE_HOME=home, SWIFT_BACKTRACE="enable=no")
        subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", "(zh-Hans)"],
                       env=environment, cwd=root, check=True, timeout=120)
elif "--form-polish" in sys.argv:
    environment.setdefault("ASKY_SCRIPT_IMAGES", str(root / "build"))
    for language in ("zh-Hans", "en", "zh-Hant", "ja", "ko", "de", "fr", "es", "pt"):
        with tempfile.TemporaryDirectory(prefix="asky-layout-") as home:
            environment.update(HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home + "/", ASKY_ISOLATED_CREDENTIALS="1",
                               ASKY_LAYOUT_LANGUAGE=language, SWIFT_BACKTRACE="enable=no")
            subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", f"({language})", "--preview-legacy-material"],
                           env=environment, cwd=home, check=True, timeout=90)
elif "--script-commands" in sys.argv:
    with tempfile.TemporaryDirectory(prefix="asky-script-ui-") as home:
        environment.update(HOME=home, ASKY_ISOLATED_CREDENTIALS="1", CFFIXED_USER_HOME=home, TMPDIR=home + "/", XDG_CACHE_HOME=home,
                           SWIFT_BACKTRACE="enable=no")
        environment.setdefault("ASKY_SCRIPT_IMAGES", str(root / "build"))
        subprocess.run([str(executable), *sys.argv[1:], "-AppleLanguages", "(zh-Hans)"],
                       env=environment, cwd=home, check=True, timeout=90)
else:
    subprocess.run([str(executable), *sys.argv[1:]], env=environment, cwd=root, check=True)
