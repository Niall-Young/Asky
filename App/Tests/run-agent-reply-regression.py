#!/usr/bin/env python3
"""Run the parser and provider suites independently or before the default Debug app regression."""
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
environment = os.environ.copy()
environment.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")

# These Foundation-only suites also run without a Debug app or a window server.
standalone = {
    "--chat-form-parser": ("ChatForm.swift", "ChatFormParserRegression.swift"),
    "--model-provider": ("ModelProviderPreset.swift", "ModelProviderRegression.swift"),
}
selected = standalone.keys() & set(sys.argv[1:])
if selected and set(sys.argv[1:]) - selected:
    sys.exit("Run --chat-form-parser and --model-provider separately from app regression modes.")
for flag, (source, suite) in standalone.items():
    if sys.argv[1:] and flag not in selected:
        continue
    with tempfile.TemporaryDirectory() as directory:
        binary = Path(directory) / Path(suite).stem
        contracts = root / "Packages/KulaCore/Sources/Contracts"
        extra = [contracts / name for name in ("AgentReaction.swift", "AgentReplyProtocol.swift")] if flag == "--chat-form-parser" else []
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-D", "DEBUG",
                        *extra, root / "App/Sources" / source, root / "App/Tests" / suite, "-o", binary],
                       env=environment, cwd=root, check=True)
        subprocess.run([binary], env=isolated_environment(environment), cwd=root, check=True)
if selected:
    sys.exit(0)

derived_data = Path(os.environ.get("ASKY_DERIVED_DATA", root / "build/DerivedData"))
products = derived_data / "Build/Products/Debug"
if not (products / "Search.o").exists():
    sys.exit("Build the Debug app with the README command first.")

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
test_source = "AgentReplyRegression.swift"
if "--parallel-lanes" in sys.argv:
    test_source = "ParallelLanesRegression.swift"
elif "--calendar-stream" in sys.argv:
    test_source = "CalendarStreamRegression.swift"
elif "--avatar" in sys.argv:
    test_source = "AgentAvatarRegression.swift"
elif "--image-gallery" in sys.argv:
    test_source = "ChatImageGalleryRegression.swift"
elif "--share-preview" in sys.argv:
    test_source = "ChatSharePreviewRegression.swift"
elif "--card-catalog" in sys.argv:
    test_source = "ChatCardCatalogRegression.swift"
elif "--link-card" in sys.argv:
    test_source = "ChatLinkCardRegression.swift"
elif "--user-message-collapse" in sys.argv:
    test_source = "UserMessageCollapseRegression.swift"
elif "--transcript-scroll" in sys.argv:
    test_source = "TranscriptScrollRegression.swift"
elif "--composer-model" in sys.argv:
    test_source = "ComposerModelRegression.swift"
test_files = [root / "App/Tests" / test_source]
if test_source == "ComposerModelRegression.swift":
    test_files.append(root / "App/Tests/MenuMorphRegression.swift")
    test_files.append(root / "App/Tests/ComposerImagePreviewRegression.swift")
    test_files.append(root / "App/Tests/PreviewZoomRegression.swift")
if test_source == "ParallelLanesRegression.swift":
    test_files.append(root / "App/Tests/AgentInteractionRegression.swift")
    test_files.append(root / "App/Tests/AgentStreamingRegression.swift")
if test_source == "AgentReplyRegression.swift":
    test_files += [root / "App/Tests/AgentReactionRegression.swift", root / "App/Tests/ApprovalMenuRegression.swift",
                   root / "App/Tests/ChatCardTemplateRegression.swift"]
reused, link_args = built_app_link_args(root, derived_data, products, sources, test_files)
if not reused:
    command += ["-whole-module-optimization"]
if jobs := os.environ.get("ASKY_BUILD_JOBS"):
    command += ["-j", jobs]
command += link_args
artifacts = derived_data / "AgentReplyRegression" if "ASKY_DERIVED_DATA" in os.environ else root / "build"
if test_source == "ChatCardCatalogRegression.swift":
    artifacts = artifacts / "CardCatalog"
elif test_source == "ComposerModelRegression.swift":
    artifacts = artifacts / "ComposerModel"
artifacts.mkdir(parents=True, exist_ok=True)
binary = artifacts / "agent-reply-regression"
command += ["-lsqlite3", "-lcurl", "-o", str(binary)]
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], env=environment, text=True).strip()
command += ["-sdk", sdk]
subprocess.run(command, env=environment, cwd=root, check=True)
bundle = artifacts / "AgentReplyRegression.app/Contents"
(bundle / "MacOS").mkdir(parents=True, exist_ok=True)
(bundle / "Resources").mkdir(exist_ok=True)
copy_core_resources(products, bundle / "Resources")
shutil.copytree(products / "SwiftMath_SwiftMath.bundle", bundle / "Resources/SwiftMath_SwiftMath.bundle", dirs_exist_ok=True)
executable = bundle / "MacOS/AgentReplyRegression"
executable.unlink(missing_ok=True)
shutil.copy2(binary, executable)
shutil.copy2(products / "Asky.app/Contents/Resources/Assets.car", bundle / "Resources/Assets.car")
if test_source == "ChatCardCatalogRegression.swift":
    resources = products / "Asky.app/Contents/Resources"
    shutil.copytree(resources / "zh-Hans.lproj", bundle / "Resources/zh-Hans.lproj", dirs_exist_ok=True)
    shutil.copy2(resources / "AskyNative.icns", bundle / "Resources/AskyNative.icns")
if test_source in ("UserMessageCollapseRegression.swift", "ComposerModelRegression.swift", "AgentAvatarRegression.swift", "CalendarStreamRegression.swift", "ChatSharePreviewRegression.swift"):
    for localization in (products / "Asky.app/Contents/Resources").glob("*.lproj"):
        shutil.copytree(localization, bundle / "Resources" / localization.name, dirs_exist_ok=True)
background = any(flag in sys.argv for flag in ("--offscreen", "--card-catalog", "--composer-model", "--user-message-collapse"))
activation_key = "LSBackgroundOnly" if background else "LSUIElement"
with (bundle / "Info.plist").open("wb") as output:
    plistlib.dump({"CFBundleExecutable": "AgentReplyRegression", "CFBundleIdentifier": "app.asky.reply-regression",
                  "CFBundleName": "AgentReplyRegression", "CFBundlePackageType": "APPL", activation_key: True, "KHSourceRoot": str(root)}, output)
subprocess.run(["codesign", "--force", "--sign", "-", str(bundle.parent)], check=True)
if test_source in ("ComposerModelRegression.swift", "ChatSharePreviewRegression.swift", "UserMessageCollapseRegression.swift",
                    "ParallelLanesRegression.swift"):
    if test_source == "ComposerModelRegression.swift":
        for language in ("zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "pt"):
            with tempfile.TemporaryDirectory(prefix="Asky-Effort-") as home:
                environment.update(ASKY_ISOLATED_CREDENTIALS="1", HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home)
                subprocess.run([str(executable), "--effort-layout", language, "-AppleLanguages", f"({language})"],
                               env=environment, cwd=root, check=True)
    prefix = "Asky-" + Path(test_source).stem + "-"
    with tempfile.TemporaryDirectory(prefix=prefix) as home:
        environment.update(ASKY_ISOLATED_CREDENTIALS="1", HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home)
        subprocess.run([str(executable), *sys.argv[1:]], env=environment, cwd=root, check=True)
else:
    subprocess.run([str(executable), *sys.argv[1:]], env=isolated_environment(environment), cwd=root, check=True)
