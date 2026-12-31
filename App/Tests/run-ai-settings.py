#!/usr/bin/env python3
"""Check the Ask AI command, data sources and secure editor in isolated, never-visible windows."""
import os
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from regression_resources import built_app_link_args, copy_core_resources

root = Path(__file__).resolve().parents[2]
derived = Path(os.environ.get("ASKY_DERIVED_DATA", root / "build/DerivedData"))
products = derived / "Build/Products/Debug"
resources = products / "Asky.app/Contents/Resources"
os.environ.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
sources = [path for path in (root / "App/Sources").rglob("*.swift") if path.stem != "AskyApp"]
tests = [root / "App/Tests" / name for name in (
    "AISettingsRegression.swift", "OffscreenWindowRenderer.swift", "SettingsActivityRegression.swift",
    "QuickBURegression.swift",
)]
reused, args = built_app_link_args(derived, derived, products, sources, tests)
if not reused:
    sys.exit("Build the current signed Debug app first.")
command = ["xcrun", "swiftc", "-j2", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
           "-sdk", sdk, "-target", platform.machine() + "-apple-macos14.0", "-I", str(products)]
for path in sorted((derived / "Build/Intermediates.noindex/GeneratedModuleMaps").glob("*.modulemap")):
    command += ["-Xcc", "-fmodule-map-file=" + str(path)]
for include in ["src/include", "extensions/include"]:
    command += ["-I", str(derived / "SourcePackages/checkouts/swift-cmark" / include)]
with tempfile.TemporaryDirectory(prefix="asky-ai-settings-", dir=derived) as home:
    bundle = Path(home) / "AISettings.app/Contents"
    executable = bundle / "MacOS/AISettings"
    executable.parent.mkdir(parents=True)
    subprocess.run(command + args + ["-lsqlite3", "-lcurl", "-lxml2", "-o", executable], check=True)
    copy_core_resources(products, bundle / "Resources")
    for name in ("Assets.car", "AskyNative.icns"):
        shutil.copy2(resources / name, bundle / "Resources" / name)
    for language in resources.glob("*.lproj"):
        shutil.copytree(language, bundle / "Resources" / language.name)
    info = plistlib.loads((resources.parent / "Info.plist").read_bytes())
    (bundle / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleExecutable=executable.name, CFBundleIdentifier="app.asky.ai-settings-regression",
        CFBundleName=executable.name, CFBundlePackageType="APPL", CFBundleDevelopmentRegion="zh-Hans",
        CFBundleShortVersionString=info["CFBundleShortVersionString"], CFBundleIconName="AskyNative",
        CFBundleIconFile="AskyNative", LSUIElement=True)))
    subprocess.run(["codesign", "--force", "--sign", "-", bundle.parent], check=True)
    env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home + "/", XDG_CACHE_HOME=home,
               ASKY_ISOLATED_CREDENTIALS="1", SWIFT_BACKTRACE="enable=no")
    subprocess.run([executable, "-AppleLanguages", "(zh-Hans)"], cwd=home, env=env, check=True, timeout=180)
