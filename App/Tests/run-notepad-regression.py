#!/usr/bin/env python3
"""Compile and run the offscreen Notepad native regression against Debug build products."""
import os
import platform
from pathlib import Path
from regression_resources import copy_core_resources, isolated_environment
import subprocess
import sys
import plistlib
import shutil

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

# Reuse a fresh Debug build just like the energy regression. Retain source
# compilation when iterating on edits that have not been built in Xcode.
objects = derived_data / "Build/Intermediates.noindex/Asky.build/Debug/Asky.build/Objects-normal" / platform.machine()
links = objects / "Asky.LinkFileList"
app = products / "Asky.app/Contents/MacOS/Asky"
if links.exists() and app.exists() and all(path.stat().st_mtime <= app.stat().st_mtime for path in sources):
    command += ["-D", "ASKY_TEST_BUILT_APP", "-I", str(objects)]
    command += [path for path in links.read_text().splitlines() if Path(path).name != "AskyApp.o"]
else:
    command += ["-whole-module-optimization"]
    command += [str(path) for path in sources]
    command += [str(path) for path in sorted(products.glob("*.o"))]
command += [str(root / "App/Tests/NotepadRegression.swift")]

artifacts = derived_data / "NotepadRegression" if "ASKY_DERIVED_DATA" in os.environ else root / "build"
artifacts.mkdir(parents=True, exist_ok=True)
binary = artifacts / "notepad-regression"
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
subprocess.run(command, env=environment, cwd=root, check=True)

bundle = artifacts / "NotepadRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS/NotepadRegression"
executable.unlink(missing_ok=True)
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
for localization in (products / "Asky.app/Contents/Resources").glob("*.lproj"):
    shutil.copytree(localization, bundle / "Resources" / localization.name, dirs_exist_ok=True)
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({
        "CFBundleExecutable": "NotepadRegression",
        "CFBundleIdentifier": "app.asky.notepad-regression",
        "CFBundleName": "NotepadRegression",
        "CFBundleDevelopmentRegion": "zh-Hans",
        "CFBundlePackageType": "APPL",
        "LSUIElement": True,
    }, output)
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle.parent)], check=True)
subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
