#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export ASKY_DERIVED_DATA="${ASKY_DERIVED_DATA:-$ROOT/build/DerivedData}"

DIAG_DIR="$HOME/Library/Logs/DiagnosticReports"
BEFORE_IPS="$(mktemp)"
AFTER_IPS="$(mktemp)"
trap 'rm -f "$BEFORE_IPS" "$AFTER_IPS"' EXIT

snapshot_ips() {
    if [[ -d "$DIAG_DIR" ]]; then
        find "$DIAG_DIR" -maxdepth 1 -name '*.ips' -print 2>/dev/null | sort
    fi
}

snapshot_ips > "$BEFORE_IPS"

if [[ ! -f "$ASKY_DERIVED_DATA/Build/Products/Debug/Search.o" ]]; then
    echo "==> Debug build products missing; building Asky Debug first..."
    xcodegen generate
    xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath "$ASKY_DERIVED_DATA" build
fi

PASS_COUNT=0
FAIL_COUNT=0
FAILED_SUITES=()

run_suite() {
    local label="$1"
    shift
    echo "==> [$((PASS_COUNT + FAIL_COUNT + 1))] $label"
    if "$@"; then
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "FAIL: $label" >&2
        FAIL_COUNT=$((FAIL_COUNT + 1))
        FAILED_SUITES+=("$label")
    fi
}

# 1. Global GUI Crash Smoke Suite + 4 standalone regression suites
run_suite "GUICrashSmokeRegression" python3 App/Tests/run-gui-crash-smoke.py
run_suite "HotKeyRegression" python3 App/Tests/run-gui-crash-smoke.py --hot-key
run_suite "LauncherSearchFieldRegression" python3 App/Tests/run-gui-crash-smoke.py --launcher-search-field
run_suite "OutsideClickDismissalRegression" python3 App/Tests/run-gui-crash-smoke.py --outside-click-dismissal
run_suite "ReminderBannerRegression" python3 App/Tests/run-gui-crash-smoke.py --reminder-banner

# 2. Agent / Chat / Markdown / Transcript / Composer suites
run_suite "AgentReplyRegression (+Reaction/Approval)" python3 App/Tests/run-agent-reply-regression.py
run_suite "ParallelLanesRegression" python3 App/Tests/run-agent-reply-regression.py --parallel-lanes
run_suite "ChatFormParserRegression" python3 App/Tests/run-agent-reply-regression.py --chat-form-parser
run_suite "ModelProviderRegression" python3 App/Tests/run-agent-reply-regression.py --model-provider
run_suite "CalendarStreamRegression" python3 App/Tests/run-agent-reply-regression.py --calendar-stream
run_suite "AgentAvatarRegression" python3 App/Tests/run-agent-reply-regression.py --avatar
run_suite "ChatImageGalleryRegression" python3 App/Tests/run-agent-reply-regression.py --image-gallery
run_suite "ChatLinkCardRegression" python3 App/Tests/run-agent-reply-regression.py --link-card
run_suite "TranscriptScrollRegression" python3 App/Tests/run-agent-reply-regression.py --transcript-scroll
run_suite "ComposerModelRegression" python3 App/Tests/run-agent-reply-regression.py --composer-model

# 3. Settings suites
run_suite "SettingsRegression" python3 App/Tests/run-settings-regression.py
run_suite "AboutSettingsRegression" python3 App/Tests/run-settings-regression.py --about-page
run_suite "PluginSettingsRegression" python3 App/Tests/run-settings-regression.py --plugin-tabs
run_suite "LocalShortcutsRegression" python3 App/Tests/run-settings-regression.py --local-shortcuts

