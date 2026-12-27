"""Build an ad-hoc UI agent without modifying or launching Asky.app."""
import hashlib
import fcntl
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[3]
DERIVED = ROOT / "build/DerivedData"
SHARED = ROOT / "Packages/KulaCore/Sources/asky-stress"


def build(configuration="Debug"):
    cache = ROOT / "build/stress-runner" / configuration
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / "build.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return compile_bundle(cache, configuration)


def compile_bundle(cache, configuration):
    products = DERIVED / "Build/Products" / configuration
    optimization = "-O" if configuration == "Release" else "-Onone"
    if not (products / "Search.o").exists():
        sys.exit(f"Build Asky {configuration} in build/DerivedData first (see README).")
    developer = Path(os.environ["DEVELOPER_DIR"]) / "Platforms/MacOSX.platform/Developer"
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-whole-module-optimization", optimization,
               "-D", "ASKY_UI_STRESS", "-num-threads", "2", "-j2",
               "-target", platform.machine() + "-apple-macos26.0", "-I", str(products), "-sdk", sdk,
               "-external-plugin-path", f"{developer}/usr/lib/swift/host/plugins#{developer}/usr/bin/swift-plugin-server"]
    maps = sorted((DERIVED / "Build/Intermediates.noindex/GeneratedModuleMaps").glob("*.modulemap"))
    for path in maps:
        command += ["-Xcc", "-fmodule-map-file=" + str(path)]
    for folder in ["src", "extensions"]:
        command += ["-I", str(DERIVED / "SourcePackages/checkouts/swift-cmark" / folder / "include")]
    inputs = [p for p in sorted((ROOT / "App/Sources").rglob("*.swift")) if p.stem != "AskyApp"]
    if configuration == "Release":
        # The voice suite needs @testable ToolService, unavailable in signed Release builds.
        inputs += [Path(__file__).parent / name for name in ("AppStress.swift", "InteractionStress.swift")]
        inputs.append(SHARED / "StressMetrics.swift")
    else:
        inputs += sorted(Path(__file__).parent.glob("*.swift"))
        inputs += [SHARED / name for name in ("StressMetrics.swift", "StressFixtures.swift", "StressForms.swift")]
    inputs += sorted(products.glob("*.o"))
    resources = [products / "Asky.app/Contents/Resources/Assets.car", products / "KulaCore_Contracts.bundle",
                 products / "SwiftMath_SwiftMath.bundle"]
    if configuration == "Debug":
        command += ["-D", "DEBUG"]
    resources += sorted((products / "Asky.app/Contents/Resources").glob("*.lproj"))
    resources += [products / "Asky.app/Contents/Resources/ThirdParty"]
    # Cache only the build artifact. Each invocation copies it to a private run directory.
    bundle = cache / "Stress.app"
    binary = bundle / "Contents/MacOS/Stress"
    stamp = cache / "fingerprint"
    fingerprint = hashlib.sha256(repr(command).encode())
    helpers = [products / "asky-ocr"] if configuration == "Debug" and os.getenv("ASKY_VISUAL_STRESS") == "1" else []
    for p in inputs + maps + resources + helpers + [Path(__file__)]:
        fingerprint.update(f"{p}:{p.stat().st_size}:{p.stat().st_mtime_ns}".encode())
    if stamp.exists() and stamp.read_text() == fingerprint.hexdigest() and binary.exists():
        return bundle
    if stamp.exists():
        stamp.unlink()
    if bundle.exists():
        shutil.rmtree(bundle)
    binary.parent.mkdir(parents=True)
    command += [str(p) for p in inputs] + ["-lsqlite3", "-lcurl", "-lxml2", "-o", str(binary)]
    subprocess.run(command, check=True, cwd=ROOT)
    for helper in helpers:
        shutil.copy2(helper, binary.parent / helper.name)
    dest = bundle / "Contents/Resources"
    dest.mkdir()
    for p in resources:
        (shutil.copytree if p.is_dir() else shutil.copy2)(p, dest / p.name)
    with (bundle / "Contents/Info.plist").open("wb") as file:
        plistlib.dump(dict(CFBundleExecutable="Stress", CFBundleIdentifier="app.asky.stress",
                          CFBundleName="Stress", CFBundlePackageType="APPL", LSUIElement=True), file)
    subprocess.run(["codesign", "--force", "--sign", "-", str(bundle)], check=True)
    stamp.write_text(fingerprint.hexdigest())
    return bundle


if __name__ == "__main__":
    print(build())
