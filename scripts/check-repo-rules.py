#!/usr/bin/env python3
"""Mechanically enforceable repository invariants for Asky.

Replaces prose rules previously maintained in AGENTS.md and .agent-guides/.
Run from anywhere: `python3 scripts/check-repo-rules.py`
"""
from __future__ import annotations

import argparse
from collections import Counter
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent

STRINGS_ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)
FORMAT_PLACEHOLDER = re.compile(r'%(?:\d+\$)?(?:[-+ #0]*\d*(?:\.\d+)?)(?:ll|l|z)?[@diuoxXfFeEgGcs]')
SWIFT_UI_CALL = re.compile(
    r'\b(?:Text|Button|Label|Picker|Section|TextField|accessibilityLabel|accessibilityHint|help|CoreLocalization\.(?:text|format))\("((?:[^"\\]|\\.)*)"'
)
DOC_SCRIPT_REF = re.compile(r'\b((?:App/Tests|scripts)/[A-Za-z0-9_.-]+\.(?:py|sh))\b')
BUNDLED_LANGUAGES = ('en', 'zh-Hans', 'zh-Hant', 'ja', 'ko', 'es', 'fr', 'pt')


def strip_swift_line_comments(text: str) -> str:
    return re.sub(r'(?m)^\s*//.*$', '', text)


def check_toolservice_boundary(root: Path) -> list[str]:
    """Rule E1: App, AgentHost, and MCPBridge must not bypass ToolService to call system APIs directly."""
    errors: list[str] = []
    forbidden = [
        (re.compile(r'\bEKEventStore\s*\('), 'direct EKEventStore instantiation'),
        (re.compile(r'\bCNContactStore\s*\('), 'direct CNContactStore instantiation'),
        (re.compile(r'\bNSAppleScript\s*\('), 'direct NSAppleScript instantiation'),
        (re.compile(r'\bOSAScript\s*\('), 'direct OSAScript instantiation'),
        (re.compile(r'\bProcess\s*\('), 'direct Foundation.Process instantiation'),
    ]
    roots = [
        root / 'App/Sources',
        root / 'Packages/KulaCore/Sources/AgentHost',
        root / 'MCPBridge/Sources',
    ]
    for base in roots:
        if not base.exists():
            continue
        for path in sorted(base.rglob('*.swift')):
            source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            for pattern, label in forbidden:
                for match in pattern.finditer(source):
                    line = source.count('\n', 0, match.start()) + 1
                    errors.append(f'{path.relative_to(root)}:{line}: {label} bypasses ToolService')
    return errors


def check_no_trailing_chinese_period(root: Path) -> list[str]:
    """Rule E2: User-visible Chinese system copy must not end with `。` (mid-sentence `。` allowed)."""
    errors: list[str] = []
    strings_files = sorted(
        list(root.glob('App/Resources/zh-*.lproj/*.strings'))
        + list(root.glob('Packages/KulaCore/Sources/Contracts/Resources/zh-*.lproj/*.strings'))
    )
    zh_hans_keys: set[str] = set()
    for path in strings_files:
        text = path.read_text(encoding='utf-8')
        is_zh_hans = 'zh-Hans.lproj' in path.parts
        for match in STRINGS_ENTRY.finditer(text):
            key, val = match.group(1), match.group(2)
            if is_zh_hans:
                zh_hans_keys.add(key)
            if val.endswith('。'):
                line = text.count('\n', 0, match.start()) + 1
                errors.append(f'{path.relative_to(root)}:{line}: trailing Chinese period in localization value for {key!r}')

    for plist_like in (root / 'project.yml', root / 'App/Info.plist'):
        if not plist_like.exists():
            continue
        for idx, line in enumerate(plist_like.read_text(encoding='utf-8').splitlines(), 1):
            if 'UsageDescription' in line and re.search(r'。\s*(?:</string>|["\'])?\s*$', line):
                errors.append(f'{plist_like.relative_to(root)}:{idx}: trailing Chinese period in usage description')

    swift_roots = [root / 'App/Sources', root / 'Packages/KulaCore/Sources']
    for base in swift_roots:
        if not base.exists():
            continue
        for path in sorted(base.rglob('*.swift')):
            source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            for match in SWIFT_UI_CALL.finditer(source):
                val = match.group(1)
                if re.search(r'[\u4e00-\u9fff]', val) and val.endswith('。') and val not in zh_hans_keys:
                    line = source.count('\n', 0, match.start()) + 1
                    errors.append(f'{path.relative_to(root)}:{line}: trailing Chinese period in unmapped UI literal {val!r}')
    return errors