# 4. Launcher, Screenshot, Window, Plugin UI, Snippets, Calendar, ColorPicker suites
run_suite "LauncherWindowRegression" python3 App/Tests/run-launcher-window-regression.py
run_suite "PluginLauncherRegression" python3 App/Tests/run-launcher-window-regression.py --plugins
run_suite "ColorPickerRegression" python3 App/Tests/run-launcher-window-regression.py --color-picker
run_suite "CalculatorHistoryRegression" python3 App/Tests/run-launcher-window-regression.py --calculator-history
run_suite "LauncherFilterSearchRegression" python3 App/Tests/run-launcher-window-regression.py --filter-search
run_suite "LauncherFileSearchRegression" python3 App/Tests/run-launcher-window-regression.py --file-search
run_suite "LauncherFolderRegression" python3 App/Tests/run-launcher-window-regression.py --folders
run_suite "ScreenshotAnnotationRegression" python3 App/Tests/run-launcher-window-regression.py --screenshot-annotation
run_suite "WindowSnapRegression" python3 App/Tests/run-launcher-window-regression.py --window-snap
run_suite "LauncherCommandArtworkRegression" python3 App/Tests/run-launcher-window-regression.py --command-artwork
run_suite "LauncherEmptySearchRegression" python3 App/Tests/run-launcher-window-regression.py --empty-search
run_suite "WindowSearchRegression" python3 App/Tests/run-launcher-window-regression.py --window-search
run_suite "WindowSearchLiveRegression" python3 App/Tests/run-launcher-window-regression.py --window-search-live
run_suite "CalendarLauncherRegression" python3 App/Tests/run-launcher-window-regression.py --calendar
run_suite "LauncherFormRegression" python3 App/Tests/run-launcher-window-regression.py --forms
run_suite "PluginUIRegression" python3 App/Tests/run-launcher-window-regression.py --plugin-ui
run_suite "SnippetLauncherRegression" python3 App/Tests/run-launcher-window-regression.py --snippets
run_suite "QuickActionsRegression" python3 App/Tests/run-launcher-window-regression.py --quick-actions
run_suite "MenuSearchRegression" python3 App/Tests/run-launcher-window-regression.py --menu-search

# 5. Core app workflows (Notepad, Clipboard, Quicklinks, Backup, Language, Quit, Energy, Plugins)
run_suite "NotepadRegression" python3 App/Tests/run-notepad-regression.py
run_suite "ClipboardRegression" python3 App/Tests/run-clipboard-regression.py
run_suite "QuicklinksRegression" python3 App/Tests/run-quicklinks-regression.py
run_suite "ConfigurationBackupRegression" python3 App/Tests/run-configuration-backup-regression.py
run_suite "ApplicationLanguageRegression" python3 App/Tests/run-application-language-regression.py
run_suite "ApplicationTerminationRegression" python3 App/Tests/run-application-termination-regression.py
run_suite "QuitAskyRegression" python3 App/Tests/run-quit-asky-regression.py
run_suite "LauncherCalculationRegression" python3 App/Tests/run-launcher-calculation-regression.py
run_suite "LauncherTerminalRegression" python3 App/Tests/run-launcher-terminal-regression.py
run_suite "EnergyWakeupsRegression" python3 App/Tests/run-energy-wakeups-regression.py
run_suite "PluginRuntimeRegression" bash App/Tests/run-plugin-runtime-regression.sh

snapshot_ips > "$AFTER_IPS"
NEW_IPS="$(comm -13 "$BEFORE_IPS" "$AFTER_IPS" || true)"

echo "========================================="
echo "GUI Regression Summary: PASS=$PASS_COUNT FAIL=$FAIL_COUNT"
if [[ -n "$NEW_IPS" ]]; then
    echo "ERROR: New crash report(s) detected in $DIAG_DIR:" >&2
    echo "$NEW_IPS" >&2
    exit 1
fi
if [[ "$FAIL_COUNT" -ne 0 ]]; then
    echo "Failed suites:" >&2
    printf '  - %s\n' "${FAILED_SUITES[@]}" >&2
    exit 1
fi
echo "PASS: All $PASS_COUNT GUI regression suites passed with 0 new DiagnosticReports crashes."
