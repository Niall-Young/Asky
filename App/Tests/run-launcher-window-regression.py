#!/usr/bin/env python3
"""Compile the actual launcher against the products of the documented Debug build."""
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
derived_data = Path(os.environ.get("ASKY_DERIVED_DATA", str(root / "build/DerivedData")))
products = derived_data / "Build/Products/Debug"
if not (products / "Search.o").exists():
    sys.exit("Build the Debug app with the README command first.")

if "--plugins" in sys.argv:
    with (products / "Asky.app/Contents/Info.plist").open("rb") as plist:
        if not plistlib.load(plist).get("NSBluetoothAlwaysUsageDescription", "").strip():
            sys.exit("The Bluetooth headphones action requires NSBluetoothAlwaysUsageDescription in Asky.app.")

sources = [path for path in sorted((root / "App/Sources").rglob("*.swift"))
           if path.stem != "AskyApp"]
command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
           "-target", platform.machine() + "-apple-macos14.0", "-I", str(products)]
command += ["-external-plugin-path", "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins#/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/bin/swift-plugin-server"]
maps = derived_data / "Build/Intermediates.noindex/GeneratedModuleMaps"
for path in sorted(maps.glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(path)]
for relative in ["swift-cmark/src/include", "swift-cmark/extensions/include"]:
    command += ["-I", str(derived_data / "SourcePackages/checkouts" / relative)]
test_source = ("PluginLauncherRegression.swift" if "--plugins" in sys.argv else
               "ColorPickerRegression.swift" if "--color-picker" in sys.argv else
               "CalculatorHistoryRegression.swift" if "--calculator-history" in sys.argv else
               "LauncherFilterSearchRegression.swift" if "--filter-search" in sys.argv else
               "LauncherFileSearchRegression.swift" if "--file-search" in sys.argv else
               "LauncherFolderRegression.swift" if "--folders" in sys.argv else "LauncherWindowRegression.swift")
if "--apps-and-wm" in sys.argv or "--search-scroll" in sys.argv:
    command += ["-j", os.environ.get("ASKY_BUILD_JOBS", "2")]
if "--menu-scroll" in sys.argv or "--app-menu-widths" in sys.argv:
    test_source = "MoreActionsScrollRegression.swift"
    command += ["-j", "2"]
if "--deep-links" in sys.argv:
    test_source = "LauncherDeepLinkRegression.swift"
    command += ["-j", "2"]
if "--screenshot-annotation" in sys.argv:
    test_source = "ScreenshotAnnotationRegression.swift"
    command += ["-j", os.environ.get("ASKY_BUILD_JOBS", "4")]
if "--window-shadow" in sys.argv:
    test_source = "ScreenshotWindowShadowRegression.swift"
    command += ["-j", "2"]
if "--glass-scope" in sys.argv and "--window-snap" not in sys.argv:
    sys.argv.append("--window-snap")
if "--window-snap" in sys.argv:
    test_source = "WindowSnapRegression.swift"
    command += ["-j", os.environ.get("ASKY_BUILD_JOBS", "2")]
if "--pin-from-clipboard" in sys.argv:
    test_source = "PinFromClipboardRegression.swift"
    command += ["-j", "2"]
if "--command-artwork" in sys.argv:
    test_source = "LauncherCommandArtworkRegression.swift"
    command += ["-j", "4"]
if "--empty-search" in sys.argv:
    test_source = "LauncherEmptySearchRegression.swift"
    command += ["-j", "4"]
if "--window-search" in sys.argv:
    test_source = "WindowSearchRegression.swift"
if "--window-search-live" in sys.argv:
    test_source = "WindowSearchLiveRegression.swift"
if "--calendar" in sys.argv:
    test_source = "CalendarLauncherRegression.swift"
    command += ["-j", "4"]
if "--forms" in sys.argv:
    test_source = "LauncherFormRegression.swift"
    command += ["-j", os.environ.get("ASKY_BUILD_JOBS", "4")]
if "--plugin-ui" in sys.argv:
    test_source = "PluginUIRegression.swift"
    command += ["-j", "4"]
if "--snippets" in sys.argv:
    test_source = "SnippetLauncherRegression.swift"
    command += ["-j", "4"]
if "--browser-history" in sys.argv or "--bookmarks" in sys.argv:
    command += ["-j", os.environ.get("ASKY_BUILD_JOBS", "4")]
    if "--offscreen" not in sys.argv:
        sys.argv.append("--offscreen")
if "--unified-clipboard" in sys.argv:
    command += ["-j", "4"]
if "--quick-actions" in sys.argv:
    test_source = "QuickActionsRegression.swift"
    command += ["-j", os.environ.get("ASKY_BUILD_JOBS", "2")]