def check_plugin_settings_isolation(root: Path) -> list[str]:
    """Rule E3: Plugin settings UI only manages host install/config/toggle APIs, never executes plugins/CLI directly."""
    errors: list[str] = []
    candidates: list[Path] = []
    legacy = root / 'App/Sources/PluginSettings.swift'
    if legacy.exists():
        candidates.append(legacy)
    settings_dir = root / 'App/Sources/Settings'
    if settings_dir.exists():
        candidates.extend(sorted(settings_dir.rglob('*Plugin*Settings*.swift')))
    if not candidates:
        return errors
    forbidden = [
        (re.compile(r'\bProcess\s*\('), 'direct Process execution'),
        (re.compile(r'\bexecuteTool\b'), 'direct tool execution'),
        (re.compile(r'\bcli_execute\b'), 'direct CLI execution'),
        (re.compile(r'plugin-runner\.mjs'), 'direct plugin-runner.mjs invocation'),
    ]
    for path in candidates:
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        for pattern, label in forbidden:
            for match in pattern.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(f'{path.relative_to(root)}:{line}: PluginSettings must not perform {label}')
    return errors


def check_glass_surface_invariants(root: Path) -> list[str]:
    """Rule E4: Floating glass surfaces route through SurfaceWindow and avoid destinationOut cutouts."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors
    for path in sorted(app_sources.rglob('*.swift')):
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        if path.name != 'SurfaceWindow.swift':
            for match in re.finditer(r'\bNSGlassEffectView\s*\(', source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: instantiate glass surfaces via WindowSurface.glassContentView, not raw NSGlassEffectView'
                )
    floating_surface_files = [
        'SurfaceWindow.swift',
        'LauncherView.swift',
        'ClipboardPanel.swift',
        'ContentPreviewWindow.swift',
        'ChatSourcePreview.swift',
        'ChatShareCard.swift',
        'ChatTextSelection.swift',
    ]
    floating_surface_paths = [app_sources / name for name in floating_surface_files if (app_sources / name).exists()]
    launcher_dir = app_sources / 'Launcher'
    if launcher_dir.exists():
        floating_surface_paths.extend(sorted(launcher_dir.rglob('*.swift')))
    for path in floating_surface_paths:
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        for match in re.finditer(r'\.blendMode\(\s*\.destinationOut\s*\)', source):
            line = source.count('\n', 0, match.start()) + 1
            errors.append(f'{path.relative_to(root)}:{line}: .destinationOut is forbidden on floating glass surfaces')
    return errors


def check_launcher_icon_invariants(root: Path) -> list[str]:
    """Rule E5: Built-in and plugin command tiles use MingCute 16pt icons, 5pt circular corners, ToolIconPalette, and preserve Agent brand icon."""
    errors: list[str] = []
    tile_path = root / 'App/Sources/LauncherIconTile.swift'
    if tile_path.exists():
        tile_src = tile_path.read_text(encoding='utf-8')
        if not re.search(r'static\s+let\s+cornerRadius\s*:\s*CGFloat\s*=\s*5\b', tile_src):
            errors.append('App/Sources/LauncherIconTile.swift: cornerRadius must remain 5 pt')
        if '.continuous' in tile_src:
            errors.append('App/Sources/LauncherIconTile.swift: must use circular corners, not .continuous superellipse')
    func_path = root / 'App/Sources/LauncherFunctionIcon.swift'
    if func_path.exists():
        func_src = func_path.read_text(encoding='utf-8')
        if '.continuous' in func_src:
            errors.append('App/Sources/LauncherFunctionIcon.swift: must not use .continuous superellipse')
        if not re.search(r'static\s+let\s+red\s*=\s*Color\(\.sRGB,\s*red:\s*226\s*/\s*255,\s*green:\s*72\s*/\s*255,\s*blue:\s*72\s*/\s*255,\s*opacity:\s*1\)', func_src):
            errors.append('App/Sources/LauncherFunctionIcon.swift: ToolIconPalette.red must stay #E24848')
        if re.search(r'\bImage\(\s*systemName\s*:', strip_swift_line_comments(func_src)):
            errors.append('App/Sources/LauncherFunctionIcon.swift: must use MingCute icons, not Image(systemName:)')
    ext_dir = root / 'App/Sources/Settings/Pages/Extensions'
    if ext_dir.exists():
        for ext_file in sorted(ext_dir.rglob('*.swift')):
            ext_src = strip_swift_line_comments(ext_file.read_text(encoding='utf-8'))
            for match in re.finditer(r'\bImage\(\s*systemName\s*:', ext_src):
                line = ext_src.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{ext_file.relative_to(root)}:{line}: plugin settings must use MingCute icons, not Image(systemName:)'
                )
    mingcute_manifest = root / 'scripts/mingcute-icons.json'
    mingcute_swift = root / 'App/Sources/MingCute.swift'
    if mingcute_manifest.exists() and mingcute_swift.exists():
        import json as _json
        manifest_symbols = set(_json.loads(mingcute_manifest.read_text(encoding='utf-8')).get('symbols', {}).keys())
        swift_symbols = set(re.findall(r'^\s*"([^"]+)"\s*:\s*"MingCute-[^"]+"', mingcute_swift.read_text(encoding='utf-8'), re.M))
        plugin_symbol_sources: list[tuple[str, list[str]]] = []
        wt_path = root / 'Packages/KulaCore/Sources/ToolService/WindowTilingCommand.swift'
        if wt_path.exists():
            wt_syms = sorted(set(re.findall(r'case\s+\.\w+:\s*\([^,]+,\s*[^,]+,\s*"([^"]+)"\)', wt_path.read_text(encoding='utf-8'))))
            plugin_symbol_sources.append(('WindowTilingCommand.swift', wt_syms))
        sa_path = root / 'Packages/KulaCore/Sources/ToolService/SystemActionCatalog.swift'
        if sa_path.exists():
            sa_syms = sorted(set(re.findall(r'sfSymbol:\s*"([^"]+)"', sa_path.read_text(encoding='utf-8'))))
            plugin_symbol_sources.append(('SystemActionCatalog.swift', sa_syms))
        wr_path = root / 'Packages/KulaCore/Sources/ToolService/WindowRoom.swift'
        if wr_path.exists():
            wr_src = wr_path.read_text(encoding='utf-8')
            wr_match = re.search(r'curatedSymbols\s*:\s*\[String\]\s*=\s*\[(.*?)\]', wr_src, re.S)
            if wr_match:
                wr_syms = sorted(set(re.findall(r'"([^"]+)"', wr_match.group(1))))
                plugin_symbol_sources.append(('WindowRoom.swift', wr_syms))
        for source_name, symbols in plugin_symbol_sources:
            for sym in symbols:
                if sym not in manifest_symbols:
                    errors.append(f'{source_name}: plugin icon key {sym!r} is missing from scripts/mingcute-icons.json')
                if sym not in swift_symbols:
                    errors.append(f'{source_name}: plugin icon key {sym!r} is missing from App/Sources/MingCute.swift')
    agent_asset = root / 'App/Assets.xcassets/Agent.imageset'
    if (root / 'App/Assets.xcassets').exists() and not agent_asset.is_dir():
        errors.append('App/Assets.xcassets/Agent.imageset: AI brand icon asset must be preserved')
    return errors


def check_homebrew_cask(root: Path) -> list[str]:
    """Rule E6: Casks/asky.rb pins version + sha256 and declares auto_updates true."""
    errors: list[str] = []
    cask = root / 'Casks/asky.rb'
    if not cask.exists():
        return errors
    text = cask.read_text(encoding='utf-8')
    if ':no_check' in text:
        errors.append('Casks/asky.rb: must pin an explicit SHA-256, not :no_check')
    if '/releases/latest/' in text:
        errors.append('Casks/asky.rb: must pin a versioned release URL, not /releases/latest/')
    if not re.search(r'^\s*auto_updates\s+true\b', text, re.M):
        errors.append('Casks/asky.rb: must declare `auto_updates true`')
    return errors


def check_doc_script_references(root: Path) -> list[str]:
    """Rule E7: Script paths referenced in active markdown docs must exist on disk."""
    errors: list[str] = []
    doc_candidates = [
        root / 'AGENTS.md',
        root / 'README.md',
        root / 'docs/development.md',
    ]
    for doc in doc_candidates:
        if not doc.exists():
            continue
        text = doc.read_text(encoding='utf-8')
        for match in DOC_SCRIPT_REF.finditer(text):
            rel = match.group(1)
            if not (root / rel).exists():
                line = text.count('\n', 0, match.start()) + 1
                errors.append(f'{doc.relative_to(root)}:{line}: referenced script does not exist: {rel}')
    return errors


def _format_arg_signature(value: str) -> Counter:
    slots = []
    for index, match in enumerate(FORMAT_PLACEHOLDER.finditer(value.replace('%%', '')), 1):
        token = match.group()
        position = re.match(r'%(\d+)\$', token)
        slots.append((int(position[1]) if position else index, re.sub(r'%\d+\$', '%', token)))
    return Counter(slots)


def check_core_localization_parity(root: Path) -> list[str]:
    """Rule E8: Core.strings maintains 8-language key parity, format specifiers, and no untranslated Chinese."""
    errors: list[str] = []
    res_root = root / 'Packages/KulaCore/Sources/Contracts/Resources'
    if not res_root.exists():
        return errors
    catalogs: dict[str, dict[str, str]] = {}
    for lang in BUNDLED_LANGUAGES:
        p = res_root / f'{lang}.lproj/Core.strings'
        if not p.exists():
            errors.append(f'{p.relative_to(root)}: missing Core.strings catalog')
            continue
        pairs = STRINGS_ENTRY.findall(p.read_text(encoding='utf-8'))
        dups = [k for k, c in Counter(k for k, _ in pairs).items() if c > 1]
        if dups:
            errors.append(f'{p.relative_to(root)}: duplicate keys {dups}')
        catalogs[lang] = dict(pairs)
    if 'zh-Hans' not in catalogs:
        return errors
    base = catalogs['zh-Hans']
    for lang, cat in catalogs.items():
        if lang != 'zh-Hans' and cat.keys() != base.keys():
            errors.append(f'{lang}/Core.strings: keys differ from zh-Hans: {sorted(cat.keys() ^ base.keys())}')
    common = set.intersection(*(set(c.keys()) for c in catalogs.values())) if catalogs else set()
    for key in sorted(common):
        expected = _format_arg_signature(key)
        for lang, cat in catalogs.items():
            if _format_arg_signature(cat[key]) != expected:
                errors.append(f'{lang}/Core.strings: format arguments differ for {key!r}')
            if lang in ('en', 'ko', 'es', 'fr', 'pt') and re.search(r'[\u4e00-\u9fff]', cat[key]):
                errors.append(f'{lang}/Core.strings: untranslated Chinese in {key!r}')
    return errors


def check_no_press_feedback(root: Path) -> list[str]:
    """Rule E9: Pressing a control must never change its color or size; only hover may."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors
    forbidden = [
        (re.compile(r'\bconfiguration\.isPressed\b'), 'pressed-state styling (configuration.isPressed)'),
        (re.compile(r'\bisHighlighted\b'), 'AppKit pressed-state styling (isHighlighted)'),
        (re.compile(r'\bpressFill\b'), 'press fill color'),
        (re.compile(r'\bglassPointerFeedback\b'), 'removed press feedback modifier'),
        (re.compile(r'\bpressedOpacity\b'), 'press opacity'),
        (re.compile(r'\bpressedIndex\b'), 'press index tracking'),
        (re.compile(r'\bsetPressedIndex\b'), 'press index tracking'),
        (re.compile(r'\bGlassPressObserverStyle\b'), 'press observer style'),
        (re.compile(r'\.buttonStyle\(\s*\.plain\s*\)'), '.plain dims its label while pressed (use .pressless)'),
    ]
    for path in sorted(app_sources.rglob('*.swift')):
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        for pattern, label in forbidden:
            for match in pattern.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: {label} is forbidden; pressing must not change color or size'
                )
    return errors


