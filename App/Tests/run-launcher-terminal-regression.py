#!/usr/bin/env python3
"""Compile the actual launcher against the products of the documented Debug build."""
import os
import plistlib
import shutil
import platform
from pathlib import Path
from regression_resources import built_app_link_args, copy_core_resources, isolated_environment
import subprocess
import sys

root = Path(__file__).resolve().parents[2]
derived_data = Path(os.environ.get("ASKY_DERIVED_DATA", str(root / "build/DerivedData")))
products = derived_data / "Build/Products/Debug"
if not (products / "Search.o").exists():
    sys.exit("Build the Debug app with the README command first.")

sources = [path for path in sorted((root / "App/Sources").rglob("*.swift"))
           if path.stem not in {"AskyApp", "KulaHereApp"}]
command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
           "-target", platform.machine() + "-apple-macos14.0", "-I", str(products)]
maps = derived_data / "Build/Intermediates.noindex/GeneratedModuleMaps"
for path in sorted(maps.glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(path)]
for relative in ["swift-cmark/src/include", "swift-cmark/extensions/include"]:
    command += ["-I", str(derived_data / "SourcePackages/checkouts" / relative)]
_, link_args = built_app_link_args(root, derived_data, products, sources, [root / "App/Tests/LauncherTerminalRegression.swift"])
command += link_args
binary = root / "build/launcher-terminal-regression"
command += ["-lsqlite3", "-lcurl", "-o", str(binary)]
copy_core_resources(products, binary.parent)
environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()
command += ["-sdk", sdk]
subprocess.run(command, env=environment, cwd=root, check=True)
# The launcher uses asset-catalog icons; a loose executable has no main-bundle assets.
bundle = root / "build/LauncherTerminalRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS/LauncherTerminalRegression"
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({"CFBundleExecutable": "LauncherTerminalRegression",
                  "CFBundleIdentifier": "app.asky.launcher-terminal-regression",
                  "CFBundleName": "LauncherTerminalRegression", "CFBundlePackageType": "APPL",
                  "LSUIElement": True, "KHSourceRoot": str(root)}, output)
subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
