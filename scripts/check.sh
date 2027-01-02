#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  if [[ "$(xcode-select -p 2>/dev/null || true)" == "/Library/Developer/CommandLineTools" ]] && [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  fi
fi

JOBS="${ASKY_BUILD_JOBS:-4}"
python3 "$ROOT/scripts/check-repo-rules.py"
# Enforce strict subprocess/boundaries, SQLite/hotpath, and localization code-health ratchets.
python3 "$ROOT/scripts/check-code-health.py" --category subprocess-and-boundaries --category sqlite-and-hotpaths --category localization --strict
python3 "$ROOT/scripts/generate-plugin-icons.py" --check
python3 "$ROOT/scripts/test-repo-rules.py"
python3 -m unittest discover -s "$ROOT/scripts/tests"
python3 "$ROOT/scripts/test-review-diff.py"
python3 "$ROOT/scripts/check-code-health.py" --fail-on-high
if git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  python3 "$ROOT/scripts/review-diff.py" --skip-repo-rules
fi

(cd "$ROOT/MCPBridge" && swift build --jobs "$JOBS" -Xswiftc "-j$JOBS")
(
  cd "$ROOT/Packages/KulaCore"
  # --jobs caps compilation only. Swift Testing can otherwise run all suites at once.
  set -- --jobs "$JOBS" -Xswiftc "-j$JOBS"
  if [[ "${ASKY_SERIAL_TESTS:-0}" == 1 ]]; then set -- "$@" --no-parallel; fi
  test_home="$(mktemp -d "${TMPDIR:-/tmp}/asky-core.XXXXXXXX")"
  trap 'rm -rf "$test_home"' EXIT
  HOME="$test_home" CFFIXED_USER_HOME="$test_home" TMPDIR="$test_home/" XDG_CACHE_HOME="$test_home" \
    ASKY_ISOLATED_CREDENTIALS=1 ASKY_SKIP_STRESS_BUILD=1 swift test "$@"
)

if [[ "${1:-}" == "--app" ]]; then
  (cd "$ROOT" && xcodegen generate && xcodebuild -jobs "$JOBS" -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build)
  "$ROOT/scripts/open-debug.sh" --verify
  python3 "$ROOT/App/Tests/check-localization.py"
  python3 "$ROOT/App/Tests/run-launcher-window-regression.py" --glass-scope
  python3 "$ROOT/App/Tests/run-launcher-window-regression.py" --search-scroll
  python3 "$ROOT/App/Tests/run-launcher-window-regression.py" --forms
  python3 "$ROOT/App/Tests/run-settings-regression.py" --script-commands
  python3 "$ROOT/App/Tests/run-settings-regression.py" --form-polish
  python3 "$ROOT/App/Tests/run-settings-regression.py" --action-menus --preview-legacy-material
  python3 "$ROOT/App/Tests/run-launcher-window-regression.py" --menu-scroll
  python3 "$ROOT/App/Tests/run-agent-reply-regression.py" --protocol-tags
  # Runtime E36 contracts need the signed app's modules and asset catalog. Never open a window.
  python3 "$ROOT/App/Tests/run-agent-reply-regression.py" --card-templates
  python3 "$ROOT/App/Tests/run-agent-reply-regression.py" --card-catalog
fi
