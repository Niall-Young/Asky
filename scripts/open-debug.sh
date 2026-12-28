#!/bin/bash
# 打开本地 Debug 构建的 Asky.app。传入 --build 时先构建最新代码。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/DerivedData/Build/Products/Debug/Asky.app"

# A valid ad-hoc signature still fails the login Keychain's app and team checks.
requirement='identifier "app.kulahere.KulaHere.Debug" and info[CFBundleIdentifier] = "app.kulahere.KulaHere.Debug" and anchor apple generic and certificate leaf[subject.OU] = "V8GVW783CK" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
verify_debug() {
    if ! /usr/bin/codesign --verify --deep --strict -R="$requirement" "$1"; then
        echo "Asky Debug requires the project's Developer ID signature. Rebuild with scripts/open-debug.sh --build." >&2
        exit 1
    fi
}

if [[ "${1:-}" == "--verify" ]]; then
    verify_debug "$APP"
    exit 0
fi

if [[ "${1:-}" == "--build" || ! -d "$APP" ]]; then
    # A pre-migration project still builds and signs the retired Safari target.
    if [[ ! -f "$ROOT/Asky.xcodeproj/project.pbxproj" || "$ROOT/project.yml" -nt "$ROOT/Asky.xcodeproj/project.pbxproj" ]]; then
        (cd "$ROOT" && xcodegen generate)
    fi
    DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" xcodebuild \
        -project "$ROOT/Asky.xcodeproj" \
        -scheme Asky \
        -configuration Debug \
        -derivedDataPath "$ROOT/build/DerivedData" \
        -skipPackageUpdates \
        build
fi

# Validate the replacement before stopping the current app.
verify_debug "$APP"

# Match the executable path exactly, including when both Debug and Release are open.
debug_pid() {
    ps -axo pid=,comm= | awk -v exe="$APP/Contents/MacOS/Asky" '{ pid=$1; sub(/^ *[0-9]+ +/, ""); if ($0 == exe) print pid }'
}
pid="$(debug_pid | head -n 1)"
if [[ -n "$pid" && "${1:-}" == "--build" ]]; then
    kill -TERM "$pid"
    for ((i=0; i<50; i++)); do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then exit 1; fi
    pid=""
fi
if [[ -n "$pid" ]]; then
    verify_debug "$pid"
    osascript -l JavaScript -e "ObjC.import('AppKit'); $.NSRunningApplication.runningApplicationWithProcessIdentifier($pid).activateWithOptions(2)"
else
    # Never add -j (launch hidden). For a background launch use -g alone with -n.
    open -n "$APP"
fi
