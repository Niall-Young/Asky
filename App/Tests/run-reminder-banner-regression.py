#!/usr/bin/env python3
"""Link the Debug app's objects into a headless ReminderBanner dismissal and reflow regression."""
from __future__ import annotations

import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys

from regression_resources import copy_core_resources, isolated_environment

root = Path(__file__).resolve().parents[2]
derived = Path(os.environ.get("ASKY_DERIVED_DATA", root / "build/DerivedData")).resolve()
products = derived / "Build/Products/Debug"
intermediates = derived / "Build/Intermediates.noindex"
arch = platform.machine()
objects = intermediates / "Asky.build/Debug/Asky.build/Objects-normal" / arch
links = objects / "Asky.LinkFileList"
if not links.exists() or not (products / "Asky.app").exists():
    raise SystemExit("Build the Debug app with the README command first.")

environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()

artifacts = derived / "ReminderBannerRegression" if "ASKY_DERIVED_DATA" in os.environ else root / "build"
artifacts.mkdir(parents=True, exist_ok=True)
binary = artifacts / "reminder-banner-regression"

command = [
    "xcrun",
    "swiftc",
    "-parse-as-library",
    "-swift-version",
    "6",
    "-D",
    "DEBUG",
    "-sdk",
    sdk,
    "-target",
    f"{arch}-apple-macos14.0",
    "-I",
    str(products),
    "-I",
    str(objects),
]
for module in sorted((intermediates / "GeneratedModuleMaps").glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(module)]
for rel in ("src/include", "extensions/include"):
    command += ["-I", str(derived / "SourcePackages/checkouts/swift-cmark" / rel)]

command += [str(root / "App/Tests/ReminderBannerRegression.swift")]
command += [line for line in links.read_text(encoding="utf-8").splitlines() if Path(line).name != "AskyApp.o"]
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
subprocess.run(command, env=environment, cwd=root, check=True)

bundle = artifacts / "ReminderBannerRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
executable = bundle / "MacOS/ReminderBannerRegression"
executable.unlink(missing_ok=True)
shutil.copy2(binary, executable)
assets_car = products / "Asky.app/Contents/Resources/Assets.car"
if assets_car.exists():
    shutil.copy2(assets_car, bundle / "Resources/Assets.car")
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump(
        {
            "CFBundleExecutable": "ReminderBannerRegression",
            "CFBundleIdentifier": "app.asky.reminder-banner-regression",
            "CFBundleName": "ReminderBannerRegression",
            "CFBundlePackageType": "APPL",
            "LSUIElement": True,
        },
        output,
    )
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle.parent)], env=environment, cwd=root, check=True)
subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
