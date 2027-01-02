#!/usr/bin/env python3
"""Compile and run the ConfigurationBackup App-layer regression against Debug build products."""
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

environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()

sources = [path for path in sorted((root / "App/Sources").rglob("*.swift"))
           if path.stem != "AskyApp"]
command = [
    "xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
    "-sdk", sdk, "-target", platform.machine() + "-apple-macos14.0", "-I", str(products),
    "-external-plugin-path",
    "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins#/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/bin/swift-plugin-server",
]
maps = derived_data / "Build/Intermediates.noindex/GeneratedModuleMaps"
for path in sorted(maps.glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(path)]
for relative in ["swift-cmark/src/include", "swift-cmark/extensions/include"]:
    command += ["-I", str(derived_data / "SourcePackages/checkouts" / relative)]

reused, link_args = built_app_link_args(root, derived_data, products, sources, [root / "App/Tests/ConfigurationBackupRegression.swift"])
if reused:
    command += link_args
else:
    snapshot = tempfile.TemporaryDirectory(prefix="asky-backup-sources-")
    snapshot_root = Path(snapshot.name)
    for path in sources:
        rel = path.relative_to(root / "App/Sources")
        dest = snapshot_root / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, dest)
    shutil.copy2(root / "App/Tests/ConfigurationBackupRegression.swift", snapshot_root / "ConfigurationBackupRegression.swift")
    command += [str(snapshot_root / path.relative_to(root / "App/Sources")) for path in sources]
    command += [str(snapshot_root / "ConfigurationBackupRegression.swift")]
    command += [str(path) for path in sorted(products.glob("*.o"))]

artifacts = derived_data / "LauncherRegression" if "ASKY_DERIVED_DATA" in os.environ else root / "build"
artifacts.mkdir(parents=True, exist_ok=True)
binary = artifacts / "configuration-backup-regression"
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
subprocess.run(command, env=environment, cwd=root, check=True)

bundle = artifacts / "ConfigurationBackupRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS/ConfigurationBackupRegression"
executable.unlink(missing_ok=True)
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
for localization in (products / "Asky.app/Contents/Resources").glob("*.lproj"):
    shutil.copytree(localization, bundle / "Resources" / localization.name, dirs_exist_ok=True)
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({
        "CFBundleExecutable": "ConfigurationBackupRegression",
        "CFBundleIdentifier": "app.asky.configuration-backup-regression",
        "CFBundleName": "ConfigurationBackupRegression",
        "CFBundleDevelopmentRegion": "zh-Hans",
        "CFBundlePackageType": "APPL",
        "LSUIElement": True,
    }, output)
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle.parent)], check=True)
subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