COLOR_RAW_ALLOWLIST_FILES = {
    'BrandColor.swift',
    'SurfaceWindow.swift',
    'LauncherFunctionIcon.swift',
    'ChatShareCard.swift',
    'ClipboardColor.swift',
}

# Minimal symbol/block-scoped exemptions for visual-domain palettes embedded inside larger files.
COLOR_RAW_ALLOWLIST_BLOCKS: dict[str, tuple[re.Pattern[str], ...]] = {
    'ChatMarkdownView.swift': (re.compile(r'\bprivate\s+enum\s+ChatSyntaxPalette\b'),),
    'AgentSettingsView.swift': (re.compile(r'\bvar\s+fallbackBaseColors\s*:\s*\[Color\]'),),
    'AgentIdentityCards.swift': (re.compile(r'\bvar\s+fallbackBaseColors\s*:\s*\[Color\]'),),
    'ContentPreviewWindow.swift': (re.compile(r'\bprivate\s+static\s+func\s+dynamic\s*\(\s*_\s+light\s*:\s*UInt32'),),
}

SETTINGS_PALETTE_ALLOWED_FILES = {
    'AboutSettings.swift',
    'AgentSettingsView.swift',
    'AliasSettings.swift',
    'CommandSettings.swift',
    'PermissionSettings.swift',
    'PluginSettings.swift',
    'SettingsChoiceMenu.swift',
    'SettingsDialog.swift',
    'SettingsExclusionList.swift',
    'SettingsMoreMenu.swift',
    'SettingsSearchField.swift',
    'SettingsStyle.swift',
    'SettingsView.swift',
}