if "--menu-search" in sys.argv:
    test_source = "MenuSearchRegression.swift"
test_files = [root / "App/Tests" / test_source]
if test_source in ("WindowSnapRegression.swift", "MoreActionsScrollRegression.swift"):
    test_files.append(root / "App/Tests/OffscreenWindowRenderer.swift")
if test_source == "WindowSnapRegression.swift":
    test_files.append(root / "App/Tests/GlassScopeRegression.swift")
if test_source == "LauncherWindowRegression.swift":
    test_files.append(root / "App/Tests/GlobalPreviewRegression.swift")
    test_files.append(root / "App/Tests/PreviewZoomRegression.swift")
_, link_args = built_app_link_args(root, derived_data, products, sources, test_files)
command += link_args
artifacts = derived_data / "LauncherRegression" if "ASKY_DERIVED_DATA" in os.environ else root / "build"
if "--app-menu-widths" in sys.argv:
    # Localized bundles must not change the fallback language of other launcher tests.
    artifacts = artifacts / "AppMenuWidths"
artifacts.mkdir(parents=True, exist_ok=True)
binary = artifacts / "launcher-window-regression"
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()
command += ["-sdk", sdk]
subprocess.run(command, env=environment, cwd=root, check=True)
bundle = artifacts / "LauncherWindowRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS/LauncherWindowRegression"
executable.unlink(missing_ok=True)
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
if "--glass-scope" in sys.argv or "--pin-from-clipboard" in sys.argv or "--apps-and-wm" in sys.argv or "--deep-links" in sys.argv or "--file-preview" in sys.argv or "--calendar" in sys.argv or "--color-picker" in sys.argv or "--plugin-ui" in sys.argv or "--forms" in sys.argv or "--empty-search" in sys.argv or "--plugins" in sys.argv or "--snippets" in sys.argv or "--quick-actions" in sys.argv:
    for language in ("en", "zh-Hans"):
        source = root / "App/Resources" / (language + ".lproj")
        shutil.copytree(source, bundle / "Resources" / source.name, dirs_exist_ok=True)
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({"CFBundleExecutable": "LauncherWindowRegression", "CFBundleIdentifier": "app.asky.plugin-launcher-regression" if "--plugins" in sys.argv else "app.asky.launcher-window-regression",
                  "CFBundleName": "LauncherWindowRegression", "CFBundlePackageType": "APPL", "LSUIElement": True, "KHSourceRoot": str(root)}, output)
if "--plugin-ui" in sys.argv:
    for example in ("symbols", "bookmarks", "counter", "studio"):
        subprocess.run([root / "PluginSDK/bin/asky-plugin.mjs", "build", root / "examples/plugins" / example], check=True)
    shutil.copytree(products / "Asky.app/Contents/XPCServices", bundle / "XPCServices", dirs_exist_ok=True)
    subprocess.run(["codesign", "--force", "-s", "-", str(bundle.parent)], check=True)
if "--app-menu-widths" in sys.argv:
    languages = ("zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "pt")
    for language in languages:
        source = products / "Asky.app/Contents/Resources" / (language + ".lproj")
        shutil.copytree(source, bundle / "Resources" / source.name, dirs_exist_ok=True)
    for language in languages:
        with tempfile.TemporaryDirectory(prefix="Asky-AppMenu-") as home:
            environment.update(ASKY_ISOLATED_CREDENTIALS="1", HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home,
                               ASKY_MENU_LANGUAGE=language)
            subprocess.run([str(executable), "--app-menu-widths", "-AppleLanguages", f'("{language}")'],
                           env=environment, cwd=root, check=True, timeout=30)
elif ("--pin-from-clipboard" in sys.argv or "--window-shadow" in sys.argv or "--window-snap" in sys.argv or "--deep-links" in sys.argv or "--menu-scroll" in sys.argv
        or "--forms" in sys.argv or "--quick-actions" in sys.argv
        or "--apps-and-wm" in sys.argv or "--search-scroll" in sys.argv
        or ("--offscreen" in sys.argv and ("--file-preview" in sys.argv or "--screenshot-annotation" in sys.argv))):
    with tempfile.TemporaryDirectory(prefix="Asky-Link-") as home:
        environment.update(ASKY_ISOLATED_CREDENTIALS="1", HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home)
        subprocess.run([str(executable), *sys.argv[1:]], env=environment, cwd=root, check=True, timeout=180)
        if "--glass-scope" in sys.argv and "--preview-legacy-material" not in sys.argv:
            subprocess.run([str(executable), *sys.argv[1:], "--preview-legacy-material"],
                           env=environment, cwd=root, check=True, timeout=180)
else:
    subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
