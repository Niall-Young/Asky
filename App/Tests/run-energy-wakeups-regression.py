#!/usr/bin/env python3
"""Link the Debug app's objects into a headless test, replacing only its entry point."""
import os
import platform
from pathlib import Path
import subprocess
from regression_resources import isolated_environment

root = Path(__file__).resolve().parents[2]
derived = Path(os.environ.get("ASKY_DERIVED_DATA", root / "build/DerivedData")).resolve()
products = derived / "Build/Products/Debug"
intermediates = derived / "Build/Intermediates.noindex"
arch = platform.machine()
objects = intermediates / "Asky.build/Debug/Asky.build/Objects-normal" / arch
links = objects / "Asky.LinkFileList"
if not links.exists():
    raise SystemExit("Build the Debug app first.")

os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
binary = derived / "energy-wakeups-regression"
command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-sdk", sdk,
           "-target", arch + "-apple-macos14.0", "-I", products, "-I", objects]
for module in (intermediates / "GeneratedModuleMaps").glob("*.modulemap"):
    command += ["-Xcc", "-fmodule-map-file=" + str(module)]
for path in ["src/include", "extensions/include"]:
    command += ["-I", derived / "SourcePackages/checkouts/swift-cmark" / path]
command += [root / "App/Tests/EnergyWakeupsRegression.swift"]
command += [path for path in links.read_text().splitlines() if Path(path).name != "AskyApp.o"]
command += ["-lsqlite3", "-lcurl", "-lxml2", "-o", binary]
subprocess.run(command, cwd=root, check=True)
subprocess.run([binary], env=isolated_environment(), cwd=root, check=True)
