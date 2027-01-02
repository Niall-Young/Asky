#!/usr/bin/env python3
"""Compile and run GUICrashSmokeRegression (and standalone regression suites) against Debug build products."""
import os
import platform
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path
from regression_resources import copy_core_resources, isolated_environment

root = Path(__file__).resolve().parents[2]
derived_data = Path(os.environ.get("ASKY_DERIVED_DATA", str(root / "build/DerivedData")))
products = derived_data / "Build/Products/Debug"
if not (products / "Search.o").exists():
    sys.exit("Build the Debug app with xcodebuild first.")

environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()

mode = "gui-crash-smoke"
for flag, name in [
    ("--reminder-banner", "reminder-banner"),
    ("--hot-key", "hot-key"),
    ("--launcher-search-field", "launcher-search-field"),
    ("--outside-click-dismissal", "outside-click-dismissal"),
]:
    if flag in sys.argv:
        mode = name
        break

base_flags = [
    "xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
    "-sdk", sdk, "-target", platform.machine() + "-apple-macos14.0",
]

if mode == "hot-key":
    binary = root / "build/hot-key-regression"
    cmd = base_flags + [
        str(root / "App/Sources/HotKey.swift"),
        str(root / "App/Tests/HotKeyRegression.swift"),
        "-o", str(binary),
    ]
    subprocess.run(cmd, env=environment, cwd=root, check=True)
    subprocess.run([str(binary)], env=isolated_environment(environment), cwd=root, check=True)
    sys.exit(0)

# Full app-linked suites: GUICrashSmokeRegression, ReminderBannerRegression, LauncherSearchFieldRegression, OutsideClickDismissalRegression
test_map = {
    "gui-crash-smoke": ("GUICrashSmokeRegression.swift", "GUICrashSmokeRegression", "gui-crash-smoke-regression"),
    "reminder-banner": ("ReminderBannerRegression.swift", "ReminderBannerRegression", "reminder-banner-regression"),
    "launcher-search-field": ("LauncherSearchFieldRegression.swift", "LauncherSearchFieldRegression", "launcher-search-field-regression"),
    "outside-click-dismissal": ("OutsideClickDismissalRegression.swift", "OutsideClickDismissalRegression", "outside-click-dismissal-regression"),
}
test_file, app_name, binary_name = test_map[mode]
sources = [path for path in sorted((root / "App/Sources").rglob("*.swift"))
           if path.stem != "AskyApp"]
command = base_flags + [
    "-I", str(products),
    "-external-plugin-path",
    "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins#/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/bin/swift-plugin-server",
]
maps = derived_data / "Build/Intermediates.noindex/GeneratedModuleMaps"
for path in sorted(maps.glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(path)]
for relative in ["swift-cmark/src/include", "swift-cmark/extensions/include"]:
    command += ["-I", str(derived_data / "SourcePackages/checkouts" / relative)]

objects = derived_data / "Build/Intermediates.noindex/Asky.build/Debug/Asky.build/Objects-normal" / platform.machine()
links = objects / "Asky.LinkFileList"
app = products / "Asky.app/Contents/MacOS/Asky"
use_built_app = links.exists() and app.exists() and all(
    path.stat().st_mtime <= app.stat().st_mtime for path in sources
)

if mode == "reminder-banner":
    if use_built_app:
        test_path = root / "App/Tests/ReminderBannerRegression.swift"
    else:
        staged = root / "build/ReminderBannerRegressionStaged.swift"
        staged.parent.mkdir(parents=True, exist_ok=True)
        text = (root / "App/Tests/ReminderBannerRegression.swift").read_text(encoding="utf-8")
        staged.write_text(text.replace("@testable import Asky\n", ""), encoding="utf-8")
        test_path = staged
elif mode in ("launcher-search-field", "outside-click-dismissal"):
    if use_built_app:
        staged = root / f"build/{app_name}Staged.swift"
        staged.parent.mkdir(parents=True, exist_ok=True)
        text = (root / "App/Tests" / test_file).read_text(encoding="utf-8")
        staged.write_text("@testable import Asky\n" + text, encoding="utf-8")
        test_path = staged
    else:
        test_path = root / "App/Tests" / test_file
else:
    test_path = root / "App/Tests" / test_file

if use_built_app:
    command += ["-D", "ASKY_TEST_BUILT_APP", "-I", str(objects)]
    command += [path for path in links.read_text().splitlines() if Path(path).name != "AskyApp.o"]
else:
    command += [str(path) for path in sources]
    command += [str(path) for path in sorted(products.glob("*.o"))]
command += [str(test_path)]
binary = root / "build" / binary_name
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
subprocess.run(command, env=environment, cwd=root, check=True)

bundle = root / "build" / f"{app_name}.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS" / app_name
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
shutil.copy2(products / "Asky.app/Contents/Resources/AskyNative.icns", bundle / "Resources/AskyNative.icns")
for localization in (products / "Asky.app/Contents/Resources").glob("*.lproj"):
    shutil.copytree(localization, bundle / "Resources" / localization.name, dirs_exist_ok=True)
for res_bundle in (products / "Asky.app/Contents/Resources").glob("*.bundle"):
    shutil.copytree(res_bundle, bundle / "Resources" / res_bundle.name, dirs_exist_ok=True)
with (products / "Asky.app/Contents/Info.plist").open("rb") as source_plist:
    app_info = plistlib.load(source_plist)
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({
        "CFBundleExecutable": app_name,
        "CFBundleIdentifier": f"app.asky.{binary_name}",
        "CFBundleName": app_name,
        "CFBundleIconFile": "AskyNative",
        "CFBundleIconName": "AskyNative",
        "CFBundleShortVersionString": app_info.get("CFBundleShortVersionString", "0.1.0"),
        "CFBundleVersion": app_info.get("CFBundleVersion", "1"),
        "CFBundleDevelopmentRegion": "zh-Hans",
        "CFBundlePackageType": "APPL",
        "LSUIElement": True,
    }, output)
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle.parent)], check=True)
subprocess.run([str(executable)], env=isolated_environment(environment), cwd=root, check=True)
