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
PRODUCTS = DERIVED / "Build/Products/Debug"
SHARED = ROOT / "Packages/KulaCore/Sources/asky-stress"


def build():
    cache = ROOT / "build/stress-runner"
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / "build.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return compile_bundle(cache)


def compile_bundle(cache):
    if not (PRODUCTS / "Search.o").exists():
        sys.exit("Build Asky Debug in build/DerivedData first (see README).")
    developer = Path(os.environ["DEVELOPER_DIR"]) / "Platforms/MacOSX.platform/Developer"
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    command = ["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-whole-module-optimization", "-Onone", "-num-threads", "6",
               "-target", platform.machine() + "-apple-macos26.0", "-I", str(PRODUCTS), "-sdk", sdk,
               "-external-plugin-path", f"{developer}/usr/lib/swift/host/plugins#{developer}/usr/bin/swift-plugin-server"]
    maps = sorted((DERIVED / "Build/Intermediates.noindex/GeneratedModuleMaps").glob("*.modulemap"))
    for path in maps:
        command += ["-Xcc", "-fmodule-map-file=" + str(path)]
    for folder in ["src", "extensions"]:
        command += ["-I", str(DERIVED / "SourcePackages/checkouts/swift-cmark" / folder / "include")]
    inputs = [p for p in sorted((ROOT / "App/Sources").rglob("*.swift")) if p.stem != "AskyApp"]
    inputs += sorted(Path(__file__).parent.glob("*.swift"))
    inputs += [SHARED / name for name in ("StressMetrics.swift", "StressFixtures.swift", "StressForms.swift")]
    inputs += sorted(PRODUCTS.glob("*.o"))
    resources = [PRODUCTS / "Asky.app/Contents/Resources/Assets.car", PRODUCTS / "KulaCore_Contracts.bundle",
                 PRODUCTS / "SwiftMath_SwiftMath.bundle"]
    # Cache only the build artifact. Each invocation copies it to a private run directory.
    bundle = cache / "Stress.app"
    binary = bundle / "Contents/MacOS/Stress"
    stamp = cache / "fingerprint"
    fingerprint = hashlib.sha256(repr(command).encode())
    for p in inputs + maps + resources + [Path(__file__)]:
        fingerprint.update(f"{p}:{p.stat().st_size}:{p.stat().st_mtime_ns}".encode())
    if stamp.exists() and stamp.read_text() == fingerprint.hexdigest() and binary.exists():
        return bundle
    if stamp.exists():
        stamp.unlink()
    if bundle.exists():
        shutil.rmtree(bundle)
    binary.parent.mkdir(parents=True)
    command += [str(p) for p in inputs] + ["-lsqlite3", "-lcurl", "-o", str(binary)]
    subprocess.run(command, check=True, cwd=ROOT)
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
