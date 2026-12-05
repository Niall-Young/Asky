#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  if [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]] && [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  fi
fi

python3 "$ROOT/scripts/check-repo-rules.py"
python3 "$ROOT/scripts/test-repo-rules.py"

(cd "$ROOT/MCPBridge" && swift build)
(cd "$ROOT/Packages/KulaCore" && swift test)

if [[ "${1:-}" == "--app" ]]; then
  (cd "$ROOT" && xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build)
fi
