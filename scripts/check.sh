#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  if [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]] && [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  fi
fi

python3 "$ROOT/scripts/check-repo-rules.py"
# Enforce strict SQLite/hotpath and localization code-health ratchets.
# NOTE: Append `--category subprocess-and-boundaries` once `swarm/sys-security` merges the ExternalMCPTransport.swift:147 fix.
python3 "$ROOT/scripts/check-code-health.py" --category sqlite-and-hotpaths --category localization --strict
python3 "$ROOT/scripts/generate-plugin-icons.py" --check
python3 "$ROOT/scripts/test-repo-rules.py"
python3 "$ROOT/scripts/test-review-diff.py"
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  python3 "$ROOT/scripts/review-diff.py" --skip-repo-rules
fi

(cd "$ROOT/MCPBridge" && swift build)
(cd "$ROOT/Packages/KulaCore" && ASKY_SKIP_STRESS_BUILD=1 swift test)

if [[ "${1:-}" == "--app" ]]; then
  (cd "$ROOT" && xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build)
  "$ROOT/scripts/open-debug.sh" --verify
fi
