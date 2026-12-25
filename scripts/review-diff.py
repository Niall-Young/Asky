#!/usr/bin/env python3
"""Diff-aware code review gate and regression test router for Asky.

Combines:
1. Full static repository invariants via scripts/check-repo-rules.py.
2. Zero-new-missing-localization ratchet on newly added lines in changed Swift files.
3. Diff-level anti-pattern checks derived from repeated historical regressions.
4. Hotspot review checklists and exact required regression test commands for touched files.

Usage:
  python3 scripts/review-diff.py                       # check working tree vs HEAD
  python3 scripts/review-diff.py --staged              # check staged changes (pre-commit)
  python3 scripts/review-diff.py --base origin/main    # check PR/branch diff
  python3 scripts/review-diff.py --base origin/main --markdown
  python3 scripts/review-diff.py --files App/Sources/AskyApp.swift
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
from functools import lru_cache
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = Path(__file__).resolve().parent

STRINGS_ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)
NSLOCALIZED_CALL = re.compile(r'NSLocalizedString\(\s*"((?:[^"\\]|\\.)*)"([^)]*)\)')
L10N_CALL = re.compile(r'\bL10n\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)"(?:\s*,\s*table:\s*\.([A-Za-z0-9_]+))?')
SWIFTUI_CHINESE_LITERAL = re.compile(
    r'\b(?:Text|Button|Label|Picker|Section|TextField|accessibilityLabel|accessibilityHint|help)\(\s*"((?:[^"\\]|\\.)*)"'
)
TABLE_CASE_MAP = {
    'localizable': 'Localizable',
    'launcher': 'Launcher',
    'clipboard': 'Clipboard',
    'plugins': 'Plugins',
    'systemActions': 'SystemActions',
    'systemSettings': 'SystemSettings',
    'windowManagement': 'WindowManagement',
    'snippets': 'Snippets',
    'notepad': 'Notepad',
    'quickActions': 'QuickActions',
    'commands': 'Commands',
    'onboarding': 'Onboarding',
}


@lru_cache(maxsize=1)
def _load_repo_rules():
    spec = importlib.util.spec_from_file_location('check_repo_rules', SCRIPTS_DIR / 'check-repo-rules.py')
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@dataclass(frozen=True)
class HotspotRule:
    id: str
    title: str
    patterns: tuple[str, ...]
    history: str
    checklist: tuple[str, ...]
    tests: tuple[str, ...]
    postmortem: str = ''

    @property
    def postmortem_doc(self) -> str:
        return self.postmortem or f'docs/postmortems/{self.id}.md'


HOTSPOT_RULES: tuple[HotspotRule, ...] = (
    HotspotRule(
        id='H1-quick-actions',
        title='Quick Actions selection, focus retention & non-activating glass',
        patterns=(
            r'^App/Sources/QuickActions/',
            r'^Packages/KulaCore/Sources/ToolService/SelectionCopyTarget\.swift$',
            r'^Packages/KulaCore/Sources/ToolService/ClipboardPasteTarget\.swift$',
        ),
        history='d268a75f, f63085ac, 5defbd84, 043ed131, eed336c0, e8d222eb, 7d876329, d16245b4',
        checklist=(
            'Verify non-activating panel keeps `matchesActiveAppearance` / `\\.matchesActiveGlassAppearance` synced so glass never renders washed-out.',
            'Verify `CGEvent.tapCreateForPid` ignores `ClipboardPasteTarget.syntheticEventUserData` so pasted keystrokes do not recurse into the tap.',
            'Verify Return keyUp consumes repeats and WeChat/Feishu selection/focus is preserved without triggering Send.',
        ),
        tests=(
            '(cd Packages/KulaCore && swift test --filter ClipboardPasteTargetTests)',
            'python3 App/Tests/run-launcher-window-regression.py --quick-actions',
        ),
    ),
    HotspotRule(
        id='H2-composer-and-chat-scroll',
        title='AI Composer IME layout, header drag & transcript scroll stability',
        patterns=(
            r'^App/Sources/ComposerTextEditor\.swift$',
            r'^App/Sources/AgentView\.swift$',
            r'^App/Sources/Agent/.*\.swift$',
            r'^App/Sources/ComposerCardViews\.swift$',
            r'^App/Sources/ChatMarkdownView\.swift$',
            r'^App/Sources/ChatTextSelection\.swift$',
        ),
        history='47873caf, 1931e4ff, 2a8886c1, 0f8e15b2, ed23f6bd, 2328d07f, bdf52801, b2e520da',
        checklist=(
            'Check single-line IME marked text does not trigger temporary wrap/height bounce or blank line on expand.',
            'Keep `WindowDragArea()` + `.actionArrowCursor()` on the header and opaque backing on `SolidSurfaceContainerView`.',
            'Sent attachment/note/image cards must stay flat (no `.shadow`, no hover lift/scale).',
        ),
        tests=(
            'python3 App/Tests/run-agent-reply-regression.py',
        ),
    ),
    HotspotRule(
        id='H3-shortcuts',
        title='Global/plugin/local shortcut conflict checks & presets',
        patterns=(
            r'^App/Sources/Settings/Architecture/ShortcutCoordinator\.swift$',
            r'^App/Sources/LocalShortcuts\.swift$',
            r'^App/Sources/AskyApp\.swift$',
            r'^App/Sources/HotKey\.swift$',
            r'^App/Sources/Settings/Pages/Extensions/WindowManagementSettingsView\.swift$',
            r'^App/Sources/Settings/Pages/Extensions/(?:WindowRoomsSubpage|WindowRoomCaptureDialog|WindowRoomEditorDialog)\.swift$',
            r'^Packages/KulaCore/Sources/ToolService/WindowTilingCommand\.swift$',
        ),
        history='8e60e942, 98c8fc15, d8af9f25, 4900c83b, 07ca271a',
        checklist=(
            'Every `ShortcutBindingID` case must be checked in `ShortcutCoordinator.conflict(...)`, including shifted zoom equivalents.',
            'Every `sync*HotKey*` in `AskyApp.swift` must check `localConflictMessage(...)` before `try HotKey(...)` and re-sync on `onLocalShortcutChange`.',
            'Use standard `SettingsButton(L10n.text("清除"))` for clearing shortcuts, not `SettingsIconButton(systemImage: "xmark")`.',
        ),
        tests=(
            '(cd Packages/KulaCore && swift test --filter WindowTilingTests)',
            'python3 App/Tests/run-settings-regression.py --local-shortcuts --shortcut-conflicts',
        ),
    ),
    HotspotRule(
        id='H4-window-focus-zorder',
        title='Window focus restoration, z-order suppression & Settings opacity',
        patterns=(
            r'^App/Sources/WindowPresentation\.swift$',
            r'^App/Sources/Settings/Chrome/SettingsWindow\.swift$',
            r'^App/Sources/Settings/Chrome/SettingsEditingWindow\.swift$',
            r'^App/Sources/OutsideClickDismissal\.swift$',
        ),
        history='9b2b7ffc, fb2bb7fe, d82740e2, ddd7a929, 2e82a87e, 9f223602',
        checklist=(
            'Closing a front window must not auto-promote a background Settings/AI window (`WindowPresentation.allowsAutomaticKeyPromotion`).',
            'Keep native Settings corners, a clear sidebar backing, an opaque detail pane and on-demand toast overlays.',
        ),
        tests=(
            'python3 App/Tests/run-settings-regression.py --architecture',
            'python3 App/Tests/run-settings-regression.py --toast',
            'python3 App/Tests/run-settings-regression.py',
        ),
    ),
    HotspotRule(
        id='H5-glass-morphing-compat',
        title='Liquid Glass single-surface morphing, Liquid-Glass-off backdrops & macOS < 26 compatibility',
        patterns=(
            r'^App/Sources/SurfaceWindow\.swift$',
            r'^App/Sources/NativeGlassBackground\.swift$',
            r'^App/Sources/AgentHeaderMenu\.swift$',
            r'^App/Sources/ChatBubbleMenu\.swift$',
            r'^App/Sources/Settings/Components/SettingsChoiceMenu\.swift$',
            r'^App/Sources/Settings/Components/SettingsMoreMenu\.swift$',
            r'^App/Sources/Settings/Components/SettingsMenuOverlayCore\.swift$',
            r'^App/Sources/LauncherActions\.swift$',
            r'^App/Sources/Screenshot/.*\.swift$',
            r'^App/Sources/SystemActions/SystemActionsMenuBarPanel\.swift$',
            r'^App/Sources/ReminderBanner\.swift$',
            r'^App/Sources/ProactiveReminders\.swift$',
        ),
        history='1922a561, 648651ef, 321c10d9, c7684fe3, d16245b4, dc772741, 871c107b',
        checklist=(
            'Keep single-surface `GlassEffectContainer` + `.glassEffect(.identity)`; never reintroduce `.glassEffectTransition(.matchedGeometry)` or `.glassEffectID(...)`.',
            'Every `WindowSurface.glassContentView` / `SurfacePanel.setSurface(..., glass: true)` window must pair with `.windowSurfaceBackground(in:)` (E26) and verify both Liquid Glass ON and OFF.',
            'Verify macOS < 26 / `SurfaceCompatibility.useLegacyMaterial` fallback branch renders a frosted backdrop and border cleanly.',
        ),
        tests=(
            'python3 App/Tests/run-settings-regression.py',
            'python3 App/Tests/run-launcher-window-regression.py --quick-actions',
            'python3 App/Tests/run-launcher-window-regression.py --screenshot-annotation',
        ),
    ),
    HotspotRule(
        id='H6-dialogs-and-cursor',
        title='Settings/confirmation dialogs, cursor leakage & response order',
        patterns=(
            r'^App/Sources/AppDialogModifier\.swift$',
            r'^App/Sources/AppDialogPresenter\.swift$',
            r'^App/Sources/Settings/Components/SettingsDialog\.swift$',
            r'^App/Sources/ChatDeleteConfirmDialog\.swift$',
            r'^App/Sources/Launcher/SnippetForm\.swift$',
            r'^App/Sources/ContentPreviewWindow\.swift$',
        ),
        history='821dc568, 6cdf6b43, 0095a6bf, 2cfd3a9f, adaa1eb8, c1b910e9, 975956c6, 4542ac6d',
        checklist=(
            'Invoke `onResponse(...)` BEFORE setting `isPresented = false` so optional-derived bindings retain their target.',
            'Any `NSTextView` behind a popover/menu/header must guard `cursorUpdate(with:)` and `mouseMoved(with:)` with `ActionArrowCursor.applyIfCovered`.',
            'Keep icons on expanded menu rows and left-side footer actions except Cancel. Forms and right-side actions use text and shortcuts only. Confirmation dialogs omit top-right close buttons.',
        ),
        tests=(
            'python3 App/Tests/run-settings-regression.py --model-delete-dialog',
            'python3 App/Tests/run-launcher-window-regression.py --file-preview',
            'python3 App/Tests/run-launcher-window-regression.py --snippets',
        ),
    ),
    HotspotRule(
        id='H7-clipboard-and-drag',
        title='Clipboard image/file classification & cross-app drag/paste',
        patterns=(
            r'^App/Sources/ClipboardWindow\.swift$',
            r'^Packages/KulaCore/Sources/ToolService/ClipboardAccess\.swift$',
        ),
        history='a328ee34, 9757222c, 649c2c3a, 232b0110, 93a3e891, 3b2e3bdb',
        checklist=(
            'Verify clipboard image payloads are not misclassified as files/DMGs and duplicate image files are cleaned up.',
            'Verify drag-paste fallback to Feishu/WeChat empty inputs and pinned panel focus behavior.',
        ),
        tests=(
            'python3 App/Tests/run-clipboard-regression.py --chat-images --files',
            'python3 App/Tests/run-clipboard-regression.py --drag-paste-target --list-drag --pinned-drag',
        ),
    ),
    HotspotRule(
        id='H11-notepad',
        title='Built-in Notepad window, Markdown editor, multi-note store & shortcuts',
        patterns=(
            r'^App/Sources/Notepad/',
            r'^App/Sources/Launcher/LauncherModel\+Notepad\.swift$',
            r'^App/Sources/Settings/Pages/Extensions/NotepadExtensionSettingsView\.swift$',
            r'^Packages/KulaCore/Sources/Contracts/Notepad',
            r'^Packages/KulaCore/Sources/LocalStore/NotepadStore\.swift$',
        ),
        history='issue-74',
        checklist=(
            'Keep NotepadPanel wrapped via WindowSurface.glassContentView (E4), IME-safe marked-text guards, and E13 cursor guards.',
            'Verify NotepadStore persistence, multi-screen frame clamping, and disabled notepadEnabled hotkey gating.',
        ),
        tests=(
            '(cd Packages/KulaCore && swift test --filter NotepadStoreTests)',
            'python3 App/Tests/run-notepad-regression.py',
        ),
    ),
    HotspotRule(
        id='H8-link-preview-cards',
        title='Link preview cards, Weibo avatars & scroll-anchor stability',
        patterns=(
            r'^App/Sources/ChatLinkCard\.swift$',
            r'^App/Sources/ChatLinkService',
            r'^Packages/KulaCore/Sources/ToolService/PublicFetchPolicy\.swift$',
        ),
        history='cdfc3a4f, 6315d4bb, 2d7483a9, 1eb53f56, 583e989e, de4f1f93, 7e5e9f6e',
        checklist=(
            'Preserve cached cover/avatar aspect dimensions across bitmap eviction so cards never jitter height while scrolling.',
            'Only allow synthetic DNS answers (198.18.0.0/15 and 100.64.0.0/10) on the selected proxy route. Keep all other address checks on both routes.',
        ),
        tests=(
            '(cd Packages/KulaCore && swift test --filter PublicFetchPolicy)',
            'python3 App/Tests/run-agent-reply-regression.py',
        ),
    ),
    HotspotRule(
        id='H9-agent-prompts-and-tools',
        title='Agent prompt discipline, citations, memory gating & tool loops',
        patterns=(
            r'^Packages/KulaCore/Sources/AgentHost/',
            r'^Packages/KulaCore/Sources/Memory/',
        ),
        history='928ca3ba, 8067cee4, 756f20a5, 17604d67, af8fed4d, abe94b5c',
        checklist=(
            'Verify follow-up tool rounds do not leak transition bubbles and memory cards appear only on explicit user memory operations.',
            'Verify search list items preserve source links and citations fold cleanly without stripping query parameters.',
        ),
        tests=(
            '(cd Packages/KulaCore && swift test --filter AgentHostTests)',
        ),
    ),
    HotspotRule(
        id='H10-localization-and-icons',
        title='8-language localization parity & command icon rules',
        patterns=(
            r'^App/Resources/.*\.strings$',
            r'^Packages/KulaCore/Sources/Contracts/Resources/.*\.strings$',
            r'^App/Assets\.xcassets/LauncherCommands/',
            r'^App/Sources/LauncherFunctionIcon\.swift$',
            r'^App/Sources/MingCute\.swift$',
            r'^scripts/mingcute-icons\.json$',
        ),
        history='332a4b86, 36a16f16, 16e60ff9, 756f636c, 31cf57fd, 330bbea8',
        checklist=(
            'Keep all 8 languages in parity with matching format specifiers and zero trailing Chinese `。`.',
            'Use LauncherFunctionIcon for bundled artwork and register fallback MingCute symbols via scripts/import-mingcute-icons.py.',
        ),
        tests=(
            'python3 scripts/check-repo-rules.py',
            'python3 App/Tests/check-localization.py',
        ),
    ),
    HotspotRule(
        id='H12-screenshot',
        title='Screenshot, Pin, Scroll Capture & Annotations',
        patterns=(r'^App/Sources/Screenshot/', r'^Packages/KulaCore/Sources/ScreenshotCore/'),
        history='83373ab2, 3b48e112',
        checklist=(
            'Tear down interactive `.screenSaver` overlays on deactivation, Space or screen changes. Test the editor-return handoff.',
            'Keep `.copyOnly` captures off disk. Create drag files on demand with mode `0o600` and clean them up after completion or cancellation.',
            'Cap Metal and Beautify dimensions at 16_000 px and 64 MP. Keep `.buffered` pin backing <= 8192 px and 32 MP.',
            'Use a bounded LRU filter cache. Evict individual entries, never `removeAll()` on overflow.',
        ),
        tests=('(cd Packages/KulaCore && swift test --filter Screenshot)',),
    ),
    HotspotRule(
        id='H13-external-mcp',
        title='External MCP, OAuth & MCPGateway IPC',
        patterns=(
            r'^Packages/KulaCore/Sources/ToolService/ExternalMCP',
            r'^Packages/KulaCore/Sources/MCPGateway/',
            r'^Packages/KulaCore/Sources/MCPLink/',
            r'^MCPBridge/',
        ),
        history='cc0100b5, a51aacf9, 272d7f8c, a321e353',
        checklist=(
            'Keep socket writes non-blocking and off the Swift cooperative pool. Evict idle connections.',
            'Reject loopback and private-IP SSRF in proxy mode and on remote OAuth endpoints and redirects.',
            'Block `cli_*` for read-only MCP. Require a local trust decision before accepting a remote `readOnlyHint`.',
            'Terminate the entire stdio server process tree, including descendants of npx, uvx and shell wrappers.',
        ),
        tests=(
            '(cd Packages/KulaCore && swift test --filter ExternalMCP)',
            '(cd Packages/KulaCore && swift test --filter MCPGateway)',
        ),
    ),
)


def _git_diff_added_lines(root: Path, mode: str, base: str | None) -> tuple[list[str], dict[str, list[tuple[int, str]]]]:
    """Return (changed_rel_paths, {rel_path: [(new_line_no, line_text), ...]})."""
    if mode == 'staged':
        diff_cmd = ['git', 'diff', '--cached', '--unified=0', '--no-color']
        names_cmd = ['git', 'diff', '--cached', '--name-only', '--diff-filter=ACMR']
    elif mode == 'base':
        assert base is not None
        diff_cmd = ['git', 'diff', '--unified=0', '--no-color', f'{base}...HEAD']
        names_cmd = ['git', 'diff', '--name-only', '--diff-filter=ACMR', f'{base}...HEAD']
    else:
        diff_cmd = ['git', 'diff', '--unified=0', '--no-color', 'HEAD']
        names_cmd = ['git', 'diff', '--name-only', '--diff-filter=ACMR', 'HEAD']

    names_out = subprocess.check_output(names_cmd, cwd=root, text=True)
    changed = [line.strip() for line in names_out.splitlines() if line.strip()]
    diff_out = subprocess.check_output(diff_cmd, cwd=root, text=True)
    added = _parse_unified_diff_added_lines(diff_out)

    if mode == 'working':
        untracked = subprocess.check_output(
            ['git', 'ls-files', '--others', '--exclude-standard'], cwd=root, text=True
        )
        for rel in (line.strip() for line in untracked.splitlines() if line.strip()):
            if rel not in changed:
                changed.append(rel)
            p = root / rel
            if p.is_file() and p.suffix in ('.swift', '.strings', '.py', '.yml'):
                try:
                    lines = p.read_text(encoding='utf-8').splitlines()
                except UnicodeDecodeError:
                    continue
                added[rel] = [(idx, text) for idx, text in enumerate(lines, 1)]

    return sorted(set(changed)), added


def _parse_unified_diff_added_lines(diff_text: str) -> dict[str, list[tuple[int, str]]]:
    added: dict[str, list[tuple[int, str]]] = {}
    current_file: str | None = None
    cur_line = 0
    for raw in diff_text.splitlines():
        if raw.startswith('+++ b/'):
            current_file = raw[6:]
            added.setdefault(current_file, [])
        elif raw.startswith('+++ /dev/null'):
            current_file = None
        elif raw.startswith('@@ ') and current_file is not None:
            m = re.search(r'\+(\d+)(?:,(\d+))?', raw)
            if m:
                cur_line = int(m.group(1))
        elif current_file is not None:
            if raw.startswith('+') and not raw.startswith('+++'):
                added[current_file].append((cur_line, raw[1:]))
                cur_line += 1
            elif not raw.startswith('-') and not raw.startswith('\\'):
                cur_line += 1
    return added


def _load_app_en_tables(root: Path) -> dict[str, set[str]]:
    en_dir = root / 'App/Resources/en.lproj'
    tables: dict[str, set[str]] = {}
    if not en_dir.is_dir():
        return tables
    for path in sorted(en_dir.glob('*.strings')):
        tables[path.stem] = {k for k, _ in STRINGS_ENTRY.findall(path.read_text(encoding='utf-8'))}
    return tables


def check_added_lines_localization_ratchet(root: Path, added_lines: dict[str, list[tuple[int, str]]]) -> list[str]:
    """Fail if any newly added Swift line introduces a missing localization key in App/Resources."""
    tables = _load_app_en_tables(root)
    if not tables:
        return []
    errors: list[str] = []
    for rel, entries in sorted(added_lines.items()):
        if not rel.endswith('.swift') or not rel.startswith(('App/Sources/', 'Packages/KulaCore/Sources/', 'MCPBridge/Sources/')):
            continue
        for line_no, text in entries:
            stripped = text.lstrip()
            if stripped.startswith('//'):
                continue
            code = re.sub(r'//.*$', '', text)
            for m in NSLOCALIZED_CALL.finditer(code):
                key, rest = m.group(1), m.group(2)
                if '\\(' in key:
                    continue
                t_m = re.search(r'tableName:\s*"([^"]+)"', rest)
                table = t_m.group(1) if t_m else 'Localizable'
                if key not in tables.get(table, set()):
                    errors.append(f'{rel}:{line_no}: [RATCHET-L10N] newly added key {key!r} is missing from {table}.strings')
            for m in L10N_CALL.finditer(code):
                key, table_case = m.group(1), m.group(2)
                if '\\(' in key:
                    continue
                table = TABLE_CASE_MAP.get(table_case, 'Localizable') if table_case else 'Localizable'
                if key not in tables.get(table, set()):
                    errors.append(f'{rel}:{line_no}: [RATCHET-L10N] newly added L10n key {key!r} is missing from {table}.strings')
            for m in SWIFTUI_CHINESE_LITERAL.finditer(code):
                key = m.group(1)
                if '\\(' in key or not re.search(r'[\u4e00-\u9fff]', key):
                    continue
                if key not in tables.get('Localizable', set()):
                    errors.append(f'{rel}:{line_no}: [RATCHET-L10N] newly added SwiftUI Chinese literal {key!r} is missing from Localizable.strings')
    return errors


def check_added_lines_antipatterns(root: Path, added_lines: dict[str, list[tuple[int, str]]]) -> list[str]:
    """Catch recurring diff-level anti-patterns directly on newly added lines."""
    errors: list[str] = []
    for rel, entries in sorted(added_lines.items()):
        if not rel.endswith('.swift'):
            continue
        full_text = ''
        p = root / rel
        if p.is_file():
            full_text = p.read_text(encoding='utf-8')
        if rel.startswith('App/Sources/') and 'Scroller' in full_text:
            code = _load_repo_rules()._swift_code(full_text)
            added = {line_no for line_no, _ in entries}
            for match in re.finditer(r'\bhas(?:Vertical|Horizontal)Scroller\s*=(?!=)\s*(?!false\b|\s)', code):
                start = code.count('\n', 0, match.start()) + 1
                end = start + match.group().count('\n')
                if not added.isdisjoint(range(start, end + 1)):
                    errors.append(f'{rel}:{start}: [DIFF-GUARD] use installAskyScrollIndicator(axes:) '
                                  'instead of enabling native AppKit scrollers')
        for line_no, text in entries:
            if text.lstrip().startswith('//'):
                continue
            if 'CGEvent.tapCreateForPid' in text and 'syntheticEventUserData' not in full_text:
                errors.append(
                    f'{rel}:{line_no}: [DIFF-GUARD] CGEvent.tapCreateForPid must ignore ClipboardPasteTarget.syntheticEventUserData (7d876329)'
                )
    return errors


def match_hotspots(changed_files: list[str]) -> list[tuple[HotspotRule, list[str]]]:
    matched: list[tuple[HotspotRule, list[str]]] = []
    for rule in HOTSPOT_RULES:
        hits = [f for f in changed_files if any(re.search(pat, f) for pat in rule.patterns)]
        if hits:
            matched.append((rule, hits))
    return matched


def collect_required_tests(matched_hotspots: list[tuple[HotspotRule, list[str]]], changed_files: list[str]) -> list[str]:
    commands: list[str] = []
    seen: set[str] = set()

    def add(cmd: str) -> None:
        if cmd not in seen:
            seen.add(cmd)
            commands.append(cmd)

    if any(f.endswith('.swift') or f.endswith('.strings') or f == 'project.yml' for f in changed_files):
        add('./scripts/check.sh')
    if any(f in {'App/Sources/ChatForm.swift', 'App/Sources/ModelProviderPreset.swift',
                 'App/Tests/ChatFormParserRegression.swift', 'App/Tests/ModelProviderRegression.swift',
                 'App/Tests/run-agent-reply-regression.py'} for f in changed_files):
        add('python3 App/Tests/run-agent-reply-regression.py --chat-form-parser --model-provider')
    if any(f in {'App/Sources/ReminderBanner.swift', 'App/Sources/ProactiveReminders.swift',
                 'App/Tests/ReminderBannerRegression.swift',
                 'App/Tests/run-reminder-banner-regression.py'} for f in changed_files):
        add('python3 App/Tests/run-reminder-banner-regression.py')
    for rule, _ in matched_hotspots:
        for cmd in rule.tests:
            add(cmd)
    artwork_changed = any(f == 'App/Sources/LauncherFunctionIcon.swift' or
                          f.startswith('App/Assets.xcassets/LauncherCommands/') for f in changed_files)
    if artwork_changed or any(f.startswith('App/Sources/') for f in changed_files):
        add('xcodegen generate && xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build')
    if artwork_changed:
        add('python3 App/Tests/run-launcher-window-regression.py --command-artwork')
    return commands


def review_diff(
    root: Path,
    *,
    mode: str = 'working',
    base: str | None = None,
    explicit_files: list[str] | None = None,
    skip_repo_rules: bool = False,
) -> dict:
    if explicit_files is not None:
        changed_files = sorted(set(explicit_files))
        added_lines: dict[str, list[tuple[int, str]]] = {}
    else:
        changed_files, added_lines = _git_diff_added_lines(root, mode, base)

    repo_rule_errors: list[str] = []
    if not skip_repo_rules:
        rules_mod = _load_repo_rules()
        repo_rule_errors = rules_mod.run_all_checks(root)

    ratchet_errors = check_added_lines_localization_ratchet(root, added_lines)
    antipattern_errors = check_added_lines_antipatterns(root, added_lines)
    hotspots = match_hotspots(changed_files)
    required_tests = collect_required_tests(hotspots, changed_files)

    all_errors = repo_rule_errors + ratchet_errors + antipattern_errors
    return {
        'ok': len(all_errors) == 0,
        'changed_files': changed_files,
        'errors': all_errors,
        'repo_rule_errors': repo_rule_errors,
        'ratchet_errors': ratchet_errors,
        'antipattern_errors': antipattern_errors,
        'hotspots': [
            {
                'id': rule.id,
                'title': rule.title,
                'files': hits,
                'history': rule.history,
                'postmortem': rule.postmortem_doc,
                'checklist': list(rule.checklist),
                'tests': list(rule.tests),
            }
            for rule, hits in hotspots
        ],
        'required_tests': required_tests,
    }


def format_text(report: dict) -> str:
    lines: list[str] = []
    if report['ok']:
        lines.append('PASS: mechanical review checks passed')
    else:
        lines.append(f"FAIL: {len(report['errors'])} mechanical review violation(s):")
        for err in report['errors']:
            lines.append(f'  - {err}')

    if report['hotspots']:
        lines.append('')
        lines.append('Recurring-bug review checklist for touched hotspots:')
        for h in report['hotspots']:
            lines.append(f"  [{h['id']}] {h['title']} (history: {h['history']})")
            lines.append(f"    Postmortem: {h['postmortem']}")
            lines.append(f"    Files: {', '.join(h['files'])}")
            for item in h['checklist']:
                lines.append(f'    * {item}')

    if report['required_tests']:
        lines.append('')
        lines.append('Recommended verification commands for this diff:')
        for cmd in report['required_tests']:
            lines.append(f'  $ {cmd}')
    return '\n'.join(lines)


def format_markdown(report: dict) -> str:
    status = 'PASS' if report['ok'] else 'FAIL'
    lines = [f'## Asky Mechanical Review ({status})', '']
    if report['errors']:
        lines.append(f"### Blocking Violations ({len(report['errors'])})")
        for err in report['errors']:
            lines.append(f'- `{err}`')
        lines.append('')
    else:
        lines.append('All requested repository and diff checks passed.')
        lines.append('')

    if report['hotspots']:
        lines.append('### Recurring-Bug Review Checklist')
        for h in report['hotspots']:
            lines.append(f"- **{h['id']} — {h['title']}** *(prior fixes: {h['history']}; postmortem: `{h['postmortem']}`)*")
            lines.append(f"  - Touched: {', '.join(f'`{f}`' for f in h['files'])}")
            for item in h['checklist']:
                lines.append(f'  - [ ] {item}')
        lines.append('')

    if report['required_tests']:
        lines.append('### Targeted Verification Commands')
        lines.append('```sh')
        for cmd in report['required_tests']:
            lines.append(cmd)
        lines.append('```')
    return '\n'.join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description='Diff-aware code review gate and regression test router for Asky.')
    parser.add_argument('--root', type=Path, default=ROOT, help='Repository root')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--staged', action='store_true', help='Inspect staged changes (git diff --cached)')
    group.add_argument('--base', type=str, help='Inspect branch diff against base git ref (e.g. origin/main)')
    group.add_argument('--files', nargs='+', help='Inspect explicit relative file paths (skip git diff)')
    parser.add_argument('--skip-repo-rules', action='store_true', help='Skip full repository checks (only run diff checks & routing)')
    parser.add_argument('--json', action='store_true', help='Emit machine-readable JSON')
    parser.add_argument('--markdown', action='store_true', help='Emit GitHub-flavored Markdown report')
    args = parser.parse_args()

    mode = 'staged' if args.staged else ('base' if args.base else 'working')
    report = review_diff(
        args.root.resolve(),
        mode=mode,
        base=args.base,
        explicit_files=args.files,
        skip_repo_rules=args.skip_repo_rules,
    )
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    elif args.markdown:
        print(format_markdown(report))
    else:
        print(format_text(report))
    return 0 if report['ok'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