def _find_brace_block_spans(source: str, header_patterns: tuple[re.Pattern[str], ...]) -> list[tuple[int, int]]:
    spans: list[tuple[int, int]] = []
    for pattern in header_patterns:
        for match in pattern.finditer(source):
            open_idx = source.find('{', match.end())
            if open_idx == -1:
                continue
            depth = 0
            idx = open_idx
            while idx < len(source):
                ch = source[idx]
                if ch == '{':
                    depth += 1
                elif ch == '}':
                    depth -= 1
                    if depth == 0:
                        spans.append((open_idx, idx + 1))
                        break
                idx += 1
    return spans


def check_color_token_discipline(root: Path) -> list[str]:
    """Rule E10: Enforce ThemeColor / SolidWindowPalette / BrandTheme layering and block stray hardcoded colors."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    unconditional_forbidden = [
        (re.compile(r'\.foregroundStyle\(\s*\.secondary\s*\)'),
         'bare .foregroundStyle(.secondary) (use ThemeColor.kTextSubtle / kTextSubtlest / kIconSubtle)'),
        (re.compile(r'\.foregroundStyle\(\s*\.primary\s*\)'),
         'bare .foregroundStyle(.primary) (use ThemeColor.kText)'),
        (re.compile(r'\bColor\.primary\.opacity\s*\('),
         'bare Color.primary.opacity(...) (use ThemeColor.kInteractionHover / kBorder / kBackgroundNeutral)'),
    ]
    raw_color_forbidden = [
        (re.compile(r'\bColor\(\s*\.sRGB\b'), 'raw Color(.sRGB, ...)'),
        (re.compile(r'\bColor\(\s*red\s*:'), 'raw Color(red: ...)'),
        (re.compile(r'\bColor\(\s*white\s*:'), 'raw Color(white: ...)'),
        (re.compile(r'\bNSColor\(\s*srgbRed\s*:'), 'raw NSColor(srgbRed: ...)'),
        (re.compile(r'\bNSColor\(\s*red\s*:'), 'raw NSColor(red: ...)'),
        (re.compile(r'\bNSColor\(\s*white\s*:'), 'raw NSColor(white: ...)'),
        (re.compile(r'\bNSColor\(\s*(?:calibrated|device)(?:Red|White)\s*:'), 'raw calibrated/device NSColor(...)'),
    ]
    settings_palette_re = re.compile(r'\bSettingsPalette\b')

    for path in sorted(app_sources.rglob('*.swift')):
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        rel = path.relative_to(root)

        for pattern, label in unconditional_forbidden:
            for match in pattern.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(f'{rel}:{line}: {label} is forbidden')

        if path.name not in SETTINGS_PALETTE_ALLOWED_FILES and 'Settings' not in rel.parts:
            for match in settings_palette_re.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: non-Settings module must not depend on SettingsPalette (use SolidWindowPalette or BrandTheme)'
                )

        if path.name in COLOR_RAW_ALLOWLIST_FILES:
            continue

        exempt_spans = _find_brace_block_spans(source, COLOR_RAW_ALLOWLIST_BLOCKS.get(path.name, ()))
        for pattern, label in raw_color_forbidden:
            for match in pattern.finditer(source):
                if any(start <= match.start() < end for start, end in exempt_spans):
                    continue
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: {label} is forbidden outside allowlisted palette domains (use ThemeColor / SolidWindowPalette / BrandTheme)'
                )
    return errors


FILENAME_TEXT_ARG = re.compile(
    r'\b(?:fileName|filename|lastPathComponent|filePaths|filePath|trimmedLocalDirectory)\b'
)
BAD_FILENAME_TRUNCATION = re.compile(r'\.truncationMode\(\s*\.(?:tail|head)\s*\)')
HAS_MIDDLE_TRUNCATION = re.compile(
    r'\.fileNameLineLimit\s*\(|\.truncationMode\(\s*(?:\.middle\s*\)|[^)]*\?\s*\.middle\b|[^)]*:\s*\.middle\b)'
)


def _skip_balanced(source: str, start: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    idx = start
    in_string = False
    while idx < len(source):
        ch = source[idx]
        if in_string:
            if ch == '\\':
                idx += 2
                continue
            if ch == '"':
                in_string = False
        else:
            if ch == '"':
                in_string = True
            elif ch == open_ch:
                depth += 1
            elif ch == close_ch:
                depth -= 1
                if depth == 0:
                    return idx + 1
        idx += 1
    return idx


def _extract_modifier_chain(source: str, start: int) -> str:
    idx = start
    n = len(source)
    while idx < n:
        ws = idx
        while ws < n and source[ws] in ' \t\r\n':
            ws += 1
        if ws >= n or source[ws] != '.':
            break
        ident_end = ws + 1
        while ident_end < n and (source[ident_end].isalnum() or source[ident_end] == '_'):
            ident_end += 1
        if ident_end == ws + 1:
            break
        idx = ident_end
        while idx < n and source[idx] in ' \t':
            idx += 1
        if idx < n and source[idx] == '(':
            idx = _skip_balanced(source, idx, '(', ')')
            while idx < n and source[idx] in ' \t':
                idx += 1
        if idx < n and source[idx] == '{':
            idx = _skip_balanced(source, idx, '{', '}')
    return source[start:idx]


def check_filename_middle_truncation(root: Path) -> list[str]:
    """Rule E11: Truncated filenames and file paths must use middle truncation (e.g. `这是一...文件.md`)."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    text_call = re.compile(r'\bText\s*\(')
    for path in sorted(app_sources.rglob('*.swift')):
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        rel = path.relative_to(root)
        for match in text_call.finditer(source):
            open_paren = match.end() - 1
            close_end = _skip_balanced(source, open_paren, '(', ')')
            arg = source[open_paren + 1 : max(open_paren + 1, close_end - 1)]
            chain = _extract_modifier_chain(source, close_end)
            line = source.count('\n', 0, match.start()) + 1

            if '.fileNameLineLimit(' in chain and BAD_FILENAME_TRUNCATION.search(chain):
                errors.append(
                    f'{rel}:{line}: .fileNameLineLimit(...) must not be overridden with tail/head truncation'
                )
                continue

            if not FILENAME_TEXT_ARG.search(arg):
                continue

            if BAD_FILENAME_TRUNCATION.search(chain):
                errors.append(
                    f'{rel}:{line}: filename text must use middle truncation (.fileNameLineLimit / .truncationMode(.middle)), not tail/head truncation'
                )
            elif re.search(r'\.lineLimit\s*\(', chain) and not HAS_MIDDLE_TRUNCATION.search(chain):
                errors.append(
                    f'{rel}:{line}: filename text with .lineLimit(...) must use .fileNameLineLimit(...) or .truncationMode(.middle)'
                )
    return errors


APP_STRINGS_TABLE_MAP = {
    'localizable': 'Localizable',
    'launcher': 'Launcher',
    'clipboard': 'Clipboard',
    'plugins': 'Plugins',
    'systemActions': 'SystemActions',
    'windowManagement': 'WindowManagement',
    'snippets': 'Snippets',
    'quickActions': 'QuickActions',
    'commands': 'Commands',
}
L10N_TABLE_CALL = re.compile(
    r'\bL10n\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)"\s*,\s*table:\s*\.([A-Za-z0-9_]+)\b'
)
PLACEHOLDER_TABLE_CALL = re.compile(
    r'placeholder:\s*"((?:[^"\\]|\\.)*)"\s*,\s*placeholderTable:\s*\.([A-Za-z0-9_]+)\b'
)


def check_app_localization_parity(root: Path) -> list[str]:
    """Rule E12: App .strings tables maintain 8-language table/key/format parity and valid L10n table references."""
    errors: list[str] = []
    res_root = root / 'App/Resources'
    if not res_root.exists():
        return errors

    catalogs: dict[str, dict[str, dict[str, str]]] = {}
    for lang in BUNDLED_LANGUAGES:
        lang_dir = res_root / f'{lang}.lproj'
        if not lang_dir.is_dir():
            errors.append(f'{lang_dir.relative_to(root)}: missing localization directory')
            continue
        tables: dict[str, dict[str, str]] = {}
        for path in sorted(lang_dir.glob('*.strings')):
            pairs = STRINGS_ENTRY.findall(path.read_text(encoding='utf-8'))
            dups = [k for k, c in Counter(k for k, _ in pairs).items() if c > 1]
            if dups:
                errors.append(f'{path.relative_to(root)}: duplicate keys {dups}')
            tables[path.stem] = dict(pairs)
        catalogs[lang] = tables

    if 'zh-Hans' not in catalogs:
        return errors

    base_tables = set(catalogs['zh-Hans'].keys())
    for lang, tables in catalogs.items():
        if lang != 'zh-Hans' and set(tables.keys()) != base_tables:
            errors.append(
                f'App/Resources/{lang}.lproj: localization tables differ from zh-Hans: {sorted(set(tables.keys()) ^ base_tables)}'
            )

    common_tables = set.intersection(*(set(t.keys()) for t in catalogs.values())) if catalogs else set()
    for table in sorted(common_tables):
        base = catalogs['zh-Hans'][table]
        for lang, tables in catalogs.items():
            if lang != 'zh-Hans' and tables[table].keys() != base.keys():
                errors.append(
                    f'App/Resources/{lang}.lproj/{table}.strings: keys differ from zh-Hans: {sorted(tables[table].keys() ^ base.keys())}'
                )
        common_keys = set.intersection(*(set(catalogs[lang][table].keys()) for lang in catalogs)) if catalogs else set()
        for key in sorted(common_keys):
            expected = _format_arg_signature(key)
            for lang in catalogs:
                val = catalogs[lang][table][key]
                if _format_arg_signature(val) != expected:
                    errors.append(f'App/Resources/{lang}.lproj/{table}.strings: format arguments differ for {key!r}')
                if lang in ('en', 'ko', 'es', 'fr', 'pt') and re.search(r'[\u4e00-\u9fff]', val):
                    errors.append(f'App/Resources/{lang}.lproj/{table}.strings: untranslated Chinese in {key!r}')

    # Verify static L10n.text/format(..., table: .xxx) and placeholderTable calls resolve to real keys.
    app_sources = root / 'App/Sources'
    zh_tables = catalogs['zh-Hans']
    if app_sources.exists():
        for path in sorted(app_sources.rglob('*.swift')):
            source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            rel = path.relative_to(root)
            for pattern in (L10N_TABLE_CALL, PLACEHOLDER_TABLE_CALL):
                for match in pattern.finditer(source):
                    key, enum_case = match.group(1), match.group(2)
                    if '\\(' in key:
                        continue
                    table_name = APP_STRINGS_TABLE_MAP.get(enum_case)
                    if table_name is None:
                        line = source.count('\n', 0, match.start()) + 1
                        errors.append(f'{rel}:{line}: unknown AppStringsTable case .{enum_case}')
                        continue
                    if table_name not in zh_tables or key not in zh_tables[table_name]:
                        line = source.count('\n', 0, match.start()) + 1
                        errors.append(f'{rel}:{line}: key {key!r} not found in {table_name}.strings')

    return errors


def run_all_checks(root: Path) -> list[str]:
    checks = [
        check_toolservice_boundary,
        check_no_trailing_chinese_period,
        check_plugin_settings_isolation,
        check_glass_surface_invariants,
        check_launcher_icon_invariants,
        check_homebrew_cask,
        check_doc_script_references,
        check_core_localization_parity,
        check_no_press_feedback,
        check_color_token_discipline,
        check_filename_middle_truncation,
        check_app_localization_parity,
    ]
    errors: list[str] = []
    for check in checks:
        errors.extend(check(root))
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description='Check mechanically enforceable Asky repository rules.')
    parser.add_argument('--root', type=Path, default=ROOT, help='Repository root to validate')
    args = parser.parse_args()
    errors = run_all_checks(args.root.resolve())
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print('PASS: all repository rule checks passed (E1-E12)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
