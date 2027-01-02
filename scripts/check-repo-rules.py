#!/usr/bin/env python3
"""Mechanically enforceable repository invariants for Asky.

Replaces prose rules previously maintained in AGENTS.md and .agent-guides/.
Run from anywhere: `python3 scripts/check-repo-rules.py`
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
import os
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


DIRECT_ACTIONS_PROCESS_ALLOWLIST = {
    'Terminal.swift',
    'Shortcuts.swift',
    'ProcessSupport.swift',
}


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

    direct_actions = root / 'Packages/KulaCore/Sources/DirectActions'
    if direct_actions.exists():
        process_re = re.compile(r'\bProcess\s*\(')
        for path in sorted(direct_actions.rglob('*.swift')):
            if path.relative_to(direct_actions).as_posix() in DIRECT_ACTIONS_PROCESS_ALLOWLIST:
                continue
            source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            for match in process_re.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: [E1] direct Foundation.Process instantiation in DirectActions '
                    'is restricted to allowlisted runners'
                )

    app_sources = root / 'App/Sources'
    if app_sources.exists():
        data_contents_re = re.compile(r'\bData\s*\(\s*contentsOf\s*:')
        for path in sorted(app_sources.rglob('*.swift')):
            raw = path.read_text(encoding='utf-8')
            if not data_contents_re.search(raw):
                continue
            source = _swift_code(raw)
            bodies = _find_type_body(source, re.compile(r'\bvar\s+body\s*:\s*some\s+(?:SwiftUI\.)?View\s*\{'))
            for match in data_contents_re.finditer(source):
                if not path.name.endswith('View.swift') and not any(
                        start <= match.start() < start + len(body) for _, body, start in bodies):
                    continue
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: [E1] SwiftUI view must not call Data(contentsOf:) directly; '
                    'move file I/O into a service or store'
                )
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
    settings_dir = root / 'App/Sources/Settings'
    if settings_dir.exists():
        candidates.extend(p for p in sorted(settings_dir.rglob('*.swift'))
                          if 'plugin' in p.relative_to(settings_dir).as_posix().lower())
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
        if path != app_sources / 'SurfaceWindow.swift':
            for match in re.finditer(r'\bNSGlassEffectView\s*\(', source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: instantiate glass surfaces via WindowSurface.glassContentView, not raw NSGlassEffectView'
                )
    floating_surface_files = [
        'SurfaceWindow.swift',
        'LauncherView.swift',
        'ClipboardWindow.swift',
        'ContentPreviewWindow.swift',
        'ChatSourcePreview.swift',
        'ChatShareCard.swift',
        'ChatTextSelection.swift',
    ]
    floating_surface_paths = [app_sources / name for name in floating_surface_files if (app_sources / name).exists()]
    for subdir in ('Launcher', 'QuickActions', 'Agent'):
        surface_dir = app_sources / subdir
        if surface_dir.exists():
            floating_surface_paths.extend(sorted(surface_dir.rglob('*.swift')))
    for path in floating_surface_paths:
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        for match in re.finditer(r'\.blendMode\(\s*\.destinationOut\s*\)', source):
            line = source.count('\n', 0, match.start()) + 1
            errors.append(f'{path.relative_to(root)}:{line}: .destinationOut is forbidden on floating glass surfaces')
    return errors


def check_launcher_icon_invariants(root: Path) -> list[str]:
    """Rule E5: Check command tile geometry, MingCute fallback symbols and the Agent brand asset."""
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
            errors.append('App/Sources/LauncherFunctionIcon.swift: must use bundled artwork or MingCute instead of Image(systemName:)')
    ext_dir = root / 'App/Sources/Settings/Pages/Extensions'
    if ext_dir.exists():
        for ext_file in sorted(ext_dir.rglob('*.swift')):
            ext_src = strip_swift_line_comments(ext_file.read_text(encoding='utf-8'))
            for match in re.finditer(r'\bImage\(\s*systemName\s*:', ext_src):
                line = ext_src.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{ext_file.relative_to(root)}:{line}: plugin settings must use bundled artwork or MingCute instead of Image(systemName:)'
                )
    mingcute_manifest = root / 'scripts/mingcute-icons.json'
    mingcute_swift = root / 'App/Sources/MingCute.swift'
    if mingcute_manifest.exists() and mingcute_swift.exists():
        import json as _json
        manifest_symbols = set(_json.loads(mingcute_manifest.read_text(encoding='utf-8')).get('symbols', {}).keys())
        swift_symbols = set(re.findall(r'^\s*"([^"]+)"\s*:\s*"MingCute-[^"]+"', mingcute_swift.read_text(encoding='utf-8'), re.M))
        # SettingsButton and SettingsIconButton resolve systemImage through MingCute.image,
        # which traps on unknown keys even when the button only appears on an error path.
        button_icon = re.compile(r'\bSettings(?:Icon)?Button\s*\([^{};]*?\bsystemImage:\s*"([^"\\]+)"')
        for source in sorted((root / 'App/Sources/Settings').rglob('*.swift')):
            text = strip_swift_line_comments(source.read_text(encoding='utf-8'))
            for match in button_icon.finditer(text):
                symbol = match.group(1)
                if symbol not in swift_symbols or symbol not in manifest_symbols:
                    line = text.count('\n', 0, match.start(1)) + 1
                    errors.append(f'{source.relative_to(root)}:{line}: unregistered settings MingCute icon {symbol!r}')
        plugin_symbol_sources: list[tuple[str, list[str]]] = []
        wt_path = root / 'Packages/KulaCore/Sources/ToolService/WindowTilingCommand.swift'
        if wt_path.exists():
            wt_syms = sorted(set(re.findall(r'case\s+\.\w+:\s*\([^,]+,\s*[^,]+,\s*"([^"]+)"\)', wt_path.read_text(encoding='utf-8'))))
            plugin_symbol_sources.append(('WindowTilingCommand.swift', wt_syms))
        sa_path = root / 'Packages/KulaCore/Sources/ToolService/SystemActionCatalog.swift'
        if sa_path.exists():
            sa_syms = sorted(set(re.findall(r'sfSymbol:\s*"([^"]+)"', sa_path.read_text(encoding='utf-8'))))
            plugin_symbol_sources.append(('SystemActionCatalog.swift', sa_syms))
        ss_path = root / 'Packages/KulaCore/Sources/ToolService/SystemSettingCatalog.swift'
        if ss_path.exists():
            ss_syms = sorted(set(re.findall(r'iconSymbol:\s*"([^"]+)"', ss_path.read_text(encoding='utf-8'))))
            plugin_symbol_sources.append(('SystemSettingCatalog.swift', ss_syms))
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
    if not re.search(r'^\s*sha256\s+"[a-fA-F0-9]{64}"\s*$', text, re.M):
        errors.append('Casks/asky.rb: must pin an explicit SHA-256, not :no_check')
    if '/releases/latest/' in text or not re.search(r'^\s*version\s+"[0-9][^"]*"', text, re.M):
        errors.append('Casks/asky.rb: must pin a versioned release URL, not /releases/latest/')
    if not re.search(r'^\s*auto_updates\s+true\b', text, re.M):
        errors.append('Casks/asky.rb: must declare `auto_updates true`')
    return errors


def check_doc_script_references(root: Path) -> list[str]:
    """Rule E7: Script paths referenced in active markdown docs must exist on disk."""
    errors: list[str] = []
    doc_candidates = [
        root / 'AGENTS.md',
        root / 'CONTRIBUTING.md',
        *sorted(root.glob('README*.md')),
        *sorted((root / 'docs').glob('*.md')),
        *sorted(root.glob('*/AGENTS.md')),
        *sorted(root.glob('Packages/*/AGENTS.md')),
        *sorted(root.glob('.agent-guides/*.md')),
        *sorted(root.glob('*/.agent-guides/*.md')),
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


def _has_cell_hover_fill(modifiers: list[tuple[str, str]]) -> bool:
    flags = {flag for key, args in modifiers if key in ('.onHover', '.onContinuousHover')
             for flag in re.findall(r'\b(\w+)\s*=(?!=)', args)}
    for key, args in modifiers:
        if key in ('.glassHoverFeedback', '.settingsRowHoverFill', '.hoverEffect'):
            return True
        if key == '.buttonStyle' and not re.fullmatch(r'\(\s*\.pressless\s*\)\s*', args):
            return True
        if key not in ('.background', '.overlay', '.listRowBackground'):
            continue
        # Revealing a trailing action on hover is allowed.
        if key == '.overlay' and not re.search(r'\.fill\b|\.background\b|Color|Rectangle|hoverFill', args):
            continue
        if re.search('hover', args, re.I) or flags.intersection(re.findall(r'\w+', args)):
            return True
    return False


def _settings_cell_hover_errors(rel: str, code: str) -> list[str]:
    """E9: inspect a grouped row's own modifiers, including a Button around its label."""
    if not re.search(r'hover|buttonStyle', code, re.I):
        return []
    grouped = _find_brace_block_spans(code, (
        re.compile(r'\b(?:DSFormCardBlock|DSSectionCard|SettingsDialogCard|SettingsCardRow|SettingsForm|Section)\b\s*(?=[({])'),
        re.compile(r'\bfunc\s+settingsCardRow\b'),
        re.compile(r'\bstruct\s+(?!\w*(?:Menu|Sidebar))\w+Row\b[^{]*:\s*View\b'),
    ))
    errors = []
    # A menu or an independent control can be declared inline inside a Section.
    controls = _find_brace_block_spans(code, (
        re.compile(r'\bMenu\b\s*(?=[({])|\.(?:popover|contextMenu)\b'),
    ))
    for view in re.finditer(r'(?<!\.)\b(\w+)\s*(?=[({]|\.\s*settingsCardRow\b)', code):
        # Skip arguments and trailing closures so a nested icon or menu keeps its feedback.
        end = view.end()
        if code[end] == '(':
            end = _skip_balanced(code, end, '(', ')')
        for prefix in (r'\s*(?=\{)', r'\s*label\s*:\s*(?=\{)'):
            opening = re.compile(prefix).match(code, end)
            if opening:
                end = _skip_balanced(code, opening.end(), '{', '}')
        modifiers = list(_modifier_calls(code, end))
        if not modifiers or not _has_cell_hover_fill(modifiers):
            continue
        name = view[1]
        explicit = ((name.startswith('Settings') and name.endswith('Row') and 'Menu' not in name and 'Sidebar' not in name)
                    or any(key == '.settingsCardRow' for key, _ in modifiers)
                    or (name == 'Button' and re.search(r'\b(?:settingsCardRow|Settings\w*Row)\b', code[view.start():end])))
        if not explicit:
            if not any(start < view.start() < stop for start, stop in grouped):
                continue
            if any(start < view.start() < stop for start, stop in controls):
                continue
            if any(key == '.frame' and re.search(r'\bwidth\s*:', args) for key, args in modifiers):
                continue
            if name == 'Button':
                menu_row = any(key == '.buttonStyle' and re.search(r'SettingsChoiceRowButtonStyle|GlassRowButtonStyle', args)
                               for key, args in modifiers)
                if not menu_row and not re.search(r'\bSpacer\s*\(|maxWidth:\s*\.infinity', code[view.start():end]):
                    continue
            elif name not in ('HStack', 'VStack', 'LabeledContent', 'Toggle', 'frame') and not name.endswith('Row'):
                continue
        line = code.count('\n', 0, view.start()) + 1
        errors.append(f'{rel}:{line}: E9 grouped Settings cells must stay static on hover; '
                      'use .pressless and keep hover feedback on individual controls')
    return errors


def check_no_press_feedback(root: Path) -> list[str]:
    """Rule E9: Keep grouped cells static on hover and allow only centralized press feedback."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors
    forbidden = [
        (re.compile(r'\bisHighlighted\b'), 'AppKit pressed-state styling (isHighlighted)'),
        (re.compile(r'\bpressFill\b'), 'press fill color'),
        (re.compile(r'\bglassPointerFeedback\b'), 'removed press feedback modifier'),
        (re.compile(r'\bpressedOpacity\b'), 'press opacity'),
        (re.compile(r'\bpressedIndex\b'), 'press index tracking'),
        (re.compile(r'\bsetPressedIndex\b'), 'press index tracking'),
        (re.compile(r'\bGlassPressObserverStyle\b'), 'press observer style'),
        (re.compile(r'\.buttonStyle\(\s*\.plain\s*\)'), '.plain dims its label while pressed (use .pressless or .pressScale)'),
    ]
    is_pressed_pat = re.compile(r'\bconfiguration\.isPressed\b')
    allowed_press_scale_pat = re.compile(r'\.buttonPressScale\(\s*configuration\.isPressed\s*\)')
    for path in sorted(app_sources.rglob('*.swift')):
        rel = path.relative_to(root).as_posix()
        raw = path.read_text(encoding='utf-8')
        if rel.startswith('App/Sources/Settings/'):
            errors.extend(_settings_cell_hover_errors(rel, _swift_code(raw)))
        source = strip_swift_line_comments(raw)
        # Only the E45 Settings renderer may pass press state into the shared fill palette.
        if rel == 'App/Sources/Settings/Components/SettingsControls.swift':
            source = source.replace('SettingsActionPhase(pressed: configuration.isPressed, hovered: hovered)', '')
        for pattern, label in forbidden:
            for match in pattern.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: {label} is forbidden; pressing must not change color or opacity'
                )
        if rel != 'App/Sources/GlassPointerFeedback.swift':
            allowed_spans = [(m.start(), m.end()) for m in allowed_press_scale_pat.finditer(source)]
            for match in is_pressed_pat.finditer(source):
                if any(start <= match.start() and match.end() <= end for start, end in allowed_spans):
                    continue
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: ad-hoc pressed-state styling (configuration.isPressed) is forbidden; '
                    'use .buttonPressScale(configuration.isPressed) or .buttonStyle(.pressScale)'
                )
    return errors


COLOR_RAW_ALLOWLIST_FILES = {
    'DesignSystem/Tokens/DSColor.swift',
    'BrandColor.swift',
    'LauncherFunctionIcon.swift',
    'ClipboardColor.swift',
}

# Minimal symbol/block-scoped exemptions for visual-domain palettes embedded inside larger files.
COLOR_RAW_ALLOWLIST_BLOCKS: dict[str, tuple[re.Pattern[str], ...]] = {
    'SurfaceWindow.swift': (
        re.compile(r'\bprivate\s+final\s+class\s+InactiveGlassTintView\b'),
        re.compile(r'\benum\s+SolidWindowPalette\b'),
    ),
    'ChatShareCard.swift': (
        re.compile(r'\bfinal\s+class\s+ShareCardBackdropCache\b'),
        re.compile(r'\bstruct\s+ChatShareCardContent\b'),
        re.compile(r'\bprivate\s+struct\s+ShareCardFrostedGlassStyle\b'),
        re.compile(r'\bprivate\s+struct\s+ChatSharePreviewSheet\b'),
        re.compile(r'\bprivate\s+struct\s+ShareScopeOptionButton\b'),
        re.compile(r'\bprivate\s+struct\s+ShareCircleActionButton\b'),
    ),
    'ChatMarkdownView.swift': (re.compile(r'\bprivate\s+enum\s+ChatSyntaxPalette\b'),),
    'Settings/Pages/Agent/AgentIdentityCards.swift': (re.compile(r'\bvar\s+fallbackBaseColors\s*:\s*\[Color\]'),),
    'ContentPreviewWindow.swift': (re.compile(r'\bprivate\s+static\s+func\s+dynamic\s*\(\s*_\s+light\s*:\s*UInt32'),),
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
                # E45 pairs the neutral light label with the shared three-state capsule fill.
                if (rel.as_posix() == 'App/Sources/Settings/Components/SettingsControlSurface.swift'
                        and source.startswith('Color.primary.opacity(0.88)', match.start())):
                    continue
                line = source.count('\n', 0, match.start()) + 1
                errors.append(f'{rel}:{line}: {label} is forbidden')

        if not path.is_relative_to(app_sources / 'Settings'):
            for match in settings_palette_re.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: non-Settings module must not depend on SettingsPalette (use SolidWindowPalette or BrandTheme)'
                )

        if path.relative_to(app_sources).as_posix() in COLOR_RAW_ALLOWLIST_FILES:
            continue

        exempt_spans = _find_brace_block_spans(source, COLOR_RAW_ALLOWLIST_BLOCKS.get(path.relative_to(app_sources).as_posix(), ()))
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


def _modifier_calls(source: str, start: int):
    """Yield only the view's own modifiers, skipping nested arguments and closures."""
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
        yield source[ws:ident_end], source[ident_end:idx]


def _extract_modifier_chain(source: str, start: int) -> str:
    return ''.join(name + args for name, args in _modifier_calls(source, start))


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
    'systemSettings': 'SystemSettings',
    'windowManagement': 'WindowManagement',
    'snippets': 'Snippets',
    'notepad': 'Notepad',
    'quickActions': 'QuickActions',
    'commands': 'Commands',
    'onboarding': 'Onboarding',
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


def _extract_brace_block(source: str, open_idx: int) -> tuple[int, int] | None:
    """Return (open_idx, close_idx_exclusive) for a balanced `{ ... }` block, ignoring string literals."""
    if open_idx < 0 or open_idx >= len(source) or source[open_idx] != '{':
        return None
    end_idx = _skip_balanced(source, open_idx, '{', '}')
    if end_idx <= open_idx or source[end_idx - 1] != '}':
        return None
    return (open_idx, end_idx)


def _find_type_body(source: str, type_header_pattern: re.Pattern[str]) -> list[tuple[re.Match[str], str, int]]:
    """Return [(match, body_text, body_start_offset)] for Swift declarations matching `type_header_pattern`."""
    results: list[tuple[re.Match[str], str, int]] = []
    for match in type_header_pattern.finditer(source):
        open_idx = source.find('{', match.end() - 1)
        span = _extract_brace_block(source, open_idx)
        if span is None:
            continue
        start, end = span
        results.append((match, source[start:end], start))
    return results


def check_textview_cursor_guard(root: Path) -> list[str]:
    """Rule E13: NSTextView instances in App/Sources must guard cursorUpdate/mouseMoved with ActionArrowCursor.applyIfCovered.

    Prevents I-beam cursor leaks/flicker over floating headers, menus, popovers, and dialogs
    (repeated fixes: 32e582c4, 0095a6bf, adaa1eb8, 2cfd3a9f).
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    raw_textview_re = re.compile(r'\bNSTextView\s*\.\s*scrollableTextView\s*\(|\bNSTextView\s*\(')
    subclass_re = re.compile(r'\bclass\s+([A-Za-z_][A-Za-z0-9_]*)\s*:[^{]*\bNSTextView\b[^{]*\{')
    cursor_override_re = re.compile(r'\boverride\s+func\s+cursorUpdate\s*\(\s*with\b[^{]*\{')
    mouse_moved_override_re = re.compile(r'\boverride\s+func\s+mouseMoved\s*\(\s*with\b[^{]*\{')

    for path in sorted(app_sources.rglob('*.swift')):
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        rel = path.relative_to(root)

        for match in raw_textview_re.finditer(source):
            line = source.count('\n', 0, match.start()) + 1
            errors.append(
                f'{rel}:{line}: [E13] raw NSTextView instantiation leaks I-beam cursor over floating menus; '
                'use an NSTextView subclass guarding cursorUpdate/mouseMoved with ActionArrowCursor.applyIfCovered'
            )

        for match, body, _ in _find_type_body(source, subclass_re):
            cls_name = match.group(1)
            cls_line = source.count('\n', 0, match.start()) + 1
            for method_name, method_re in (('cursorUpdate(with:)', cursor_override_re), ('mouseMoved(with:)', mouse_moved_override_re)):
                m_matches = _find_type_body(body, method_re)
                if not m_matches:
                    errors.append(
                        f'{rel}:{cls_line}: [E13] {cls_name} (: NSTextView) must override {method_name} '
                        'and guard with ActionArrowCursor.applyIfCovered'
                    )
                elif not any('ActionArrowCursor.applyIfCovered' in m_body for _, m_body, _ in m_matches):
                    errors.append(
                        f'{rel}:{cls_line}: [E13] {cls_name}.{method_name} must call ActionArrowCursor.applyIfCovered'
                    )
    return errors


def check_back_button_surfaces(root: Path) -> list[str]:
    """E14: protect the three different back surfaces independently."""
    errors: list[str] = []
    for file, declaration, required, forbidden in (
        ('LauncherView.swift', 'struct LauncherBackButton', ('.contentShape(Rectangle())',),
         ('.background', '.overlay', '.glass', 'Glass', '.onHover')),
        ('Settings/Chrome/SettingsSubpageNavigation.swift', 'struct SettingsSubpageHeader',
         ('.settingsHeaderCircle()',), ()),
        ('Settings/Chrome/SettingsSubpageNavigation.swift', 'func settingsHeaderCircle',
         ('.nativeGlassBackground(in:Circle()', 'fallbackBorderWidth:0.75'), ('scope:.window',)),
        ('Onboarding/OnboardingWindow.swift', 'private var footer',
         ('OnboardingGlass(shape:Circle())',), ()),
        ('Onboarding/OnboardingWindow.swift', 'struct OnboardingGlass',
         ('.nativeGlassBackground(in:shape',), ('scope:.window',)),
    ):
        path = root / 'App/Sources' / file
        if not path.exists():
            continue
        source = _swift_code(path.read_text(encoding='utf-8'))
        bodies = _find_type_body(source, re.compile(r'\b' + declaration + r'\b[^{]*\{'))
        body = ''.join(''.join(block.split()) for _, block, _ in bodies)
        if any(token not in body for token in required) or any(token in body for token in forbidden):
            errors.append(f'{path.relative_to(root)}:1: [E14] {declaration} must preserve circular glass '
                          'in Settings and onboarding and the bare Launcher chevron.')
    return errors


def check_liquid_glass_morphing_invariants(root: Path) -> list[str]:
    """Rule E14: Liquid Glass popovers use single-surface morphing, and non-key SurfacePanel subclasses keep active glass appearance.

    Prevents broken matchedGeometry glass transitions (648651ef, 1922a561, c7684fe3) and washed-out
    inactive glass on non-activating panels (dc772741, d16245b4).
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    forbidden_glass_morph = [
        (re.compile(r'\bfollowsLiquidGlassSetting\b'),
         'Controls must use system glass capability independently of the window backdrop preference'),
        (re.compile(r'\.glassEffectTransition\(\s*\.matchedGeometry\s*\)'),
         '.glassEffectTransition(.matchedGeometry) breaks Liquid Glass menu morphing (use single-surface .glassEffect(.identity))'),
        (re.compile(r'\.glassEffectID\s*\('),
         '.glassEffectID(...) breaks Liquid Glass menu morphing (use single-surface .glassEffect(.identity))'),
    ]
    surface_panel_subclass_re = re.compile(r'\bclass\s+([A-Za-z_][A-Za-z0-9_]*)\s*:[^{]*\bSurfacePanel\b[^{]*\{')
    always_key_re = re.compile(r'\boverride\s+var\s+canBecomeKey\s*:\s*Bool\s*\{\s*true\s*\}')

    for path in sorted(app_sources.rglob('*.swift')):
        source = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        rel = path.relative_to(root)

        if path.name not in {'NativeGlassBackground.swift', 'AppModel.swift', 'AskyPreferencesBridge.swift'}:
            for match in re.finditer(r'\bSurfaceCompatibility\s*\.\s*state\s*\.\s*liquidGlassEnabled\b', source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(f'{rel}:{line}: [E14] Resolve glass through GlassScope instead of reading the backdrop preference directly')

        for pattern, label in forbidden_glass_morph:
            for match in pattern.finditer(source):
                line = source.count('\n', 0, match.start()) + 1
                errors.append(f'{rel}:{line}: [E14] {label}')

        for match, body, _ in _find_type_body(source, surface_panel_subclass_re):
            cls_name = match.group(1)
            cls_line = source.count('\n', 0, match.start()) + 1
            if always_key_re.search(body):
                continue
            if 'matchesActiveAppearance' not in body and 'onActiveAppearanceChange' not in body:
                errors.append(
                    f'{rel}:{cls_line}: [E14] non-key SurfacePanel subclass {cls_name} must wire '
                    'matchesActiveAppearance / onActiveAppearanceChange to avoid washed-out inactive glass'
                )

    quick_bubble = app_sources / 'QuickActions/QuickActionBubble.swift'
    if quick_bubble.exists():
        src = strip_swift_line_comments(quick_bubble.read_text(encoding='utf-8'))
        if r'\.matchesActiveGlassAppearance' not in src:
            errors.append(
                'App/Sources/QuickActions/QuickActionBubble.swift: [E14] QuickActionBubble must propagate '
                r'.environment(\.matchesActiveGlassAppearance, ...) for non-activating glass controls'
            )

    for rel_name in ('ChatSourcePreview.swift', 'ChatTextSelection.swift'):
        p = app_sources / rel_name
        if p.exists():
            src = strip_swift_line_comments(p.read_text(encoding='utf-8'))
            if 'matchesActiveAppearance' not in src:
                errors.append(
                    f'App/Sources/{rel_name}: [E14] glass SurfacePanel must sync panel.matchesActiveAppearance '
                    'with its parent window key state'
                )
    return errors


def check_sent_card_invariants(root: Path) -> list[str]:
    """Rule E15: Sent chat attachment, note, and link cards stay flat without drop shadows or hover lift/recolor.

    Prevents repeated regressions adding shadows or hover animations to sent cards
    (f36bcd41, 2dda22a2, de4f1f93, 0080a4ac, b2e520da, bdf52801).
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    for path in sorted(app_sources.rglob('*.swift')):
        raw = path.read_text(encoding='utf-8')
        if 'Sent' not in raw and 'ChatLinkCard' not in raw:
            continue
        src = _swift_code(raw)
        sent_card_re = re.compile(
            r'\bstruct\s+(SentGridImageTile|SentHeroImageCard|SentTactileFileCard|SentDogEarNoteCard)\s*:[^{]*\{'
        )
        for match, body, start in _find_type_body(src, sent_card_re):
            card_name = match.group(1)
            for m in re.finditer(r'\.shadow\s*\(', body):
                line = src.count('\n', 0, start + m.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: [E15] {card_name} must not add .shadow(...) to sent message cards'
                )
            for m in re.finditer(r'\.(?:offset|scaleEffect)\s*\([^)\n]*hover(?:ing|ed)\b', body):
                line = src.count('\n', 0, start + m.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: [E15] {card_name} must not animate offset/scale on hover'
                )

        for _, body, start in _find_type_body(src, re.compile(r'\bstruct\s+ChatLinkCard\s*:[^{]*\{')):
            for m in re.finditer(r'\.glassHoverFeedback\s*\(([^)]*)\)', body):
                if not re.search(r'illumination\s*:\s*false\b', m.group(1)):
                    line = src.count('\n', 0, start + m.start()) + 1
                    errors.append(
                        f'{path.relative_to(root)}:{line}: [E15] ChatLinkCard .glassHoverFeedback must pass illumination: false (no hover recolor)'
                    )
            for m in re.finditer(r'\.shadow\s*\(', body):
                line = src.count('\n', 0, start + m.start()) + 1
                errors.append(
                    f'{path.relative_to(root)}:{line}: [E15] ChatLinkCard must not add .shadow(...)'
                )
    return errors


def _alert_warning_violations(code: str, relative: str):
    """Only the shared alert primary may request warning ink or fill."""
    if relative in ('DesignSystem/Tokens/DSColor.swift', 'DesignSystem/Components/DSControls.swift'):
        return
    for match in re.finditer(r'\.\s*alertDestructive(?:Hover)?\b', code):
        if relative == 'DesignSystem/Blocks/DSAlertDialog.swift' and re.search(
                r'prominent\s*\?\s*\(\s*destructivePrimary\s*\?\s*$', code[:match.start()]):
            continue
        yield match.start(), 'Reserve warning colors for the destructive primary in DSAlertDialog.'


def check_neutral_action_menus(root: Path) -> list[str]:
    """E44: Keep action controls neutral and route custom action lists through shared rows."""
    errors = []
    destructive = re.compile(r'\brole\s*:\s*(?:[\w.]+\s*)?\.\s*destructive\b|'
                             r'\bdestructive\s*:\s*true\b|\.hasDestructiveAction\s*=(?!=)(?!\s*false\b)')
    red = re.compile(r'\b(?:k(?:Text|Icon|Background)Negative|systemRed)\b|\.\s*red\b|'
                     r'\bDSColor\s*\.\s*(?:(?:Icon|Text)\s*\.\s*danger|Surface\s*\.\s*tagDanger)\b')
    removal = re.compile(r'trash|delet|remov|clear|reset|unbind|disconnect|uninstall|删除|移除|清[空除]|重置|解绑|断开连接|卸载', re.I)
    control = re.compile(r'\b(?:\w*Button|Menu|Label|Image|Text|\w*MenuItem|\w*MenuRow)\s*'
                         r'(?:\.init\s*)?(?=[({])|\.\s*action\s*(?=[({])')
    menu = re.compile(r'\b(?:struct|func|var)\s+\w*(?:Menu(?:Row|Item|Button|Content|List)?|'
                      r'(?:More|Actions?)Popover(?:Row|Item)?)(?:View)?\b[^{}\n]*\{|'
                      r'\.popover\s*\([^{}]*\)\s*\{', re.I)
    shared = re.compile(r'\b(?:ActionMenuButton|MoreActionRowLabel|SettingsRowActions|SettingsMoreMenu|'
                        r'SettingsChoice|SettingsChoiceRowButtonStyle)\b')
    sources = root / 'App/Sources'
    for path in sorted(sources.rglob('*.swift')):
        source = path.read_text(encoding='utf-8')
        code = _swift_code(source)
        rel = path.relative_to(root)

        def fail(at, message):
            errors.append(_runtime_error(rel, code, at, '[E44] ' + message))

        for offset, issue in _alert_warning_violations(code, path.relative_to(sources).as_posix()):
            fail(offset, issue)
        for match in destructive.finditer(code):
            fail(match.start(), 'Remove destructive button roles and AppKit tint flags. Keep confirmation and cancellation.')
        if red.search(code) and removal.search(source):
            labels = _swift_strip_comments(source)
            for call in control.finditer(code):
                end = _scroll_call_end(code, call.end())
                label = re.match(r'\s*label\s*:\s*\{', code[end:])
                if label:
                    end = _skip_balanced(code, end + label.end() - 1, '{', '}')
                if not removal.search(labels[call.start():end] + _extract_modifier_chain(labels, end)):
                    continue
                paint = code[call.start():end] + _extract_modifier_chain(code, end)
                if red.search(paint):
                    fail(call.start(), 'Use neutral ink and background for removal controls.')
        for _, body, start in _find_type_body(code, re.compile(r'\bActionMenuRows\s*(?:\([^{}]*\))?\s*\{')):
            if re.search(r'\bButton\s*[({]|\.onTapGesture\b', body):
                fail(start, 'Use ActionMenuButton inside ActionMenuRows.')
        for declaration, body, start in _find_type_body(code, menu):
            if 'SettingsMoreMenuPresenter.shared.present(' in body and 'struct SettingsMoreMenu:' in declaration.group():
                continue  # The shared trigger hosts the actual rows in a window overlay.
            # Native context menus and content previews do not draw custom action rows.
            if re.search(r'\bButton\s*[({]|\.onTapGesture\b', body) and not shared.search(body) and (
                    re.search(r'\b(?:Lazy)?[HV]Stack\b|\.padding\b|\.onHover\b', body)
                    or re.search(r'Menu(?:Row|Item)', declaration.group(), re.I)):
                fail(start, 'Use ActionMenuRows and ActionMenuButton for custom actions, or SettingsRowActions.')
        row_types = re.compile(r'\bstruct\s+(?:MoreActionRowLabel|ActionMenuButton|SettingsRowActionButton)\s*:[^{]*\{')
        for _, body, start in _find_type_body(code, row_types):
            conditional = re.search(r'\.foreground(?:Style|Color)\s*\([^)]*\?', body)
            if red.search(body) or conditional:
                fail(start, 'Do not override the shared action foreground for individual operations.')
    return errors


def check_more_actions_menu_invariants(root: Path) -> list[str]:
    """Rule E16: Expanded menu rows have icons. Form and right-side actions are text-only.

    Mechanically enforces App/.agent-guides/more-actions.md across Launcher, Clipboard, Preview, and Settings.
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    targets: list[tuple[Path, re.Pattern[str], str]] = [
        (app_sources / 'LauncherActions.swift', re.compile(r'\bstruct\s+MoreActionRowLabel\s*:[^{]*\{'), 'MoreActionRowLabel'),
        (app_sources / 'LauncherActions.swift', re.compile(r'\bstruct\s+LauncherActionsMenu\s*:[^{]*\{'), 'LauncherActionsMenu'),
        (app_sources / 'ClipboardWindow.swift', re.compile(r'\bstruct\s+ClipboardActionsMenu\s*:[^{]*\{'), 'ClipboardActionsMenu'),
        (app_sources / 'LauncherActions.swift', re.compile(r'\bstruct\s+ActionMenuButton\s*:[^{]*\{'), 'ActionMenuButton'),
        (app_sources / 'ContentPreviewWindow.swift', re.compile(r'\bprivate\s+var\s+menu\s*:\s*some\s+View\s*\{'), 'PreviewActionBar.menu'),
    ]
    hstack_re = re.compile(r'\bHStack(?:\s*\([^)]*\))?\s*\{')
    action_icon_re = re.compile(r'\bLauncherActionIconView\s*\(')

    for path, decl_re, label in targets:
        if not path.exists():
            continue
        src = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        rel = path.relative_to(root)
        for _, body, start in _find_type_body(src, decl_re):
            for hm in hstack_re.finditer(body):
                span = _extract_brace_block(body, hm.end() - 1)
                if span is None:
                    continue
                inner = body[span[0] + 1 : span[1] - 1]
                if not action_icon_re.search(inner):
                    line = src.count('\n', 0, start + hm.start()) + 1
                    errors.append(
                        f'{rel}:{line}: [E16] {label} row must render a leading LauncherActionIconView(...)'
                    )

    for path, pattern, label in [
        (app_sources / 'Launcher/LauncherForm.swift', r'\bstruct\s+LauncherFormLayout\b[^{]*\{', 'Form'),
        (app_sources / 'LauncherActions.swift', r'\bswitch\s+model\.secondaryActionPresentation\s*\{', 'Right-side'),
    ]:
        if not path.exists():
            continue
        src = strip_swift_line_comments(path.read_text(encoding='utf-8'))
        for _, body, start in _find_type_body(src, re.compile(pattern)):
            for call in re.finditer(r'\b(?:LauncherActionLabel|actionButton)\s*\(', body):
                end = _skip_balanced(body, call.end() - 1, '(', ')')
                if re.search(r'\b(?:actionIcon|icon)\s*:|\bstyle\s*:\s*\.leading\b', body[call.end():end]):
                    line = src.count('\n', 0, start + call.start()) + 1
                    errors.append(f'{path.relative_to(root)}:{line}: [E16] {label} footer actions must be text-only')
    return errors


def check_shortcut_coordination_invariants(root: Path) -> list[str]:
    """Rule E17: All ShortcutBindingID cases participate in conflict checks; global hotkey syncs check local conflicts; shortcut clear uses standard button.

    Mechanically enforces .agent-guides/plugin-shortcuts.md and docs/plugins.md (fixes: 8e60e942, 98c8fc15).
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    coord_path = app_sources / 'Settings/Architecture/ShortcutCoordinator.swift'
    if coord_path.exists():
        src = strip_swift_line_comments(coord_path.read_text(encoding='utf-8'))
        enum_blocks = _find_type_body(src, re.compile(r'\benum\s+ShortcutBindingID\s*:[^{]*\{'))
        conflict_blocks = _find_type_body(src, re.compile(r'\bfunc\s+conflict\s*\([^)]*\)\s*->\s*String\?\s*\{'))
        if enum_blocks and conflict_blocks:
            enum_body = enum_blocks[0][1]
            conflict_body = conflict_blocks[0][1]
            cases: list[str] = []
            for m in re.finditer(r'^\s*case\s+(.+)$', enum_body, re.M):
                for part in m.group(1).split(','):
                    name_m = re.match(r'\s*([A-Za-z_][A-Za-z0-9_]*)', part)
                    if name_m:
                        cases.append(name_m.group(1))
            for case_name in cases:
                if not re.search(rf'\.{re.escape(case_name)}\b', conflict_body):
                    errors.append(
                        f'App/Sources/Settings/Architecture/ShortcutCoordinator.swift: [E17] ShortcutBindingID.{case_name} '
                        'is not checked inside ShortcutCoordinator.conflict(...)'
                    )

    for path in sorted(app_sources.rglob('*.swift')):
        raw = path.read_text(encoding='utf-8')
        if 'HotKey' not in raw:
            continue
        src = _swift_code(raw)
        sync_fn_re = re.compile(r'\bfunc\s+(sync\w*)\s*\([^)]*\)[^{]*\{')
        for match, body, start in _find_type_body(src, sync_fn_re):
            register = re.search(r'\btry\s+HotKey\s*\(', body)
            if register and not re.search(r'\blocalConflictMessage\s*\(', body[:register.start()]):
                errors.append(_runtime_error(path.relative_to(root), src, start,
                    f'[E17] {match[1]}() registers HotKey without checking localConflictMessage first'))

    ext_dir = app_sources / 'Settings/Pages/Extensions'
    if ext_dir.exists():
        for path in sorted(ext_dir.rglob('*.swift')):
            src = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            rel = path.relative_to(root)
            for match in re.finditer(r'SettingsIconButton\s*\(\s*systemImage\s*:\s*"xmark"', src):
                line = src.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: [E17] use standard SettingsButton(L10n.text("清除")) instead of SettingsIconButton(systemImage: "xmark")'
                )
    return errors


def check_window_and_dialog_invariants(root: Path) -> list[str]:
    """Rule E18: Preserve window opacity/hit-testing, dialog response ordering/chrome, sidebar monochrome icons, menu bar icon hiding, and canonical widths.

    Guards against repeated regressions: 2e82a87e, 0f8e15b2, ed23f6bd, 821dc568, c1b910e9, 975956c6,
    52a61048, dc0ed0c0, d915b8ce, a51a324d.
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'

    settings_window = app_sources / 'Settings/Chrome/SettingsWindow.swift'
    if settings_window.exists():
        src = strip_swift_line_comments(settings_window.read_text(encoding='utf-8'))
        if (not re.search(r'window\.isOpaque\s*=\s*false\b', src)
                or not re.search(r'window\.backgroundColor\s*=\s*\.clear\b', src)):
            errors.append(
                'App/Sources/Settings/Chrome/SettingsWindow.swift: [E18] Settings needs a clear window '
                'for the sidebar backdrop'
            )
        if ('LauncherLayout.shellCornerRadius' not in src
                or 'WindowSurface.clipFrame(' not in src
                or re.search(r'\.cornerRadius\s*=(?!=)', src)):
            errors.append(
                'App/Sources/Settings/Chrome/SettingsWindow.swift: [E18] Clip the shared window frame '
                'to the Launcher radius and leave the individual panes unrounded'
            )
        detail_views = _find_type_body(src, re.compile(r'\bclass\s+SettingsDetailBackgroundView\s*:[^{]*\{'))
        if not any('layer?.isOpaque = true' in body and 'layer?.backgroundColor' in body for _, body, _ in detail_views):
            errors.append(
                'App/Sources/Settings/Chrome/SettingsWindow.swift: [E18] Keep an opaque detail backing '
                'to prevent partial dirty-rect brightening artifacts'
            )
        split_views = _find_type_body(src, re.compile(r'\bclass\s+SettingsSplitView\s*:\s*NSSplitView\s*\{'))
        if (not any('override var dividerColor' in body for _, body, _ in split_views)
                or 'SettingsSplitView()' not in src):
            errors.append(
                'App/Sources/Settings/Chrome/SettingsWindow.swift: [E18] SettingsSplitView must override dividerColor '
                'with an opaque color so the 1pt split seam never leaks desktop pixels or window shadow'
            )

    surface_window = app_sources / 'SurfaceWindow.swift'
    if surface_window.exists():
        src = strip_swift_line_comments(surface_window.read_text(encoding='utf-8'))
        for _, body, start in _find_type_body(src, re.compile(r'\bclass\s+SolidSurfaceContainerView\s*:[^{]*\{')):
            if 'layer?.backgroundColor' not in body:
                line = src.count('\n', 0, start) + 1
                errors.append(
                    f'App/Sources/SurfaceWindow.swift:{line}: [E18] SolidSurfaceContainerView must paint opaque layer?.backgroundColor '
                    'so borderless window edges never become click-through'
                )

    agent_view = app_sources / 'AgentView.swift'
    if agent_view.exists():
        src = strip_swift_line_comments(agent_view.read_text(encoding='utf-8'))
        if 'WindowDragArea()' not in src or '.actionArrowCursor()' not in src:
            errors.append(
                'App/Sources/AgentView.swift: [E18] AI window header must keep WindowDragArea() and .actionArrowCursor()'
            )

    dialog_modifier = app_sources / 'AppDialogModifier.swift'
    if dialog_modifier.exists():
        src = strip_swift_line_comments(dialog_modifier.read_text(encoding='utf-8'))
        resp_m = re.search(r'\bonResponse\s*\(', src)
        clear_m = re.search(r'\bisPresented\s*=\s*false\b', src)
        if resp_m and clear_m and clear_m.start() < resp_m.start():
            line = src.count('\n', 0, clear_m.start()) + 1
            errors.append(
                f'App/Sources/AppDialogModifier.swift:{line}: [E18] invoke onResponse(...) before setting isPresented = false '
                'so optional-derived bindings still hold their target'
            )

    dialog_presenter = app_sources / 'AppDialogPresenter.swift'
    if dialog_presenter.exists():
        src = strip_swift_line_comments(dialog_presenter.read_text(encoding='utf-8'))
        if re.search(r'\bAppDialogCloseButton\b', src):
            errors.append(
                'App/Sources/AppDialogPresenter.swift: [E18] confirmation dialogs (AppDialogCard) must not include a top-right close button'
            )

    settings_dialog = app_sources / 'DesignSystem/Blocks/DSSettingsDialogTemplate.swift'
    if settings_dialog.exists():
        src = strip_swift_line_comments(settings_dialog.read_text(encoding='utf-8'))
        for _, body, start in _find_type_body(src, re.compile(r'\bstruct\s+SettingsDialogBackground\s*:[^{]*\{')):
            if re.search(r'\.solidWindowBackground\([^)]*\)\s*\.shadow\s*\(', body, re.S):
                line = src.count('\n', 0, start) + 1
                errors.append(
                    f'App/Sources/DesignSystem/Blocks/DSSettingsDialogTemplate.swift:{line}: [E18] apply .shadow(...) on the background shape fill, '
                    'never directly on content after .solidWindowBackground(...)'
                )

    sidebar = app_sources / 'Settings/Chrome/SettingsSidebar.swift'
    if sidebar.exists():
        src = strip_swift_line_comments(sidebar.read_text(encoding='utf-8'))
        for pat, desc in (
            (re.compile(r'\bSettingsTile\b'), 'SettingsTile colored badge'),
            (re.compile(r'\bToolIconPalette\b'), 'ToolIconPalette colored fill'),
            (re.compile(r'\.gradient\b'), 'gradient icon tile'),
        ):
            m = pat.search(src)
            if m:
                line = src.count('\n', 0, m.start()) + 1
                errors.append(
                    f'App/Sources/Settings/Chrome/SettingsSidebar.swift:{line}: [E18] sidebar must keep monochrome template icons (found {desc})'
                )

    asky_app = app_sources / 'AskyApp.swift'
    if asky_app.exists():
        src = strip_swift_line_comments(asky_app.read_text(encoding='utf-8'))
        for m in re.finditer(r'\b(?:menu|sub)\s*\.\s*addItem\s*\(\s*withTitle\s*:', src):
            # Look at the next ~6 lines in the same method for hideAutomaticImage(...)
            window_slice = src[m.start() : m.start() + 450]
            if 'hideAutomaticImage(' not in window_slice:
                line = src.count('\n', 0, m.start()) + 1
                errors.append(
                    f'App/Sources/AskyApp.swift:{line}: [E18] menu bar item added via addItem(withTitle:) must call hideAutomaticImage(...)'
                )

    tokens_path = root / 'Packages/KulaCore/Sources/Theme/Tokens.swift'
    if tokens_path.exists():
        src = strip_swift_line_comments(tokens_path.read_text(encoding='utf-8'))
        if re.search(r'\bglassWindowWidth\b', src) and not re.search(r'glassWindowWidth\s*:\s*Double\s*=\s*750\b', src):
            errors.append('Packages/KulaCore/Sources/Theme/Tokens.swift: [E18] WindowMetrics.glassWindowWidth must stay 750 pt')

    return errors


def check_concurrency_and_plist_safety(root: Path) -> list[str]:
    """Rule E19: EventKit fetchReminders callbacks must be @Sendable; project.yml must preserve critical Info.plist guards.

    Prevents Swift 6 EventKit background-queue isolation crash (e5c48e3e), launcher cold-start autofill
    flash (61409872), and Bluetooth permission crash (7b55d4ee).
    """
    errors: list[str] = []

    for base in (root / 'App/Sources', root / 'Packages/KulaCore/Sources'):
        if not base.exists():
            continue
        for path in sorted(base.rglob('*.swift')):
            src = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            rel = path.relative_to(root)
            for m in re.finditer(r'\bfetchReminders\s*\([^)]*\)\s*\{([^\n]*)', src):
                header = m.group(1)
                if '@Sendable' not in header:
                    line = src.count('\n', 0, m.start()) + 1
                    errors.append(
                        f'{rel}:{line}: [E19] EventKit fetchReminders callback runs on a background queue and must be marked @Sendable'
                    )

    project_yml = root / 'project.yml'
    if project_yml.exists():
        text = project_yml.read_text(encoding='utf-8')
        if not re.search(r'^\s*NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac\s*:\s*true\b', text, re.M):
            errors.append(
                'project.yml: [E19] must keep NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac: true to prevent launcher cold-start flash'
            )
        if not re.search(r'^\s*NSBluetoothAlwaysUsageDescription\s*:\s*\S+', text, re.M):
            errors.append(
                'project.yml: [E19] must keep non-empty NSBluetoothAlwaysUsageDescription to prevent Bluetooth permission crash'
            )
    return errors


def check_unlocalized_errors_and_core_keys(root: Path) -> list[str]:
    """Rule E20: Reject raw Chinese error literals and verify static CoreLocalization keys exist in Core.strings.

    Prevents unlocalized errors and missing Core.strings keys from slipping past scripts/check.sh
    (fixes: 5e7d46eb, 720251b1, 756f636c, 31cf57fd).
    """
    errors: list[str] = []

    # Load helper from App/Tests/swift_source_strings.py if available.
    helper_path = root / 'App/Tests/swift_source_strings.py'
    unlocalized_fn = None
    if helper_path.exists():
        import importlib.util as _ilu
        spec = _ilu.spec_from_file_location('_asky_swift_source_strings', helper_path)
        if spec and spec.loader:
            mod = _ilu.module_from_spec(spec)
            spec.loader.exec_module(mod)
            unlocalized_fn = getattr(mod, 'unlocalized_error_literals', None)

    core_keys: set[str] | None = None
    core_strings = root / 'Packages/KulaCore/Sources/Contracts/Resources/zh-Hans.lproj/Core.strings'
    if core_strings.exists():
        core_keys = {k for k, _ in STRINGS_ENTRY.findall(core_strings.read_text(encoding='utf-8'))}

    core_call_re = re.compile(r'\bCoreLocalization\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)"')
    for base in (root / 'App/Sources', root / 'Packages/KulaCore/Sources', root / 'MCPBridge/Sources'):
        if not base.exists():
            continue
        for path in sorted(base.rglob('*.swift')):
            raw = path.read_text(encoding='utf-8')
            source = strip_swift_line_comments(raw)
            rel = path.relative_to(root)
            if unlocalized_fn is not None:
                for line, literal_val in unlocalized_fn(source):
                    errors.append(f'{rel}:{line}: [E20] unlocalized Chinese error literal {literal_val}')
            if core_keys is not None:
                for m in core_call_re.finditer(source):
                    key = m.group(1)
                    if '\\(' in key:
                        continue
                    if key not in core_keys:
                        line = source.count('\n', 0, m.start()) + 1
                        errors.append(f'{rel}:{line}: [E20] CoreLocalization key {key!r} not found in Core.strings')
    return errors


_SWIFT_NONCODE = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\\n])*"', re.S)


def _swift_code(source: str) -> str:
    """Mask comments and literal contents while retaining offsets and string type hints."""
    def mask(match: re.Match[str]) -> str:
        text = match.group()
        blank = re.sub(r'[^\n]', ' ', text)
        return '"' + blank[1:-1] + '"' if text.startswith('"') else blank
    return _SWIFT_NONCODE.sub(mask, source)


def _swift_strip_comments(source: str) -> str:
    """Mask line and block comments while preserving string literals and exact character offsets."""
    def mask(match: re.Match[str]) -> str:
        text = match.group()
        if text.startswith('//') or text.startswith('/*'):
            return re.sub(r'[^\n]', ' ', text)
        return text
    return _SWIFT_NONCODE.sub(mask, source)


def _ime_errors(root: Path, rel: Path, source: str) -> list[str]:
    """E21: Guard each editable text override, even if another method already checks IME."""
    errors = []
    subclass = re.compile(r'\bclass\s+(\w+)\s*:\s*(?:AppKit\.)?NSTextView\b[^{]*\{')
    override = re.compile(r'\boverride\s+(?:public\s+)?func\s+(keyDown|didChangeText)\s*\([^{]*\{')
    for cls, body, start in _find_type_body(source, subclass):
        name = cls.group(1)
        if re.search(r'(?<!\.)\b(?:self\.)?isEditable\s*=\s*false\b', body) and not re.search(r'\bisEditable\s*=\s*true\b', body):
            continue
        # The chat selection base is configured read-only by the Markdown view pool.
        if rel.as_posix() == 'App/Sources/ChatTextSelection.swift' and name == 'ChatSelectableTextView':
            continue
        for method, code, _ in _find_type_body(body, override):
            if re.search(r'\b(?:if|guard)\b[^{};]*\b(?:hasMarkedText\s*\(\s*\)|composing\b)', code):
                continue
            # The existing Notepad override delegates the guard to the Markdown renderer.
            if (rel.as_posix() == 'App/Sources/Notepad/NotepadEditorView.swift'
                    and name == 'NotepadTextView' and method.group(1) == 'didChangeText'
                    and re.sub(r'\s+', '', code) == '{super.didChangeText()applyTypographyToStorage()}'
                    and 'markdown.render(in: self)' in body):
                renderer = root / rel.parent / 'NotepadMarkdown.swift'
                if renderer.exists() and re.search(r'func\s+render\(in editor: NotepadTextView\)\s*\{\s*guard\s+!editor\.hasMarkedText\(\)',
                                                   _swift_code(renderer.read_text(encoding='utf-8'))):
                    continue
            line = source.count('\n', 0, start + method.start()) + 1
            errors.append(f'{rel}:{line}: [E21] {name}.{method.group(1)} must guard hasMarkedText() or composing')
    return errors


def _range_errors(rel: Path, source: str) -> list[str]:
    """E22: Restrict bare .count to identifiable strings, leaving collections alone."""
    errors = []
    for call in re.finditer(r'\bNSRange\s*\(', source):
        end = _skip_balanced(source, call.end() - 1, '(', ')')
        arguments = source[call.end():end]
        for arg in re.finditer(r'\b(location|length)\s*:\s*(?:self\.)?(\w+)\.count\s*(?=[,)])', arguments):
            name = arg.group(2)
            # Prefer the nearest explicit binding over a conventional string name.
            binding = re.compile(rf'\b{re.escape(name)}\s*:\s*(?P<type>\[|[\w.]+)'
                                 rf'|\b(?:let|var)\s+{re.escape(name)}\s*=\s*(?P<value>"|\[|String\s*\(|Data\s*\()')
            hints = list(binding.finditer(source, 0, call.start()))
            if hints:
                last = hints[-1]
                if last['type'] not in ('String', 'Swift.String', 'Substring') and not (
                        last['value'] and last['value'].startswith(('"', 'String'))):
                    continue
            elif name not in ('text', 'string', 'sourceText', 'inputText', 'plainText', 'markdown'):
                continue
            line = source.count('\n', 0, call.end() + arg.start()) + 1
            errors.append(f'{rel}:{line}: [E22] NSRange {arg.group(1)} needs {name}.utf16.count for a String')
    return errors


def _pipe_errors(rel: Path, source: str) -> list[str]:
    """E23: Look for an undrained local Pipe on either stream of the process being waited on."""
    errors = []
    functions = re.compile(r'\b(?:func\s+\w+|init)\s*\([^{]*\{')
    scopes = _find_type_body(source, functions)
    for wait in re.finditer(r'\b(\w+)\.waitUntilExit\s*\(', source):
        start = max((offset for _, body, offset in scopes if offset <= wait.start() < offset + len(body)), default=0)
        before = source[start:wait.start()]
        process = re.escape(wait.group(1))
        streams = {}
        for assignment in re.finditer(rf'\b{process}\.(standardOutput|standardError)\s*=\s*(\w+)', before):
            streams[assignment.group(1)] = assignment.group(2)
        for channel, pipe in streams.items():
            if pipe != 'Pipe' and not re.search(rf'\b{re.escape(pipe)}\s*(?::\s*Pipe\s*)?=\s*Pipe\s*\(', before):
                continue
            handle = rf'\b{re.escape(pipe)}\.fileHandleForReading'
            aliases = re.findall(rf'\b(?:let|var)\s+(\w+)\s*=\s*{handle}\b(?!\.)', before)
            reader = '(?:' + '|'.join([handle] + [rf'\b{re.escape(alias)}' for alias in aliases]) + ')'
            if re.search(rf'{reader}\s*\.\s*(?:readToEnd\(|readDataToEndOfFile\(|readabilityHandler\s*=\s*(?!nil\b)\S|close\()'
                         rf'|\bdrain\s*\(\s*{reader}\b', before):
                continue
            line = source.count('\n', 0, wait.start()) + 1
            errors.append(f'{rel}:{line}: [E23] drain {channel} pipe {pipe} before {process}.waitUntilExit()')
    return errors


def _scroll_call_end(source: str, end: int) -> int:
    if source[end] == '(':
        end = _skip_balanced(source, end, '(', ')')
        while end < len(source) and source[end].isspace():
            end += 1
    if source.startswith('{', end):
        end = _skip_balanced(source, end, '{', '}')
    return end


def _scroll_indicator_errors(rel: Path, source: str) -> list[str]:
    """E24: Check each SwiftUI scroller independently, including nested views."""
    errors = []
    for call in re.finditer(r'\b(?:ScrollView|List)\b(?:\s*\.init)?\s*(?=[({])', source):
        end = _scroll_call_end(source, call.end())
        modifiers = list(_modifier_calls(source, end))
        settings = any(name == '.settingsScrollIndicator' for name, _ in modifiers)
        hidden = any(name == '.scrollIndicators' and re.fullmatch(r'\s*\(\s*\.never\s*\)\s*', args)
                     for name, args in modifiers)
        overlay = any(name in ('.overlay', '.overlayPreferenceValue') and re.search(r'\bFadingScrollIndicator\s*\(', args)
                      for name, args in modifiers)
        if (settings or (hidden and overlay)) and re.search(r'\bScrollIndicatorProbe\s*\(', source[call.end():end]):
            continue
        line = source.count('\n', 0, call.start()) + 1
        errors.append(f'{rel}:{line}: [E24] use AskyScrollView or a shared scroll wrapper. '
                      'Custom layouts need ScrollIndicatorProbe and .settingsScrollIndicator '
                      'or .scrollIndicators(.never) with a FadingScrollIndicator overlay.')
    for match in re.finditer(r'\.scrollIndicators\s*\(\s*(?!\.never\b|\.hidden\b|\s)', source):
        line = source.count('\n', 0, match.start()) + 1
        errors.append(f'{rel}:{line}: [E24] do not enable native scroll indicators. Use AskyScrollView.')
    return errors


def _hover_scroll_errors(rel: Path, source: str) -> list[str]:
    """E25: Catch a direct hover -> highlight -> scrollTo loop within one SwiftUI view."""
    if '.scrollTo' not in source or 'Hover' not in source:
        return []
    errors = []
    view = re.compile(r'\bstruct\s+\w+[^{]*:\s*(?:SwiftUI\.)?View\b[^{]*\{')
    hover = re.compile(r'\.on(?:Continuous)?Hover\s*(?:\([^{}]*\)\s*)?\{')
    change = re.compile(r'\.onChange\s*\(\s*of:\s*(?:self\.)?(\w+(?:\.\w+)*)\s*(?:,\s*initial:\s*\w+\s*)?\)\s*\{')
    for _, body, offset in _find_type_body(source, view):
        hover_bodies = []
        for match in hover.finditer(body):
            span = _extract_brace_block(body, match.end() - 1)
            if span:
                hover_bodies.append(body[span[0]:span[1]])
        for match in change.finditer(body):
            key = match.group(1)
            # Clearing a keyboard-only highlight on hover doesn't select a scroll target.
            write = re.compile(r'(?<![\w.])(?:self\.)?' + re.escape(key) + r'\s*=(?!=|\s*nil\b)')
            if not any(write.search(block) for block in hover_bodies):
                continue
            span = _extract_brace_block(body, match.end() - 1)
            if span and re.search(r'\.scrollTo\s*\(', body[span[0]:span[1]]):
                line = source.count('\n', 0, offset + match.start()) + 1
                errors.append(f'{rel}:{line}: [E25] hover writes {key}, which triggers scrollTo. '
                              'Scroll on a separate navigation request so hovering cannot move the list.')
    return errors


_RUNTIME_SOURCES = ('App/Sources', 'Packages/KulaCore/Sources', 'MCPBridge/Sources')


def check_swift_safety(root: Path) -> list[str]:
    errors = []
    for folder in _RUNTIME_SOURCES:
        for path in sorted((root / folder).rglob('*.swift')):
            source = path.read_text(encoding='utf-8')
            scroll_ui = folder == 'App/Sources' and any(token in source for token in ('ScrollView', 'List', 'scrollIndicators', '.scrollTo'))
            if not scroll_ui and not any(token in source for token in ('NSTextView', 'NSRange', 'waitUntilExit')):
                continue
            code = _swift_code(source)
            rel = path.relative_to(root)
            if scroll_ui:
                errors.extend(_scroll_indicator_errors(rel, code))
                errors.extend(_hover_scroll_errors(rel, code))
            if folder == 'App/Sources' and 'NSTextView' in code:
                errors.extend(_ime_errors(root, rel, code))
            if 'NSRange' in code:
                errors.extend(_range_errors(rel, code))
            if 'waitUntilExit' in code:
                errors.extend(_pipe_errors(rel, code))
    return errors


def _enclosing_func_body(source: str, pos: int) -> tuple[str | None, str]:
    """Return (func_name, body_text) for the innermost Swift func/init enclosing `pos`."""
    best: tuple[int, str | None, str] | None = None
    for match in re.finditer(r'\b(?:func\s+([A-Za-z_][A-Za-z0-9_]*)|init)\b[^{]*\{', source):
        if match.start() > pos:
            break
        open_idx = match.end() - 1
        span = _extract_brace_block(source, open_idx)
        if span is None:
            continue
        start, end = span
        if start <= pos <= end:
            if best is None or start > best[0]:
                best = (start, match.group(1), source[start:end])
    if best is None:
        return None, source
    return best[1], best[2]


def check_glass_surface_fallback_invariants(root: Path) -> list[str]:
    """Rule E26: Floating glass panels must never lose their backdrop when Liquid Glass is disabled.

    Prevents recurring regressions where a SurfacePanel / WindowSurface.glassContentView window
    looks normal with Liquid Glass enabled (via NSGlassEffectView) but turns completely transparent
    when Liquid Glass is turned off (871c107b, screenshot overlay toolbar/inspector/tooltip).
    """
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    surface_window = app_sources / 'SurfaceWindow.swift'
    if surface_window.exists():
        src = strip_swift_line_comments(surface_window.read_text(encoding='utf-8'))
        legacy_bodies = _find_type_body(src, re.compile(r'\bclass\s+LegacySurfaceContainerView\s*:[^{]*\{'))
        if not legacy_bodies:
            errors.append('App/Sources/SurfaceWindow.swift: [E26] LegacySurfaceContainerView is missing')
        else:
            for _, body, start in legacy_bodies:
                line = src.count('\n', 0, start) + 1
                required = (
                    ('NSVisualEffectView', 'an active NSVisualEffectView behind-window blur'),
                    ('.behindWindow', '.behindWindow blendingMode'),
                    ('frostedWindowWashNSColor', 'SolidWindowPalette.frostedWindowWashNSColor'),
                    ('windowBackgroundNSColor', 'SolidWindowPalette.windowBackgroundNSColor opaque fallback'),
                    ('reconcileAppearance', 'reconcileAppearance()'),
                )
                for token, desc in required:
                    if token not in body:
                        errors.append(
                            f'App/Sources/SurfaceWindow.swift:{line}: [E26] LegacySurfaceContainerView must supply {desc} '
                            'so turning off Liquid Glass never produces a transparent window'
                        )
                overlay_m = re.search(r'\bvar\s+extraOverlaySubviews\b[^{]*\{([^}]*)\}', body, re.S)
                if not overlay_m or not all(
                    name in overlay_m.group(1) for name in ('effectView', 'washView', 'hostedContent')
                ):
                    errors.append(
                        f'App/Sources/SurfaceWindow.swift:{line}: [E26] LegacySurfaceContainerView.extraOverlaySubviews '
                        'must exclude effectView, washView, and hostedContent'
                    )

    # Index every SwiftUI View struct across App/Sources and compute which views apply
    # .windowSurfaceBackground(in:) directly or transitively through a child View struct.
    view_struct_re = re.compile(r'\bstruct\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*<[^>]*>)?\s*:[^{]*\bView\b[^{]*\{')
    view_bodies: dict[str, str] = {}
    file_sources: dict[Path, str] = {}
    for path in sorted(app_sources.rglob('*.swift')):
        code = _swift_code(path.read_text(encoding='utf-8'))
        file_sources[path] = code
        for match, body, _ in _find_type_body(code, view_struct_re):
            name = match.group(1)
            view_bodies[name] = view_bodies.get(name, '') + '\n' + body

    views_with_bg: set[str] = {
        name for name, body in view_bodies.items() if '.windowSurfaceBackground(' in body
    }
    changed = True
    while changed:
        changed = False
        for name, body in view_bodies.items():
            if name in views_with_bg:
                continue
            if any(re.search(rf'\b{re.escape(target)}\s*\(', body) for target in views_with_bg):
                views_with_bg.add(name)
                changed = True

    def body_supplies_surface_bg(body: str, local_helpers: set[str] = frozenset()) -> bool:
        if '.windowSurfaceBackground(' in body:
            return True
        if any(re.search(rf'\b{re.escape(view_name)}\s*\(', body) for view_name in views_with_bg):
            return True
        return any(re.search(rf'\b{re.escape(helper)}\s*\(', body) for helper in local_helpers)

    call_re = re.compile(r'\bWindowSurface\.glassContentView\s*\(|\.\s*setSurface\s*\(')
    func_header_re = re.compile(r'\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\b[^{]*\{')
    for path, code in file_sources.items():
        if path == app_sources / 'SurfaceWindow.swift':
            continue
        rel = path.relative_to(root)
        local_helpers: set[str] = set()
        for fm, fbody, _ in _find_type_body(code, func_header_re):
            if '.windowSurfaceBackground(' in fbody:
                local_helpers.add(fm.group(1))
        for match in call_re.finditer(code):
            open_paren = match.end() - 1
            close_paren = _skip_balanced(code, open_paren, '(', ')')
            call_args = code[open_paren:close_paren]
            if '.setSurface' in match.group(0) and re.search(r'\bglass\s*:\s*false\b', call_args):
                continue
            func_name, func_body = _enclosing_func_body(code, match.start())
            if body_supplies_surface_bg(func_body, local_helpers):
                continue
            # Allow a file-local generic helper (e.g. `func install(_ content: some View, ...)`)
            # when every caller in the same file supplies a View with .windowSurfaceBackground.
            delegated_ok = False
            if func_name:
                caller_matches = [
                    m for m in re.finditer(rf'(?<!func\s)\b{re.escape(func_name)}\s*\(', code)
                    if not (match.start() - 50 <= m.start() <= match.end())
                ]
                if caller_matches:
                    delegated_ok = all(
                        body_supplies_surface_bg(_enclosing_func_body(code, cm.start())[1], local_helpers)
                        for cm in caller_matches
                    )
            if not delegated_ok:
                line = code.count('\n', 0, match.start()) + 1
                errors.append(
                    f'{rel}:{line}: [E26] glass window surface ({match.group(0).strip()}...) must pair its hosted '
                    'SwiftUI view with .windowSurfaceBackground(in:) so turning off Liquid Glass keeps a frosted backdrop and border'
                )

    return errors


def _runtime_sources(root: Path, tokens: tuple[str, ...], *, app_only=False):
    for folder in _RUNTIME_SOURCES[:1] if app_only else _RUNTIME_SOURCES:
        for path in sorted((root / folder).rglob('*.swift')):
            source = path.read_text(encoding='utf-8')
            if any(token in source for token in tokens):
                yield path.relative_to(root), _swift_code(source)


def _runtime_error(rel: Path, code: str, pos: int, message: str) -> str:
    line = code.count('\n', 0, pos) + 1
    return f'{rel}:{line}: {message}'


def _execution_scopes(code: str):
    """Yield (opening brace, end, executor) for boundaries, ignoring ordinary nested blocks."""
    actors = _find_type_body(code, re.compile(r'\bactor\s+\w+[^{]*\{'))
    for decl in re.finditer(r'\bfunc\s+\w+\s*(?:<[^{};]+?>\s*)?\(', code):
        # Default closures can contain braces before the function's async/throws clause.
        params_end = _skip_balanced(code, decl.end() - 1, '(', ')')
        tail = re.match(r'([^{};]*)\{', code[params_end:])
        if not tail:
            continue
        start = params_end + tail.end() - 1
        span = _extract_brace_block(code, start)
        if not span:
            continue
        isolated = any(a < start < a + len(b) for _, b, a in actors)
        kind = 'pool' if isolated or re.match(r'\s*async\b', tail[1]) else 'sync'
        yield start, span[1], kind

    calls = re.compile(
        r'(?P<task>\bTask(?:\s*<[^{};]+?>)?(?:\s*\.\s*(?:detached|init))?)'
        r'|\.\s*(?:asyncAfter|async|(?P<sync>sync))\b|\bblockingWork\b'
    )
    for call in calls.finditer(code):
        tail = re.match(r'\s*([({])', code[call.end():])
        if not tail:
            continue
        start = call.end() + tail.end() - 1
        if code[start] == '(':
            # Both Task(priority: ...) { ... } and Task(operation: { ... }).
            end = _skip_balanced(code, start, '(', ')')
            inner = re.search(r'(?:\(|,)\s*(?:(?:operation|execute)\s*:\s*)?\{', code[start:end])
            if inner:
                start += inner.end() - 1
            else:
                trailing = re.match(r'\s*\{', code[end:])
                if not trailing:
                    continue
                start = end + trailing.end() - 1
        span = _extract_brace_block(code, start)
        if span:
            if call['task']:
                kind = 'detached' if 'detached' in call['task'] else 'pool'
            else:
                kind = 'sync' if call['sync'] else 'dispatch'
            yield span[0], span[1], kind


def _executor_at(scopes, pos: int) -> str | None:
    return next((kind for start, end, kind in scopes if start < pos < end), None)


def check_cooperative_pool_blocking(root: Path) -> list[str]:
    """E27: Block cooperative-pool blocking calls and legacy ObjC-throwing FileHandle APIs."""
    errors = []
    methods = ('waitUntilExit', 'readToEnd', 'readDataToEndOfFile')
    blocking = re.compile(r'\.\s*(' + '|'.join(methods) + r')\s*\(')
    getaddrinfo_re = re.compile(r'\bgetaddrinfo\s*\(')
    objc_fh_re = re.compile(r'\.\s*(availableData\b|readDataToEndOfFile\s*\(\s*\))')
    for rel, code in _runtime_sources(root, (*methods, 'availableData', 'getaddrinfo')):
        file_hits: list[tuple[int, str]] = []
        for call in objc_fh_re.finditer(code):
            file_hits.append((
                call.start(),
                _runtime_error(rel, code, call.start(),
                    f'[E27] .{call[1].strip()} throws uncatchable ObjC NSFileHandleOperationException. '
                    'Use throwing read(upToCount:) or readToEnd().'),
            ))
        scopes = sorted(_execution_scopes(code), reverse=True)
        for call in blocking.finditer(code):
            if call[1] == 'readDataToEndOfFile':
                continue
            if _executor_at(scopes, call.start()) in ('pool', 'detached'):
                file_hits.append((
                    call.start(),
                    _runtime_error(rel, code, call.start(),
                        f'[E27] {call[1]} blocks the cooperative pool. Offload to GCD or blockingWork.'),
                ))
        for call in getaddrinfo_re.finditer(code):
            if _executor_at(scopes, call.start()) in ('pool', 'detached'):
                file_hits.append((
                    call.start(),
                    _runtime_error(rel, code, call.start(),
                        '[E27] getaddrinfo blocks the cooperative pool. Offload to GCD or blockingWork.'),
                ))
        file_hits.sort(key=lambda item: item[0])
        errors.extend(msg for _, msg in file_hits)
    return errors


def _preview_blocker_errors(rel: Path, source: str, code: str) -> list[str]:
    """Check the actual JSON when WebKit compiles an inline multiline rule list."""
    errors = []
    for call in re.finditer(r'\bencodedContentRuleList\s*:\s*(\w+)', code):
        declaration = re.search(r'\blet\s+' + call[1] + r'\s*=\s*#?(?=")', code[:call.start()])
        if not declaration:
            continue
        literal = re.match(r'"""(.*?)"""', source[declaration.end():], re.S)
        if not literal:
            continue
        try:
            filters = [rule['trigger']['url-filter'] for rule in json.loads(literal[1])
                       if rule['action']['type'] == 'block']
            if all(any(re.match(pattern, scheme + '://example.org/') for pattern in filters)
                   for scheme in ('http', 'https', 'ws', 'wss')):
                continue
        except (ValueError, TypeError, KeyError, re.error):
            pass
        errors.append(_runtime_error(rel, code, declaration.start(),
            '[E28] Preview WKContentRuleList must block HTTP(S) and WebSocket loads.'))
    return errors


def check_wkwebview_preview_security(root: Path) -> list[str]:
    """E28: Check actual policy definitions, not a comment or an unused import."""
    errors = []
    sites = []
    helpers = {}
    for rel, code in _runtime_sources(root, ('WKWebView', 'loadFileURL', 'allowsContentJavaScript',
                                             'userContentController', 'WKContentRuleList'), app_only=True):
        if 'compileContentRuleList' in code:
            errors.extend(_preview_blocker_errors(rel, (root / rel).read_text(encoding='utf-8'), code))
        for decl, body, _ in _find_type_body(code, re.compile(r'\b(?:enum|class|struct)\s+(\w+)[^{]*\{')):
            if 'allowsContentJavaScript' in body or 'userContentController' in body:
                helpers[decl[1]] = body
        site = re.search(r'\bWKWebView\s*(?:\.\s*init\s*)?\(|\.\s*loadFileURL\s*\(', code)
        if site:
            sites.append((rel, code, site.start()))

    for rel, code, pos in sites:
        policy = code + '\n' + '\n'.join(helpers[name] for name in set(re.findall(r'\b(\w+)\s*\.', code))
                                         if name in helpers)
        if (not re.search(r'\ballowsContentJavaScript\s*=\s*false\b', policy)
                or re.search(r'\ballowsContentJavaScript\s*=\s*true\b', policy)):
            errors.append(_runtime_error(rel, code, pos,
                '[E28] Disable JavaScript with allowsContentJavaScript = false for local previews.'))
        # The add(_:name:) overload registers a script message handler, not a content blocker.
        if not re.search(r'\buserContentController\s*\.\s*add\s*\(\s*[^,)\s][^,)]*\)', policy):
            errors.append(_runtime_error(rel, code, pos,
                '[E28] Attach a remote-blocking WKContentRuleList with userContentController.add before loading.'))
        for call in re.finditer(r'\.\s*loadFileURL\s*\(', code):
            end = _skip_balanced(code, call.end() - 1, '(', ')')
            args = code[call.end():end - 1]
            urls = re.split(r',\s*allowingReadAccessTo\s*:', args)
            if ('deletingLastPathComponent' in args or len(urls) != 2
                    or urls[0].strip() != urls[1].strip()):
                errors.append(_runtime_error(rel, code, call.start(),
                    '[E28] Scope allowingReadAccessTo to the same resolved file, never its parent directory.'))

    gen_service = root / 'Packages/KulaCore/Sources/ToolService/GeneratedFileService.swift'
    if gen_service.exists():
        raw_gen = gen_service.read_text(encoding='utf-8')
        code_gen = _swift_code(raw_gen)
        required_blocked = ('"terminal"', '"command"', '"workflow"', '"app"', '"webloc"')
        missing = [ext for ext in required_blocked if ext not in raw_gen]
        if missing:
            errors.append(
                f'Packages/KulaCore/Sources/ToolService/GeneratedFileService.swift: [E28] must block dangerous '
                f'auto-open extensions: {", ".join(missing)}'
            )
        open_fn = _find_type_body(code_gen, re.compile(r'\bfunc\s+openWithDefaultApp\b[^{]*\{'))
        for _, body, start in open_fn:
            if 'NSWorkspace.shared.open' in body and 'isDangerousToAutoOpen' not in body:
                errors.append(_runtime_error(
                    Path('Packages/KulaCore/Sources/ToolService/GeneratedFileService.swift'),
                    code_gen, start,
                    '[E28] GeneratedFileService.openWithDefaultApp must reject dangerous executable/script extensions before NSWorkspace.shared.open.'
                ))

    for guarded_path in sorted((root / 'App/Sources').rglob('*.swift')):
        if not guarded_path.stem.startswith(('AgentModel', 'ContentPreview', 'GeneratedFile', 'ChatCardFilePreview')):
            continue
        guarded_rel = guarded_path.relative_to(root)
        code = _swift_code(guarded_path.read_text(encoding='utf-8'))
        for call in re.finditer(r'\bNSWorkspace\s*\.\s*shared\s*\.\s*open\s*\(', code):
            errors.append(_runtime_error(
                Path(guarded_rel), code, call.start(),
                '[E28] Preview/generated-file open paths must route through GeneratedFileService.openWithDefaultApp instead of raw NSWorkspace.shared.open.'
            ))
    return errors


WAIT_UNTIL_EXIT_ALLOWLIST = {
    'Packages/KulaCore/Sources/DirectActions/Shortcuts.swift',
    'Packages/KulaCore/Sources/ToolService/LocalAIProcess.swift',
    'Packages/KulaCore/Sources/ToolService/PluginProcess.swift',
    'Packages/KulaCore/Sources/ToolService/PluginWorker.swift',
    'Packages/KulaCore/Sources/ToolService/SystemActionSupport.swift',
}


def check_subprocess_tree_termination(root: Path) -> list[str]:
    """E29: Process-tree termination, bounded waitUntilExit runners, and macOS logout/shutdown safety."""
    errors = []
    modules = {
        'Packages/KulaCore/Sources/DirectActions/ProcessSupport.swift',
        'Packages/KulaCore/Sources/DirectActions/Terminal.swift',
        'Packages/KulaCore/Sources/ToolService/PluginProcess.swift',
    }
    raw_kill = re.compile(r'\b(?:(?:Darwin|Glibc|Foundation|C|libc)\s*\.\s*)?kill\s*\(')
    wait_exit = re.compile(r'\.\s*waitUntilExit\s*\(')
    for rel, code in _runtime_sources(root, ('kill', 'waitUntilExit')):
        if rel.as_posix() not in modules:
            for call in raw_kill.finditer(code):
                if not re.search(r'(?:\bfunc\s+|\.\s*)$', code[:call.start()]):
                    errors.append(_runtime_error(rel, code, call.start(),
                        '[E29] Raw kill can orphan descendants. Use PluginProcessTree.terminate for the process tree.'))
        if rel.as_posix() not in WAIT_UNTIL_EXIT_ALLOWLIST:
            for call in wait_exit.finditer(code):
                errors.append(_runtime_error(rel, code, call.start(),
                    '[E29] Raw waitUntilExit() is restricted to allowlisted bounded process runners.'))

    asky_app = root / 'App/Sources/AskyApp.swift'
    if asky_app.exists():
        code = _swift_code(asky_app.read_text(encoding='utf-8'))
        for _, body, start in _find_type_body(code, re.compile(r'\bfunc\s+applicationShouldTerminate\b[^{]*\{')):
            if re.search(r'\.terminateCancel\b', body):
                errors.append(_runtime_error(
                    Path('App/Sources/AskyApp.swift'), code, start,
                    '[E29] applicationShouldTerminate must never return .terminateCancel for macOS logout/shutdown AppleEvents.'
                ))
    return errors


def _interactive_overlay(code: str, level: re.Match[str]) -> bool:
    """Only exempt an unconditional click-through assignment on the same panel in this block."""
    receiver = level['receiver'] or 'self'
    prefix = r'(?:self\s*\.\s*)?' if receiver == 'self' else re.escape(receiver) + r'\s*\.\s*'
    assignments = re.compile(r'(?<![\w.])' + prefix + r'ignoresMouseEvents\s*=(?!=)\s*(\w+)')
    stack = []
    scopes = {}
    for token in re.finditer(r'[{}]', code):
        if token[0] == '{':
            stack.append(token.start())
        elif stack:
            scopes[stack.pop()] = token.start()
    def enclosing(pos):
        return max((a for a, b in scopes.items() if a < pos < b), default=-1)

    block = enclosing(level.start())
    passive = False
    for assignment in assignments.finditer(code, block + 1, scopes.get(block, len(code))):
        if assignment[1] != 'true':
            return True
        if enclosing(assignment.start()) == block:
            passive = True
    return not passive


def check_ui_lifecycle_and_io_hazards(root: Path) -> list[str]:
    """E30: Avoid retained display links, blocking UI work and stranded overlays."""
    errors = []
    io = re.compile(r'\b(?:NSWorkspace\s*\.\s*shared\s*\.\s*(?:icon\s*\(\s*forFile\s*:|urlForApplication\s*\()'
                    r'|FileManager\s*\.\s*default\s*\.\s*fileExists\s*\()')
    level = re.compile(r'(?:(?P<receiver>\b\w+)\s*\.\s*)?\blevel\s*=\s*(?:NSWindow\s*\.\s*Level\s*)?\.\s*screenSaver\b')
    for rel, code in _runtime_sources(root, ('displayLink', 'runModal', 'screenSaver', 'NSWorkspace',
                                             'fileExists'), app_only=True):
        for call in re.finditer(r'\.\s*displayLink\s*\(\s*target\s*:\s*self\b', code):
            errors.append(_runtime_error(rel, code, call.start(),
                '[E30] CADisplayLink retains its target. Pass a weak target proxy instead of self.'))
        panel = r'NS(?:Open|Save)Panel'
        names = set(re.findall(r'\b(\w+)\s*(?::\s*|=\s*)(?:AppKit\.)?' + panel + r'\b', code))
        receivers = [panel + r'\s*(?:\.\s*init\s*)?\(\s*\)', *names]
        for call in re.finditer(r'\b(?:' + '|'.join(receivers) + r')\s*[?!]?\s*\.\s*runModal\s*\(', code):
            errors.append(_runtime_error(rel, code, call.start(),
                '[E30] Use beginSheetModal or begin instead of blocking file panels with runModal().'))
        if io.search(code):
            views = re.compile(r'\bstruct\s+\w+[^{]*:\s*[^{]*\bView\b[^{]*\{')
            bodies = re.compile(r'\bvar\s+body\s*:\s*some\s+(?:SwiftUI\.)?View\s*\{')
            for _, view, base in _find_type_body(code, views):
                for _, body, offset in _find_type_body(view, bodies):
                    if not io.search(body):
                        continue
                    scopes = sorted(_execution_scopes(body), reverse=True)
                    for call in io.finditer(body):
                        if _executor_at(scopes, call.start()) in ('dispatch', 'detached'):
                            continue
                        errors.append(_runtime_error(rel, code, base + offset + call.start(),
                            '[E30] Move synchronous NSWorkspace/FileManager I/O out of SwiftUI View.body.'))
        if 'didResignActiveNotification' not in code or 'activeSpaceDidChangeNotification' not in code:
            for match in level.finditer(code):
                if _interactive_overlay(code, match):
                    errors.append(_runtime_error(rel, code, match.start(),
                        '[E30] Interactive .screenSaver overlays must handle both didResignActiveNotification '
                        'and activeSpaceDidChangeNotification.'))
    return errors


def check_animation_timeline_discipline(root: Path) -> list[str]:
    """Rule E31: TimelineView(.animation...) in App/Sources must specify both minimumInterval: and paused:."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors
    timeline_re = re.compile(r'\bTimelineView\s*\(')
    for path in sorted(app_sources.rglob('*.swift')):
        code = _swift_code(path.read_text(encoding='utf-8'))
        rel = path.relative_to(root)
        for match in timeline_re.finditer(code):
            open_paren = match.end() - 1
            close_end = _skip_balanced(code, open_paren, '(', ')')
            args = code[open_paren + 1 : max(open_paren + 1, close_end - 1)]
            if '.animation' not in args:
                continue
            if 'minimumInterval:' not in args or 'paused:' not in args:
                errors.append(_runtime_error(
                    rel, code, match.start(),
                    '[E31] TimelineView(.animation...) must explicitly specify both minimumInterval: and paused: '
                    'to avoid uncapped 120Hz or background idle rendering.'
                ))
    return errors


def check_menu_navigation_and_settings_bindings(root: Path) -> list[str]:
    """Rule E32: Menus/pickers clamp selection without modulo wrap, and Settings text fields never bind $app.settings.* directly."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if not app_sources.exists():
        return errors

    modulo_count_re = re.compile(r'%\s*(?:[A-Za-z0-9_.]+\.)?count\b')
    for path in sorted(app_sources.rglob('*.swift')):
        raw = path.read_text(encoding='utf-8')
        if '%' not in raw:
            continue
        code = _swift_code(raw)
        rel = path.relative_to(root)
        menus = _find_type_body(code, re.compile(r'\b(?:class|struct|enum)\s+\w*(?:Menu|Picker)\w*[^{]*\{'))
        for match in modulo_count_re.finditer(code):
            if 'Menu' not in path.name and 'Picker' not in path.name and not any(
                    start <= match.start() < start + len(body) for _, body, start in menus):
                continue
            errors.append(_runtime_error(
                rel, code, match.start(),
                '[E32] Scrollable menus and pickers must clamp selection at ends (use MenuSelectionNavigation), '
                'never wrap around with % *.count.'
            ))

    settings_dir = app_sources / 'Settings'
    if settings_dir.exists():
        field_re = re.compile(r'\b(?:SettingsTextField|TextField)\s*\(')
        for path in sorted(settings_dir.rglob('*.swift')):
            code = _swift_code(path.read_text(encoding='utf-8'))
            rel = path.relative_to(root)
            for match in field_re.finditer(code):
                open_paren = match.end() - 1
                close_end = _skip_balanced(code, open_paren, '(', ')')
                args = code[open_paren + 1 : max(open_paren + 1, close_end - 1)]
                if '$app.settings.' in args:
                    errors.append(_runtime_error(
                        rel, code, match.start(),
                        '[E32] Settings text fields must not bind directly to $app.settings.* (causes per-keystroke full settings writes); '
                        'use local @State with debounced/commit persistence.'
                    ))
    return errors


def check_resource_and_timer_leak_guards(root: Path) -> list[str]:
    """Rule E33: Guard against strong Timer(target: self), leaking dlopen(), and missing memory-pressure cache purges."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    if app_sources.exists():
        timer_re = re.compile(r'\bTimer(?:\s*\.\s*scheduledTimer)?\s*\(')
        for path in sorted(app_sources.rglob('*.swift')):
            code = _swift_code(path.read_text(encoding='utf-8'))
            rel = path.relative_to(root)
            for match in timer_re.finditer(code):
                open_paren = match.end() - 1
                close_end = _skip_balanced(code, open_paren, '(', ')')
                args = code[open_paren + 1 : max(open_paren + 1, close_end - 1)]
                if re.search(r'\btarget\s*:\s*self\b', args) and re.search(r'\bselector\s*:', args):
                    errors.append(_runtime_error(
                        rel, code, match.start(),
                        '[E33] Timer(target: self, selector:) creates a retain cycle. Use a block-based Timer with [weak self].'
                    ))

    dlopen_re = re.compile(r'\bdlopen\s*\(')
    static_let_init_re = re.compile(r'\bstatic\s+let\b[^;{}]*=\s*$')
    for rel, code in _runtime_sources(root, ('dlopen',)):
        for match in dlopen_re.finditer(code):
            prefix = code[max(0, match.start() - 160) : match.start()]
            if static_let_init_re.search(prefix):
                continue
            func_name, func_body = _enclosing_func_body(code, match.start())
            if func_name is None:
                # Inside a computed property or top-level block: require dlclose inside its innermost braces.
                open_brace = code.rfind('{', 0, match.start())
                span = _extract_brace_block(code, open_brace) if open_brace != -1 else None
                scope_body = code[span[0]:span[1]] if span and span[0] <= match.start() < span[1] else ''
            else:
                scope_body = func_body
            if 'dlclose(' not in scope_body:
                errors.append(_runtime_error(
                    rel, code, match.start(),
                    '[E33] dlopen() must either be stored in a one-time `static let` handle or paired with dlclose() in the same function.'
                ))

    asky_app = root / 'App/Sources/AskyApp.swift'
    if asky_app.exists():
        code = _swift_code(asky_app.read_text(encoding='utf-8'))
        pressure_fns = _find_type_body(code, re.compile(r'\bfunc\s+handleMemoryPressure\b[^{]*\{'))
        if not pressure_fns:
            errors.append('App/Sources/AskyApp.swift: [E33] handleMemoryPressure is missing')
        else:
            required_purges = (
                'ScreenshotBackdropStore.shared.purge()',
                'PreviewGradients.purge()',
                'ShareCardBackdropCache.shared.purge()',
            )
            for _, body, start in pressure_fns:
                for call in required_purges:
                    if call not in body:
                        errors.append(_runtime_error(
                            Path('App/Sources/AskyApp.swift'), code, start,
                            f'[E33] handleMemoryPressure must call {call} to release large image caches under memory pressure.'
                        ))
    return errors


def check_gui_drawing_and_recursion_safety(root: Path) -> list[str]:
    """Rule E34: Block unsafe NSString.draw in custom drawing, risky font/event force-unwraps, and unbounded recursion."""
    errors: list[str] = []
    app_sources = root / 'App/Sources'
    unsafe_draw_re = re.compile(r'\.draw\s*\([^)]*\b(?:withAttributes|attributes)\s*:')
    force_font_re = re.compile(r'\bNSFont\s*\(\s*name\s*:[^)]*\)\s*!')
    force_event_re = re.compile(r'\bCGEventType\s*\(\s*rawValue\s*:\s*~\s*0\s*\)\s*!')

    if app_sources.is_dir():
        for path in sorted(app_sources.rglob('*.swift')):
            rel = path.relative_to(root)
            code = strip_swift_line_comments(path.read_text(encoding='utf-8'))
            for m in unsafe_draw_re.finditer(code):
                errors.append(_runtime_error(
                    rel, code, m.start(),
                    '[E34] Avoid NSString.draw(at:/in:/with:attributes:) in App/Sources (can trigger CoreText '
                    'TAttributes::ApplyFont NSInvalidArgumentException on macOS 26/27). Use CoreText '
                    'CFAttributedStringCreate + CTLineDraw / CTFrameDraw instead.'
                ))
            for m in force_font_re.finditer(code):
                errors.append(_runtime_error(
                    rel, code, m.start(),
                    '[E34] Do not force-unwrap NSFont(name:...)!. Provide a system font fallback.'
                ))
            for m in force_event_re.finditer(code):
                errors.append(_runtime_error(
                    rel, code, m.start(),
                    '[E34] Do not force-unwrap CGEventType(rawValue: ~0)!. Query explicit CGEventType cases instead.'
                ))

    chat_md = root / 'App/Sources/ChatMarkdownView.swift'
    if chat_md.is_file():
        code = strip_swift_line_comments(chat_md.read_text(encoding='utf-8'))
        if 'maxNestingDepth' not in code or 'capBlockNestingDepth' not in code:
            errors.append(
                'App/Sources/ChatMarkdownView.swift: [E34] ChatMarkdownView must preserve maxNestingDepth '
                'and capBlockNestingDepth guards against deep Markdown recursion stack overflow.'
            )

    plugin_fields = root / 'App/Sources/Launcher/PluginFields.swift'
    if plugin_fields.is_file():
        code = strip_swift_line_comments(plugin_fields.read_text(encoding='utf-8'))
        if 'maxDepth' not in code:
            errors.append(
                'App/Sources/Launcher/PluginFields.swift: [E34] PluginFields must preserve maxDepth '
                'recursion guard for nested group fields.'
            )

    return errors


def check_voice_permissions(root: Path) -> list[str]:
    """Rule E19: Keep TCC descriptions and hardened-runtime audio input on the Asky target."""
    if not (root / 'project.yml').is_file():
        return ['project.yml: [E19] Missing Asky target']
    project = (root / 'project.yml').read_text(encoding='utf-8')
    target = re.search(r'(?ms)^  Asky:\n(.*?)(?=^  \S|\Z)', project)
    body = target[1] if target else ''
    info = re.search(r'(?ms)^    info:\n(.*?)(?=^    \S|\Z)', body)
    entitlements = re.search(r'(?ms)^    entitlements:\n(.*?)(?=^    \S|\Z)', body)
    keys = ('NSMicrophoneUsageDescription', 'NSSpeechRecognitionUsageDescription')
    errors = []
    for key in keys:
        value = re.search(rf'(?m)^        {key}:[ \t]*([^\n#]*)', info[1] if info else '')
        if not value or not value[1].strip(' "\''):
            errors.append(f'project.yml: [E19] missing Asky {key}')
    if not entitlements or not re.search(
        r'(?m)^        com\.apple\.security\.device\.audio-input: +true *$', entitlements[1]
    ):
        errors.append('project.yml: [E19] Asky requires the audio-input entitlement')
    for language in BUNDLED_LANGUAGES:
        path = root / f'App/Resources/{language}.lproj/InfoPlist.strings'
        values = dict(STRINGS_ENTRY.findall(path.read_text(encoding='utf-8'))) if path.is_file() else {}
        for key in keys:
            if not values.get(key, '').strip():
                errors.append(f'{path.relative_to(root)}: [E19] missing {key}')
    return errors


def check_subagent_and_parallel_invariants(root: Path) -> list[str]:
    """Rule E35: Guard subagent 1-level read-only boundary, bounded ConcurrencyLimiter TaskGroups, and zero-residency forms."""
    errors: list[str] = []

    runner_rel = Path('Packages/KulaCore/Sources/AgentHost/NativeSubagentRunner.swift')
    runner_path = root / runner_rel
    if runner_path.is_file():
        raw = runner_path.read_text(encoding='utf-8')
        code = _swift_code(raw)
        uncommented = _swift_strip_comments(raw)
        forbidden_decl = re.search(r'\bforbiddenSubagentToolNames\b[^=\n]*=\s*\[', code)
        if not forbidden_decl:
            errors.append(f'{runner_rel}:1: [E35] NativeSubagentRunner must declare forbiddenSubagentToolNames')
        else:
            open_bracket = forbidden_decl.end() - 1
            close_bracket = _skip_balanced(code, open_bracket, '[', ']')
            list_slice = uncommented[open_bracket:close_bracket]
            has_subtask = ('researchSubtaskToolName' in list_slice) or ('"research_subtask"' in list_slice)
            required_literals = ('"soul_update"', '"ask_user"', '"file_create"', '"memory_save"', '"memory_correct"', '"memory_forget"')
            missing = [item for item in required_literals if item not in list_slice]
            if not has_subtask:
                missing.insert(0, 'researchSubtaskToolName')
            if missing:
                errors.append(_runtime_error(
                    runner_rel, code, forbidden_decl.start(),
                    f'[E35] forbiddenSubagentToolNames must exclude {", ".join(missing)} to prevent recursion and subagent writes.'
                ))

        eligible_fns = _find_type_body(code, re.compile(r'\bfunc\s+eligibleTools\b[^{]*\{'))
        if not eligible_fns:
            errors.append(f'{runner_rel}:1: [E35] NativeSubagentRunner.eligibleTools filter function is missing')
        else:
            for _, body, start in eligible_fns:
                if (not re.search(r'\.agentExposable\b', body)
                        or not re.search(r'\.effect\s*==\s*\.read\b', body)
                        or not re.search(r'\.confirmation\s*==\s*\.never\b', body)
                        or not re.search(r'!\s*(?:Self\.)?forbiddenSubagentToolNames\.contains\s*\(', body)):
                    errors.append(_runtime_error(
                        runner_rel, code, start,
                        '[E35] NativeSubagentRunner.eligibleTools must enforce agentExposable, .effect == .read, '
                        '.confirmation == .never, and !forbiddenSubagentToolNames.contains(...).'
                    ))

        for def_call in re.finditer(r'\bdefinitions\s*\(', code):
            open_paren = def_call.end() - 1
            close_paren = _skip_balanced(code, open_paren, '(', ')')
            args = code[open_paren + 1 : max(open_paren + 1, close_paren - 1)]
            if not re.search(r'\bincludeBuiltins\s*:\s*false\b', args):
                errors.append(_runtime_error(
                    runner_rel, code, def_call.start(),
                    '[E35] Subagent tool schema construction must pass includeBuiltins: false to strip built-in recursion/ask tools.'
                ))

    soul_rel = Path('Packages/KulaCore/Sources/Adapters/SoulUpdateTool.swift')
    soul_path = root / soul_rel
    if soul_path.is_file():
        code = _swift_code(soul_path.read_text(encoding='utf-8'))
        if not re.search(r'\bexternallyExposable\s*:\s*false\b', code):
            errors.append(f'{soul_rel}:1: [E35] SoulUpdateTool must keep externallyExposable: false')

    agent_host_dir = root / 'Packages/KulaCore/Sources/AgentHost'
    if agent_host_dir.is_dir():
        group_re = re.compile(r'\bwith(?:Throwing)?TaskGroup\b')
        for path in sorted(agent_host_dir.rglob('*.swift')):
            rel = path.relative_to(root)
            code = _swift_code(path.read_text(encoding='utf-8'))
            for match in group_re.finditer(code):
                func_name, _ = _enclosing_func_body(code, match.start())
                if rel == runner_rel and func_name == 'withTimeout':
                    continue
                cursor = match.end()
                while cursor < len(code) and code[cursor].isspace():
                    cursor += 1
                if cursor < len(code) and code[cursor] == '(':
                    cursor = _skip_balanced(code, cursor, '(', ')')
                open_brace = code.find('{', cursor)
                span = _extract_brace_block(code, open_brace) if open_brace != -1 else None
                group_body = code[span[0]:span[1]] if span else ''
                if not (re.search(r'\bConcurrencyLimiter\b', group_body)
                        and re.search(r'\bwith(?:Cancellable)?Permit\b', group_body)):
                    errors.append(_runtime_error(
                        rel, code, match.start(),
                        '[E35] TaskGroup fan-out in AgentHost must gate concurrent work through ConcurrencyLimiter.'
                    ))

    schema_rel = Path('Packages/KulaCore/Sources/LocalStore/Schema.swift')
    schema_path = root / schema_rel
    if schema_path.is_file():
        raw = schema_path.read_text(encoding='utf-8')
        code = _swift_code(raw)
        uncommented = _swift_strip_comments(raw)
        if 'CREATE TABLE IF NOT EXISTS suspended_agent_tasks' not in uncommented:
            errors.append(f'{schema_rel}:1: [E35] Schema must define suspended_agent_tasks table DDL')
        else:
            ddl_tokens = {'suspended_agent_tasks'}
            for const_match in re.finditer(r'\blet\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*"""', uncommented):
                end_quote = uncommented.find('"""', const_match.end())
                if end_quote != -1 and 'suspended_agent_tasks' in uncommented[const_match.end():end_quote]:
                    ddl_tokens.add(const_match.group(1))
            mig_match = re.search(r'\bmigrations\s*:\s*\[\s*String\s*\]\s*=\s*\[', code)
            mig_slice = ''
            if mig_match:
                open_b = mig_match.end() - 1
                close_b = _skip_balanced(code, open_b, '[', ']')
                mig_slice = uncommented[open_b:close_b]
            ensure_fns = _find_type_body(code, re.compile(r'\bfunc\s+ensureRequiredTables\b[^{]*\{'))
            ensure_slice = ''
            if ensure_fns:
                _, _, start = ensure_fns[0]
                open_brace = code.find('{', start)
                span = _extract_brace_block(code, open_brace) if open_brace != -1 else None
                if span:
                    ensure_slice = uncommented[span[0]:span[1]]
            if not any(tok in mig_slice for tok in ddl_tokens):
                errors.append(f'{schema_rel}:1: [E35] suspended_agent_tasks must be registered in Schema.migrations')
            if not any(tok in ensure_slice for tok in ddl_tokens):
                errors.append(f'{schema_rel}:1: [E35] suspended_agent_tasks must be self-healed in Schema.ensureRequiredTables')

    sweeper_rel = Path('Packages/KulaCore/Sources/ToolService/ManagedStorageSweeper.swift')
    sweeper_path = root / sweeper_rel
    if sweeper_path.is_file():
        code = _swift_code(sweeper_path.read_text(encoding='utf-8'))
        if not (re.search(r'\bSuspendedTaskStore\s*\(', code) and re.search(r'\.purgeExpired\s*\(', code)):
            errors.append(f'{sweeper_rel}:1: [E35] ManagedStorageSweeper must invoke SuspendedTaskStore(...).purgeExpired(...)')

    for path in sorted((root / 'App/Sources').rglob('*.swift')):
        rel = path.relative_to(root)
        raw = path.read_text(encoding='utf-8')
        if 'active:' not in raw and not re.search(r'\bactive\s+:', raw):
            continue
        code = _swift_code(raw)
        forms = []
        for call in re.finditer(r'\b(?:ChatReplyView|FormSnapshot|init)\s*\(', code):
            end = _skip_balanced(code, call.end() - 1, '(', ')')
            if call[0].startswith('init') and 'formAnswers' not in code[call.start():end]:
                continue
            forms.append((call.start(), end))
        for match in re.finditer(r'\bactive\s*:', code):
            if not any(a <= match.start() < b for a, b in forms):
                continue
            cursor = match.end()
            depth = 0
            while cursor < len(code):
                ch = code[cursor]
                if ch in '([':
                    depth += 1
                elif ch in ')]':
                    if depth == 0:
                        break
                    depth -= 1
                elif ch == ',' and depth == 0:
                    break
                cursor += 1
            expr = code[match.end():cursor]
            if re.search(r'\bisRunning\b', expr) or 'formIsActive(' not in expr:
                errors.append(_runtime_error(
                    rel, code, match.start(),
                    '[E35] Inline form active state must use model.formIsActive(...) without gating on global isRunning.'
                ))

    return errors


_CARD_TEMPLATES = Path('App/Sources/Agent/CardTemplates')
_CARD_DECL = re.compile(r'\bstruct\s+((?:Chat|ToolResult|AI|Assistant)\w*Card(?:View)?)\b[^{]*:\s*(?:SwiftUI\.)?View\b[^{]*\{')
_CARD_CATALOG = Path('App/Tests/ChatCardCatalogRegression.swift')


def _card_catalog_errors(root: Path) -> list[str]:
    """Check source fixtures even on hosts without an Xcode build. The renderer also checks mounted samples."""
    errors = []
    catalog = root / _CARD_CATALOG
    samples = _swift_code(catalog.read_text(encoding='utf-8')) if catalog.is_file() else ''
    contracts = (
        ('Packages/KulaCore/Sources/Contracts/ToolResultCard.swift', 'Kind',
         r'\bcard\s*\(\s*"[^"]*"\s*,\s*\.(\w+)\s*,', 'ToolResultCard.Kind'),
        ('App/Sources/ChatForm.swift', 'Kind', r'\bfield\s*\(\s*\.(\w+)\s*,', 'ChatForm.Field.Kind'),
        ('Packages/KulaCore/Sources/Contracts/Tools.swift', 'DataSourceID',
         r'\.(\w+)\s*:\s*"', 'DataSourceID'),
    )
    renderers = {
        'ToolResultCard.Kind': ('ToolResultCardView.swift', r'\w+\.kind'),
        'ChatForm.Field.Kind': ('ChatFormView.swift', r'\w+\.type'),
        'DataSourceID': ('DataSourceIcon.swift', r'source'),
    }
    for rel, enum, fixture, label in contracts:
        path = root / rel
        if not path.is_file():
            continue
        code = _swift_code(path.read_text(encoding='utf-8'))
        # Only the first Kind belongs to the card. Action.Kind and decoder switches are independent.
        declaration = re.search(r'\benum\s+' + enum + r'\b([^{]*)\{', code)
        if not declaration or 'CaseIterable' not in declaration[1]:
            errors.append(f'{rel}:1: [E36] {label} must be CaseIterable for catalog coverage.')
            continue
        start = declaration.end() - 1
        body = code[start:_skip_balanced(code, start, '{', '}')]
        cases = set()
        for match in re.finditer(r'\bcase\s+(\w+(?:\s*=\s*"[^"]*")?(?:\s*,\s*\w+(?:\s*=\s*"[^"]*")?)*)', body):
            cases.update(part.split('=')[0].strip() for part in match[1].split(','))
        missing = cases - set(re.findall(fixture, samples))
        if missing or not cases:
            names = ', '.join(sorted(missing)) or 'no cases found'
            errors.append(f'{_CARD_CATALOG}:1: [E36] Missing real {label} samples: {names}.')
        # A sample alone cannot satisfy E36. Each renderer must explicitly handle every case.
        filename, subject = renderers[label]
        renderer = Path('App/Sources') / filename
        if not (root / renderer).is_file():
            continue
        code = _swift_code((root / renderer).read_text(encoding='utf-8'))
        switches = _find_type_body(code, re.compile(r'\bswitch\s+' + subject + r'\s*\{'))
        if not switches:
            errors.append(f'{renderer}:1: [E36] Missing exhaustive {label} rendering switch.')
        for _, block, offset in switches:
            patterns = re.findall(r'\bcase\s+([^:{}]+):', block)
            handled = set(re.findall(r'\.(\w+)', ' '.join(patterns)))
            if cases - handled:
                line = code.count('\n', 0, offset) + 1
                names = ', '.join(sorted(cases - handled))
                errors.append(f'{renderer}:{line}: [E36] Missing {label} rendering cases: {names}.')
    return errors


_CARD_TITLE_MARKS = re.compile(r'[?？¿!！¡·]|[。.]$')


def _card_title_errors(root: Path, rel: Path, source: str) -> list[str]:
    """Read only display-title expressions, never document content, form questions or detail labels."""
    code = _swift_code(source)
    ranges = []
    if rel.name == 'ConfirmationCenter.swift':
        for _, body, offset in _find_type_body(code, re.compile(r'\bfunc\s+title\s*\([^{]*\{')):
            ranges.append((offset, offset + len(body)))
    for _, body, offset in _find_type_body(code, re.compile(
            r'\b(?:func|var)\s+\w*(?:headerTitle|categoryTitle)\b[^{\n]*\{', re.I)):
        ranges.append((offset, offset + len(body)))
    for match in re.finditer(r'(?:\bChatCardTitle\s*)?\.(?:plain|fileName)\s*\(', code):
        if 'ChatCard' in code:
            ranges.append((match.end(), _skip_balanced(code, match.end() - 1, '(', ')')))
    title_assignment = r'\b(?:headerTitle|categoryTitle)\s*(?::\s*String\s*)?[:=]\s*'
    if 'ChatCardHeader(' in code or rel.name in ('ApprovalCardPresentation.swift', 'ToolResultCardView.swift'):
        title_assignment += r'|\b(?:let|var)\s+title\s*(?::\s*String\s*)?=\s*'
    for match in re.finditer(title_assignment + r'|ChatCardHeader\s*\(\s*title\s*:\s*', code):
        # Include ternary branches and concatenated literals on the title line.
        ranges.append((match.end(), match.end() + len(re.split(r'\n|,\s*\w+\s*:', code[match.end():], 1)[0])))
    errors = []
    keys = set()
    for match in _SWIFT_NONCODE.finditer(source):
        if not match[0].startswith('"') or not any(a <= match.start() < b for a, b in ranges):
            continue
        value = match[0][1:-1].strip()
        if _CARD_TITLE_MARKS.search(value):
            line = source.count('\n', 0, match.start()) + 1
            errors.append(f'{rel}:{line}: [E36] Remove punctuation and middle dots from card titles.')
        if value:
            keys.add(value)
    if keys:
        core = rel.name == 'ToolResultCard.swift'
        folder = root / ('Packages/KulaCore/Sources/Contracts/Resources' if core else 'App/Resources')
        for path in folder.glob('*.lproj/' + ('Core.strings' if core else 'Localizable.strings')):
            for key, text in STRINGS_ENTRY.findall(path.read_text(encoding='utf-8')):
                if key in keys and _CARD_TITLE_MARKS.search(text.strip()):
                    errors.append(f'{path.relative_to(root)}:1: [E36] Remove punctuation from card title "{key}".')
    return errors


def _card_item_count(code: str, start: int, opening: str = '[', closing: str = ']') -> int:
    """Count top-level items, ignoring commas in nested calls, closures and strings."""
    end = _skip_balanced(code, start, opening, closing) - 1
    index = start + 1
    count = 0
    new_item = True
    pairs = {'(': ')', '{': '}', '[': ']'}
    while index < end:
        ch = code[index]
        if ch == ',':
            new_item = True
        elif not ch.isspace():
            count += int(new_item)
            new_item = False
        index = _skip_balanced(code, index, ch, pairs[ch]) if ch in pairs else index + 1
    return count


def _card_style_errors(rel: Path, source: str) -> list[str]:
    code = _swift_code(source)
    errors = []

    def reject(offset: int, message: str) -> None:
        line = code.count('\n', 0, offset) + 1
        errors.append(f'{rel}:{line}: [E36] {message}')

    # This palette entry is exclusive to AI bubbles. Check every Swift file, regardless of filename.
    if rel != _CARD_TEMPLATES / 'ChatCardTokens.swift':
        material = r'\b(?:SolidWindowPalette\s*\.\s*chatBubble|DSColor\s*\.\s*AI\s*\.\s*assistantFill)\b'
        for match in re.finditer(material, code):
            reject(match.start(), 'Use ChatCardShell instead of applying the AI bubble material directly.')

    exhaustive = {
        'App/Sources/ToolResultCardView.swift': r'(?:model|displayCard)\.kind',
        'App/Sources/DataSourceIcon.swift': r'source',
        'App/Sources/ChatFormView.swift': r'(?:field\.)?type',
    }.get(rel.as_posix())
    if exhaustive:
        switches = re.compile(r'\bswitch\s+' + exhaustive + r'\s*\{')
        for _, block, offset in _find_type_body(code, switches):
            if re.search(r'\bdefault\s*:', block):
                reject(offset, 'Map each kind or source explicitly. A default branch hides new cases.')

    template = _CARD_TEMPLATES in rel.parents
    # Within Agent, an unprefixed card is still part of the transcript.
    agent = Path('App/Sources/Agent') in rel.parents
    declaration = re.compile(r'\bstruct\s+(\w*Card(?:View)?)\b[^{]*:\s*(?:SwiftUI\.)?View\b[^{]*\{') if agent else _CARD_DECL
    card_types = _find_type_body(code, declaration)
    named_card = re.match(r'(?:Chat|ToolResult|Assistant|AI)\w*Card', rel.stem)
    rich_bar = rel == Path('App/Sources/ChatRichBlockActionBar.swift')
    form = rel == Path('App/Sources/ChatFormView.swift')
    if not (template or named_card or card_types or form or rich_bar or (agent and 'Card' in rel.stem)
            or re.search(r'\bChatCard(?:Shell|Header|HeaderTrailing|Footer|ActionButton)\b', code)):
        return errors

    # Only the existing link cover has independently clipped stages. The share renderer draws an export canvas.
    link = rel == Path('App/Sources/ChatLinkCard.swift')
    share = rel == Path('App/Sources/ChatShareCard.swift')
    for declaration, body, offset in card_types:
        if link and declaration[1] == 'ChatLinkCard':
            continue
        if not re.search(r'\bChatCardShell\s*\(', body):
            reject(offset, f'{declaration[1]} must compose ChatCardShell with a typed header and action bar.')
    if not template and not link:
        for match in re.finditer(r'\bUnevenRoundedRectangle\s*\(|\bChatCardTokens\s*\.\s*background\s*\(', code):
            reject(match.start(), 'Card material and grouped corners belong to ChatCardShell.')
    if not (template or link or share or form):
        for match in re.finditer(r'\.padding\s*\(\s*\.(?:bottom|vertical)\s*,\s*\d', code):
            reject(match.start(), 'Leave the bottom inset to ChatCardShell.')

    for match in re.finditer(r'\.iconActions\s*\(\s*\[|ChatRichBlockActionBar\s*\(\s*actions:\s*\[', code):
        if not 1 <= _card_item_count(code, match.end() - 1) <= 3:
            reject(match.start(), 'Use one to three pure header icons.')
    for match in re.finditer(r'\.decision\s*\(', code):
        end = _skip_balanced(code, match.end() - 1, '(', ')')
        args = code[match.end():end]
        if re.match(r'\s*(?:let|var)\b', args):
            continue  # Enum pattern in a switch, not a decision constructor.
        secondary = re.search(r'\bsecondary\s*:\s*\[', args)
        if (len(re.findall(r'\bprimary\s*:', args)) != 1 or
                secondary and _card_item_count(code, match.end() + secondary.end() - 1) > 2):
            reject(match.start(), 'A decision requires one primary and at most two secondary actions.')
    if rel != _CARD_TEMPLATES / 'ChatCardActions.swift':
        for match in re.finditer(r'\bChatCardAction(?:Bar|Button|Role)\b|\brole\s*:\s*\.(?:primary|secondary)\b', code):
            reject(match.start(), 'Choose ChatCardFooter instead of assigning a button role or layout.')
    for match in re.finditer(r'\.(?:stacked|inlinePair|single)\s*\(', code):
        count = _card_item_count(code, match.end() - 1, '(', ')')
        if count > (1 if 'single' in match[0] else 2):
            reject(match.start(), 'Passive footers allow one or two actions.')
    for match in re.finditer(r'\.copyIcon\b|\bChatCardHeader\s*\(\s*title\s*:\s*"', code):
        reject(match.start(), 'Use a typed ChatCardTitle and iconActions.')
    if not template and not (link or share or form or rich_bar):
        for match in re.finditer(r'\bLinearGradient\s*\(|\.mask\s*[(\{]|\.background\s*[(\{]', code):
            reject(match.start(), 'Use a shared ChatCardBody style for card interiors.')
    if rel == _CARD_TEMPLATES / 'ChatCardActions.swift':
        if not re.search(r'precondition\s*\(\s*secondary\.count\s*<=\s*2\b', code):
            reject(0, 'Enforce at most two secondary actions at runtime.')
        for match in re.finditer(r'\.primary\b', code):
            line = code[code.rfind('\n', 0, match.start()) + 1:match.start()].strip()
            if line not in ('case', 'return [(primary,'):
                reject(match.start(), 'Only the first decision action may be primary.')
    if rel == _CARD_TEMPLATES / 'ChatCardBody.swift':
        stops = re.findall(r'\blocation:\s*([\d.]+)', code)
        if stops != ['0.54', '0.74', '0.90', '1']:
            reject(0, 'Keep the four shared preview fade stops.')
    if rich_bar and 'struct ChatRichBlockActionBar' in code:
        if not re.search(r'precondition\(\(1\.\.\.3\)\.contains\(actions\.count\)', code):
            reject(0, 'Limit dynamic header actions to one to three icons.')

    # No blanket exemption for buttons in Diff. Only its comparison lines may use negative ink.
    for match in re.finditer(r'\.\s*(?:destructive|red|systemRed)\b', code):
        reject(match.start(), 'Card actions must use primary or secondary. Use semantic colors for diff lines.')
    for match in re.finditer(r'\.\s*k(?:Text|Background|Icon)Negative\w*\b', code):
        if rel == _CARD_TEMPLATES / 'ChatCardDiffView.swift' and 'case .removed:' in code[code.rfind('\n', 0, match.start())+1:match.start()]:
            continue
        if rel == _CARD_TEMPLATES / 'ChatCardSurfaces.swift' and re.search(
            r'Text\(verbatim:\s*"\*"\)\s*\.font\([^\n]+\)\s*\.foregroundStyle\(ThemeColor$',
            source[:match.start()]
        ):
            continue  # Required-field asterisk, never a button.
        reject(match.start(), 'Negative color is reserved for removed diff lines and required-field markers.')

    # Icon-only link/share controls are independent of the typed header. Still inspect any new header there.
    headers = _find_type_body(code, re.compile(r'(?i)\b(?:var|func|struct)\s+\w*header\w*[^{]*\{'))
    for match in re.finditer(r'\bImage\s*\(\s*mingCute\s*:', code):
        if rich_bar and re.match(r'Image\s*\(\s*mingCute:\s*[^,]+,\s*size:\s*14\s*\)', code[match.start():]):
            continue
        if (link or share or form) and not any(i <= match.start() < i + len(body) for _, body, i in headers):
            continue
        reject(match.start(), 'Use ChatCardIcon instead of a raw MingCute glyph.')

    menus = _find_type_body(code, re.compile(r'\.contextMenu\s*\{'))
    for match in re.finditer(r'\bButton\s*[({]', code):
        if any(i <= match.start() < i + len(body) for _, body, i in menus):
            continue
        start = match.end() - 1
        end = _skip_balanced(code, start, code[start], ')' if code[start] == '(' else '}')
        label = re.match(r'\s*(?:label\s*:\s*)?\{', code[end:])
        if label:
            end = _skip_balanced(code, end + label.end() - 1, '{', '}')
        text = _swift_strip_comments(source[start:end])
        if re.search(r'"\s*(?:复制|複製|copy\b)', text, re.I):
            reject(match.start(), 'Use ChatCardHeaderTrailing.iconActions for top-right Copy.')
        elif not (link or share or form or rich_bar or rel == _CARD_TEMPLATES / 'ChatCardActions.swift'):
            reject(match.start(), 'Use ChatCardFooter or the typed iconActions slot.')

    if rel == _CARD_TEMPLATES / 'ChatCardSlots.swift':
        if re.search(r'\bstruct\s+ChatCardHeader\s*<|@ViewBuilder\s+(?:icon|trailing)\b', code):
            reject(0, 'Header icons and accessories must use closed enums, not View builders.')
    if rel == _CARD_TEMPLATES / 'ChatCardTokens.swift':
        for token, value in {'standardMaxWidth': 360, 'outerCornerRadius': 24, 'linkedCornerRadius': 6,
                             'horizontalPadding': 16, 'bottomPadding': 16, 'dividerHeight': 1,
                             'headerIconSize': 24}.items():
            if not re.search(rf'\blet\s+{token}\s*:\s*CGFloat\s*=\s*{value}\s*$', code, re.M):
                reject(0, f'ChatCardTokens.{token} must remain {value} pt.')
    if rel == _CARD_TEMPLATES / 'ChatCardShell.swift':
        bottom = re.findall(r'\.padding\s*\(\s*\.bottom\s*,\s*([^)]+)\)', code)
        if bottom != ['headerGap', 'ChatCardTokens.bottomPadding']:
            reject(0, 'Apply the shared bottom inset exactly once outside optional slots.')
    return errors


def check_chat_card_templates(root: Path) -> list[str]:
    """Rule E36: typed chat card surfaces, neutral actions and exhaustive catalog fixtures."""
    errors = _card_catalog_errors(root)
    result = Path('Packages/KulaCore/Sources/Contracts/ToolResultCard.swift')
    if (root / result).is_file():
        errors.extend(_card_title_errors(root, result, (root / result).read_text(encoding='utf-8')))
    required_bodies = {
        'Agent/CardTemplates/ChatCardShell.swift': ('openContent',),
        'Agent/CardTemplates/ChatCardFilePreview.swift': ('fadedInsetPreview', 'mediaStage'),
        'Agent/CardTemplates/ChatCardChangeBlocks.swift': ('tintedDataBlock',),
        'Agent/CardTemplates/ChatCardDiffView.swift': ('tintedDataBlock',),
        'ChatLinkCard.swift': ('fadedInsetPreview', 'mediaStage'),
        'ChatImageGallery.swift': ('mediaStage',),
        'ChatMarkdownView.swift': ('tintedDataBlock',),
        'ChatMarkdownTableView.swift': ('tintedDataBlock',),
        'ChatFormView.swift': ('interactiveForm',),
    }
    for path in sorted((root / 'App/Sources').rglob('*.swift')):
        source = path.read_text(encoding='utf-8')
        required = required_bodies.get(path.relative_to(root / 'App/Sources').as_posix(), ())
        if required and re.search(r'\bstruct\s+\w+\b', source):
            code = _swift_code(source)
            for style in required:
                if not re.search(r'\.' + style + r'\b', code):
                    errors.append(f'{path.relative_to(root)}:1: [E36] Use ChatCardBody style .{style}.')
        if 'ChatCard' in source or 'Card' in path.stem or path.name == 'ConfirmationCenter.swift':
            errors.extend(_card_title_errors(root, path.relative_to(root), source))
        if ('Card' in source or 'Card' in path.name or 'chatBubble' in source or 'assistantFill' in source
                or path.name in ('DataSourceIcon.swift', 'ChatFormView.swift', 'ChatRichBlockActionBar.swift')
                or _CARD_TEMPLATES in path.relative_to(root).parents):
            errors.extend(_card_style_errors(path.relative_to(root), source))
    return errors


_PROTOCOL_SOURCE = Path('Packages/KulaCore/Sources/Contracts/AgentReplyProtocol.swift')
_PROTOCOL_TEST = Path('Packages/KulaCore/Tests/ContractsTests/AgentReplyProtocolTests.swift')
_PROTOCOL_TAG = re.compile(r'<\s*/?\s*(asky[-_][a-z0-9_-]+)|```(asky-[a-z0-9_-]+)', re.I)
_PROMPT_TAG = re.compile(r'<\s*/?\s*([a-z][a-z0-9_-]*)(?=[\s/>])')
_PROMPT_LITERAL = re.compile(
    r'\b(?:system|\w*prompt|instructions)\s*(?::\s*String\s*=|[=:])\s*#?'
    r'(?P<literal>""".*?"""|"(?:\\.|[^"\\\n])*")', re.I | re.S)
_PROMPT_EXAMPLES = {
    'Packages/KulaCore/Sources/Memory/MemoryConsolidator.swift': 'L<number>#<hash>',
    'Packages/KulaCore/Sources/Memory/MemoryExtractor.swift': 'When <situation>, the user prefers',
}
_PROTOCOL_REGEX = re.compile(
    r'(?:\^|\\[Ab])<\s*/?asky-|<[/\\?]*asky-[^"\n]{0,85}(?:\.\*|\.\+|\[\^|\\s|\$)'
    r'|(?:NSRegularExpression|Regex|pattern\s*:|regularExpression|\.range\s*\(\s*of:)[^;\n]{0,140}<[/\\?]*asky-'
    r'|<[/\\?]*asky-[^;\n]{0,140}\.regularExpression', re.I)

# Match the hand-off at the receiving end. A missing file is a failure as well.
_PROTOCOL_ROUTES = {
    'App/Sources/QuickActions/QuickActionRunner.swift': ('AgentReplyProtocol.transformed(snapshot, tag: tag, streaming: true)',),
    'Packages/KulaCore/Sources/AgentHost/NativeModelClient.swift': ('AgentReplyProtocol.transformed(reply.text, tag: tag)',),
    'App/Sources/AgentModel.swift': (
        'let reply = AgentReplyProtocol(text)', 'case .assistant: text = AgentReplyProtocol(m.text).storedText',
        'case .toolNarration: text = AgentReplyProtocol.visible(m.text)', 'AgentMessageSplit.split(',
        'AgentMessageSplit.strippingMarkers(lane.streaming)', 'reactionTarget: (message.id, cid)'),
    'App/Sources/Agent/ReplyBubbleStream.swift': ('AgentMessageSplit.preview(source)',),
    'Packages/KulaCore/Sources/Contracts/TranscriptLedger.swift': ('AgentMessageSplit.preview(fullText)',),
    'Packages/KulaCore/Sources/Contracts/AgentMessageSplit.swift': (
        'AgentReplyProtocol(source, streaming: true)', 'AgentReplyProtocol(source)', 'AgentReplyProtocol.visible(source)'),
    'App/Sources/ChatForm.swift': ('let reply = AgentReplyProtocol(text, streaming: streaming)', 'let markdown = reply.markdown'),
    'App/Sources/ChatFormView.swift': ('ChatFormParser.parse(text, streaming: streaming)', 'ChatReplyContent.resolve(text, streaming: isStreaming)'),
    'App/Sources/Agent/ChatBubbleView.swift': (
        'ChatReplyView(text: item.text, isStreaming: item.isStreaming',
        'ChatMarkdownView(text: AgentReplyProtocol.visible(item.text, streaming: item.isStreaming)',
        'MessageClipboard.copy(AgentReplyProtocol.visible(text))', 'emoji: item.agentReaction'),
    'App/Sources/AgentChatTypes.swift': ('return AgentReplyProtocol.visible(text)',),
    'App/Sources/Agent/AgentReplyNotifications.swift': ('content.body = AgentReplyProtocol.visible(body)',),
    'App/Sources/ChatMarkdownView.swift': ('ContentPreviewWindow.shared.showCode(text: codeContent,',),
    'App/Sources/ChatMarkdownTableView.swift': (
        'ContentPreviewWindow.shared.showTable(headers: tableData.headers,',
        'MessageClipboard.copy(tableData.csvString)'),
    'App/Sources/ComposerCardViews.swift': ('ChatFormParser.parse(text, streaming: false)',),
    'App/Sources/SentMessageCards.swift': ('ChatFormParser.parse(text, streaming: false)',),
    'App/Sources/ChatShareCard.swift': ('ChatFormParser.parse(text, streaming: false)',),
    'Packages/KulaCore/Sources/AgentHost/NativeCalendarFormGuard.swift': ('AgentReplyProtocol(text).form',),
}


def _protocol_sources(root: Path):
    for directory, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d not in {'.git', 'build', '.build', 'node_modules', 'DerivedData', '.swiftpm'})
        for filename in sorted(files):
            path = Path(directory) / filename
            if path.suffix.lower() in ('.swift', '.md', '.txt', '.prompt', '.json', '.yaml', '.yml', '.strings'):
                yield path.relative_to(root)


def check_reply_protocol(root: Path) -> list[str]:
    """E37: reserved prompt tags, exhaustive snapshot tests and every assistant projection."""
    errors = []

    def source(rel):
        path = root / rel
        return _swift_strip_comments(path.read_text(encoding='utf-8')) if path.is_file() else ''

    registry = source(_PROTOCOL_SOURCE)
    body = _find_type_body(registry, re.compile(r'\benum\s+AgentReplyTag\s*:[^{]*\bCaseIterable\b[^{]*\{'))
    names = set(re.findall(r'\bcase\s+\w+\s*=\s*"([a-z][a-z0-9_-]*)"', body[0][1])) if body else set()
    handlers = set()
    for clause in re.findall(r'\bcase\s+(\.[\w.,\s]+):', _swift_code(registry)):
        handlers.update(re.findall(r'\.(\w+)', clause))
    declared = set(re.findall(r'\bcase\s+(\w+)\s*=', body[0][1])) if body else set()
    for missing in sorted(declared - handlers):
        errors.append(f'{_PROTOCOL_SOURCE}:1: [E37] No explicit handler for {missing}.')
    if not names:
        errors.append(f'{_PROTOCOL_SOURCE}:1: [E37] Missing AgentReplyTag registry.')
    for rel, tokens in {
        _PROTOCOL_SOURCE: ('AgentReplyTag(rawValue: name)', 'AgentReplyTag.names.contains', 'case .form:',
                           'case .reaction:', 'AgentReplyTag.split.rawValue', 'closingTag(in: rest', 'streaming: streaming'),
        _PROTOCOL_TEST: ('for tag in AgentReplyTag.allCases', 'wire.utf8.prefix(length)', 'AgentMessageSplit.preview(',
                         'AgentReplyProtocol.visible(', 'XCTAssertEqual('),
        **_PROTOCOL_ROUTES,
    }.items():
        code = re.sub(r'\s+', '', _swift_code(source(rel)))
        for token in tokens:
            if re.sub(r'\s+', '', token) not in code:
                errors.append(f'{rel}:1: [E37] Missing protocol contract {token!r}.')
                if not code:
                    break

    for rel in _protocol_sources(root):
        if rel == _PROTOCOL_SOURCE:
            continue
        raw = (root / rel).read_text(encoding='utf-8')
        swift = rel.suffix == '.swift'
        prompt = ('prompt' in str(rel).lower() or rel.suffix == '.prompt'
                  or rel.name in {'AgentSessionStorage.swift', 'NativeContextCompactor.swift'})
        app = rel.parts[:2] == ('App', 'Sources')
        if not (app or prompt or '<' in raw or 'asky-' in raw.lower()):
            continue
        text = _swift_strip_comments(raw) if swift else raw
        matches = list(_PROTOCOL_TAG.finditer(text))
        if prompt:
            matches.extend(_PROMPT_TAG.finditer(text))
        elif swift and 'Tests' not in rel.parts:
            # Prompt fragments can live in arbitrary model clients. Check actual string
            # values, not Swift generics or examples such as L<number>#<hash>.
            example = _PROMPT_EXAMPLES.get(rel.as_posix())
            literals = text.replace(example, ' ' * len(example)) if example else text
            for literal in _PROMPT_LITERAL.finditer(literals):
                matches.extend(_PROMPT_TAG.finditer(literals, *literal.span('literal')))
        seen = set()
        for match in matches:
            name = next(group for group in match.groups() if group).lower()
            if name in names or name in seen:
                continue
            # Tests deliberately stop in the middle of a registered streaming delimiter.
            if 'Tests' in rel.parts and text[match.end():match.end()+1] == '"' and any(n.startswith(name) for n in names):
                continue
            seen.add(name)
            errors.append(_runtime_error(rel, text, match.start(), f'[E37] Unregistered protocol tag <{name}>.'))
        if not swift:
            continue
        if 'Tests' not in rel.parts:
            for manual in re.finditer(r'\.(?:hasPrefix|hasSuffix|range|replacingOccurrences|components)\s*\(\s*'
                                      r'(?:(?:of|separatedBy)\s*:\s*)?#?"</?asky-', text, re.I):
                errors.append(_runtime_error(rel, text, manual.start(), '[E37] Do not parse wire delimiters outside AgentReplyProtocol.'))
        last_line = None
        for match in _PROTOCOL_REGEX.finditer(text):
            line = text.rfind('\n', 0, match.start())
            if line == last_line:
                continue
            last_line = line
            errors.append(_runtime_error(rel, text, match.start(), '[E37] Parse reserved tags only in AgentReplyProtocol.'))
        if not app:
            continue
        code = _swift_code(text)
        for match in re.finditer(r'\b(?:ChatMarkdownView|MessageClipboard\.copy|showCode|showTable|Text)\s*\(\s*'
                                 r'(?:text\s*:\s*)?(?:item|assistant|reply|message|storedMessage)\.text\b', code):
            errors.append(_runtime_error(rel, code, match.start(), '[E37] Raw message passed to a visible sink.'))
        if rel.name == 'AgentReplyNotifications.swift':
            for match in re.finditer(r'\bcontent\.body\s*=\s*(?!\s|NSLocalizedString\(|AgentReplyProtocol\.visible\()', code):
                errors.append(_runtime_error(rel, code, match.start(), '[E37] Unsafe notification body.'))
    return errors



_LAUNCHER = 'App/Sources/Launcher/'
_ROUTER = 'Packages/KulaCore/Sources/Router/'
_LINK_FILES = (_LAUNCHER + 'CommandLinks.swift', _LAUNCHER + 'CommandLinkDispatcher.swift',
               _LAUNCHER + 'LauncherModel+Actions.swift', _ROUTER + 'AskyCommandLink.swift',
               _ROUTER + 'AskyURLRoute.swift', 'Packages/KulaCore/Tests/RouterTests/AskyURLRouteTests.swift',
               'App/Sources/Settings/Architecture/SettingsTab.swift', 'App/Sources/AskyApp.swift',
               'App/Tests/LauncherDeepLinkRegression.swift', 'App/Sources/AppModel.swift',
               _LAUNCHER + 'LauncherTypes.swift', 'Packages/KulaCore/Sources/ScreenshotCore/ScreenshotTypes.swift',
               'Packages/KulaCore/Sources/Contracts/Search.swift')


def check_launcher_deep_links(root: Path) -> list[str]:
    """E38: every Launcher target needs an explicit policy and every generated route a round trip."""
    errors = []

    def fail(path, message):
        errors.append(f'{path}:1: [E38] {message}')

    def read(path):
        if not (root / path).is_file():
            fail(path, 'Missing deep link contract.')
            return ''
        return _swift_strip_comments((root / path).read_text(encoding='utf-8'))

    links, dispatch, actions, kinds, parser, tests, tabs, handler, native, app, filters, shots, search = map(read, _LINK_FILES)
    if errors:
        return errors

    def block(code, pattern):
        match = re.search(pattern + r'[^{]*\{', code)
        span = _extract_brace_block(code, match.end() - 1) if match else None
        return code[span[0]:span[1]] if span else ''

    def enum_values(code, name):
        body = block(code, rf'\benum\s+{name}\b')
        values = {}
        for group in re.findall(r'^ +case\s+([a-zA-Z][^\n:]*)$', body, re.M):
            for item in group.split(','):
                key, _, raw = item.strip().partition('=')
                values[key.strip()] = raw.strip().strip('"') or key.strip()
        return values

    def exhaustive(path, body, required):
        cases = re.findall(r'\bcase\s+((?:\.\w+\s*,\s*)*\.\w+)\s*:', body)
        found = set(re.findall(r'\.(\w+)', ','.join(cases)))
        if not body or re.search(r'\bdefault\s*:|\bcase\s+_\s*:', body):
            fail(path, 'Use an exhaustive switch without a catch-all.')
        for missing in sorted(set(required) - found):
            fail(path, f'Missing explicit case .{missing}.')

    targets = enum_values(links, 'LauncherLinkTarget')
    hosts = enum_values(kinds, 'Kind')
    pages = enum_values(tabs, 'SettingsTab')
    sources = enum_values(search, 'SearchSource')
    if not targets or not hosts or not pages or not sources:
        fail(_LINK_FILES[0], 'Missing target, route or settings registry.')
    generation = block(links, r'func commandLink\(for')
    exhaustive(_LINK_FILES[0], generation, targets)
    exhaustive(_LINK_FILES[0], block(links, r'static func classify\('), sources)
    exhaustive(_LINK_FILES[0], block(links, r'func commandLinkURL\('), [])
    allowed_nil = {'settings', 'note', 'storybook', 'terminal', 'clipboard', 'window', 'chromeTab', 'menuItem',
                   'menuPermission', 'contactPermission', 'calc', 'unit', 'tz', 'fx', 'calculatorHistory', 'colorHistory'}
    for group in re.findall(r'\bcase\s+((?:\.\w+\s*,\s*)*\.\w+)\s*:\s*(?:return\s+)?nil\b', generation):
        for name in set(re.findall(r'\.(\w+)', group)) - allowed_nil:
            fail(_LINK_FILES[0], f'Unexpected nil link for .{name}.')
    builtins = block(dispatch, r'func resolveBuiltIn\(')
    commands = set(re.findall(r'\.init\(\.command,\s*"([^"]+)"', generation))
    for source, start, end in ((app, 'static let standaloneCommands', 'static let quicklinkCreate'),
                               (app, 'static let searchCommands', 'func commandKeyword'),
                               (filters, 'static let commands:', 'init?(commandID:')):
        catalog = source.partition(start)[2].partition(end)[0]
        if not catalog:
            fail(_LINK_FILES[0], f'Missing command catalog {start}.')
        commands.update(re.findall(r'\(\s*"([\w-]+)"\s*,', catalog))
    # Include tuple constants referenced by name in searchCommands.
    named = dict(re.findall(r'static let (\w+) = \("([\w-]+)",\s*"[^"]+",\s*"[^"]*"\)', app))
    catalog = app.partition('static let searchCommands')[2].partition('func commandKeyword')[0]
    commands.update(value for name, value in named.items() if re.search(rf'\b{name}\b', catalog))
    destinations = set(re.findall(r'"([\w-]+)"', builtins))
    destinations.update(named[name] for name in re.findall(r'case AppModel\.(\w+)\.0:', builtins) if name in named)
    if 'LauncherFilter(commandID: id)' in builtins:
        destinations.update(enum_values(filters, 'LauncherFilter').values())
    if 'ScreenshotCommand(rawValue: id)' in builtins:
        destinations.update(enum_values(shots, 'ScreenshotCommand').values())
    for command in sorted(commands - destinations):
        fail(_LINK_FILES[1], f'No destination for command/{command}.')
    resolution = block(dispatch, r'switch link\.kind')
    exhaustive(_LINK_FILES[1], resolution, hosts)
    # The legacy script host parses for compatibility but must never resolve or be generated.
    retired = 'case .script: return nil'
    if retired not in resolution or '.init(.script,' in generation:
        fail(_LINK_FILES[1], 'Script links must be inert.')
    if re.search(r'\bcase\s+[^:\n]+:\s*(?:return\s+)?nil\b', resolution.replace(retired, '')):
        fail(_LINK_FILES[1], 'Every generated host must have a dispatcher destination.')
    exhaustive(_LINK_FILES[4], block(parser, r'switch kind'), hosts)
    exhaustive(_LINK_FILES[5], block(tests, r'func roundTrip\('), hosts)
    exhaustive(_LINK_FILES[0], block(links, r'var settingsTab:'), pages)
    if set(pages) != set(enum_values(parser, 'AskyURLSettingsTab')):
        fail(_LINK_FILES[4], 'Settings URL cases must match SettingsTab including legacy aliases.')
    for page in pages:
        destination = "general" if page == "scriptCommands" else page
        if not re.search(rf'case [^:\n]*"{page.lower()}"[^:\n]*:\s*self = \.{destination}\b', parser):
            fail(_LINK_FILES[4], f'Missing settings/{page} parser.')
        if f'case .{page}: .{destination}' not in links:
            fail(_LINK_FILES[0], f'Incorrect SettingsTab mapping for {page}.')

    # Scan providers as well as the app. Constants cover Self.*Kind and domain-owned names.
    core = root / 'Packages/KulaCore/Sources'
    paths = list((root / 'App/Sources').rglob('*.swift'))
    for folder in ('Search', 'Router', 'Adapters', 'ToolService'):
        paths.extend((core / folder).rglob('*.swift'))
    registered = set(targets.values()) | {'bookmark.', 'history.'}
    for path in paths:
        source = path.read_text(encoding='utf-8')
        if 'SearchResult' not in source and 'TargetRef' not in source:
            continue
        code = _swift_strip_comments(source)
        definitions = re.findall(r'\b(?:let|var)\s+(?:resultKind|targetKind|permissionKind|\w+SearchKind)\s*=\s*"([^"]+)"', code)
        for expression in re.findall(r'\btarget\s*:\s*(?:TargetRef|\.init)\(\s*kind:\s*([^,]+),', code):
            definitions += re.findall(r'"([^"]+)"', expression)
        if path.is_relative_to(root / _LAUNCHER) or path.parent == core / 'Search':
            definitions += re.findall(r'\bTargetRef\(\s*kind:\s*"([^"]+)"', code)
        definitions += re.findall(r'pluginEntry\([^)]*?\bkind:\s*"([^"]+)"', code)
        for value in sorted(set(definitions) - registered):
            fail(path.relative_to(root), f'Classify Launcher target "{value}" in LauncherLinkTarget.')

    for url in re.findall(r'asky://[^"]+', links):
        if url != r'asky://settings/\(tab.rawValue)':
            fail(_LINK_FILES[0], f'Use typed, round-tripped routes for {url}.')
    contracts = (
        (0, links, ('asky://settings/\\(tab.rawValue)', 'AskyURLRoute.noteURL(id:', 'commandLink(for: result)?.url')),
        (2, actions, ('matches(.copyCommandLink)', 'matches(.launcherMore)', 'kind: .copyCommandLink(url)',
                      'if selectedCommandLinkURL != nil { return .menu }', 'guard selectedCommandLinkURL == url')),
        (3, kinds, ('components.host = kind.rawValue', 'AskyURLRoute.parse(url) == .success(.command(self))')),
        (4, parser, ('AskyCommandLink.Kind(rawValue: host)', '.command(AskyCommandLink(kind, id, query:',
                     'case "settings":', 'case "note":')),
        (5, tests, ('@Test(arguments: AskyCommandLink.Kind.allCases)', 'AskyURLRoute.parse(url.absoluteString)',
                    '@Test(arguments: AskyURLSettingsTab.allCases)', 'asky://settings/\\(tab.rawValue)', 'AskyURLRoute.noteURL(id: id)', '.success(.note(id: id))')),
        (7, handler, ('case .command(let link):', 'commandDispatcher.open(link)', 'case .settings(let tab):',
                      'tab.settingsTab', 'case .note(let id):', 'showNote(id: id)')),
        (8, native, ('AppModel.searchCommands', 'KeywordCommand.builtIn', 'SettingsPageCommands.allTabs',
                     'SystemActionCatalog.all', 'SystemSettingCatalog.all', 'WindowTilingCatalog.all',
                     'AskyURLRoute.parse(', 'dispatcher.resolve(', 'launcher-action-', 'Set(AskyCommandLink.Kind.allCases)')),
    )
    for index, code, tokens in contracts:
        for token in tokens:
            if token not in code:
                fail(_LINK_FILES[index], f'Missing deep link contract {token!r}.')
    return errors


_LAUNCHER_FORM = 'App/Sources/Launcher/LauncherForm.swift'


def check_launcher_form_footer(root: Path) -> list[str]:
    """E39: all Launcher forms share the same window-relative action bar."""
    path = root / _LAUNCHER_FORM
    if not path.is_file():
        return []  # check_rule_targets reports missing files.
    code = _swift_code(path.read_text())
    layouts = _find_type_body(code, re.compile(r'\bstruct\s+LauncherFormLayout\b'))
    if len(layouts) != 1:
        return [f'{_LAUNCHER_FORM}:1: [E39] Expected one LauncherFormLayout definition.']
    _, body, start = layouts[0]
    errors = []
    override = re.search(r'\b\w*(?:inset|padding|offset|margin)\w*\s*(?::|=)', body, re.I)
    if override:
        errors.append(_runtime_error(Path(_LAUNCHER_FORM), code, start + override.start(),
                                     '[E39] LauncherFormLayout must not expose per-form edge overrides.'))
    footer = re.search(r'\bHStack\s*(?:\([^{}]*\))?\s*\{\s*LauncherAppMenuTriggerPlaceholder\s*\(', body)
    if not footer:
        return errors + [f'{_LAUNCHER_FORM}:1: [E39] Missing shared Launcher action bar.']
    block = _extract_brace_block(body, body.index('{', footer.start()))
    padding = r'\.padding\s*\(\s*\[\s*\.horizontal\s*,\s*\.bottom\s*\]\s*,\s*GlassWindowLayout\.edgeInset\s*\)'
    expected = re.compile(r'\s*' + padding).match(body, block[1]) if block else None
    # Check nested controls and outer modifiers too, while allowing the header's own padding.
    extra_spacing = re.compile(r'\.(?:padding|offset)\s*\(')
    if (not expected or extra_spacing.search(body, footer.start(), expected.start())
            or extra_spacing.search(body, expected.end())):
        errors.append(_runtime_error(Path(_LAUNCHER_FORM), code, start + footer.start(),
                                     '[E39] Keep only .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset) '
                                     'on the Launcher action bar.'))
    return errors


# Keep the scope on More. Clipboard and previews also host unrelated scroll views.
_MORE_TYPES = {
    'LauncherModel.swift': (),
    'LauncherActions.swift': ('LauncherAction', 'LauncherActionsMenu', 'SearchableActionsMenu',
                              'LauncherMorphingActions', 'MorphingActionsContainer'),
    'MoreActionsList.swift': ('MoreActionsList', 'MoreActionPointer', 'MoreActionsNavigation'),
    'Launcher/LauncherAppMenu.swift': ('LauncherMorphingAppMenu',),
    'ClipboardWindow.swift': ('ClipboardMorphingActions', 'ClipboardActionsMenu'),
    'ContentPreviewWindow.swift': ('PreviewActionBar',),
    'Settings/Components/SettingsSearchField.swift': ('SearchResultsScrollView',),
    'FadingScrollIndicator.swift': ('ScrollIndicatorProbe',),
}
_MORE_KEYS = {
    'Launcher/LauncherModel+Navigation.swift': ('move', 'actionSelection'),
    'Launcher/LauncherAppMenu.swift': ('moveFocus', 'selectedIndex'),
    'ClipboardWindow.swift': ('handleActionKey', 'actionSelection'),
    'PreviewChromeState.swift': ('handleMenuKey', 'selection'),
}
_MENU_MOVES = {
    'Launcher/LauncherTypeMenu.swift': ('move', 'next != highlighted'),
    'Launcher/SnippetTagMenu.swift': ('move', 'next != highlighted'),
    'Launcher/QuicklinkApplicationPicker.swift': ('handleKey', 'next != highlighted'),
    'Settings/Components/SettingsChoiceMenu.swift': ('moveHighlight', 'nextPosition != currentPos'),
    'Settings/Components/SettingsMoreMenu.swift': ('moveHighlight', 'nextPosition != currentPos'),
    'Settings/Pages/Model/ModelPicker.swift': ('move', 'next != highlighted'),
    'Agent/AgentComposerView.swift': ('handleMentionKeyEvent', 'next != mentionSelectionIndex'),
    'Notepad/NotepadModel.swift': ('moveListSelection', 'target != listSelectionIndex'),
}
_SCROLLING_MENU_ROWS = {
    'AgentCapabilityTagSupport.swift': 'ComposerCapabilityMentionMenu',
    'Launcher/LauncherTypeMenu.swift': 'LauncherTypeMenuOverlay',
    'Launcher/SnippetTagMenu.swift': 'LauncherTagMenuOverlay',
    'Launcher/QuicklinkApplicationPicker.swift': 'QuicklinkApplicationList',
    'Settings/Components/SettingsChoiceMenu.swift': 'SettingsChoiceMenuContent',
    'Settings/Pages/Model/ModelPicker.swift': 'ModelPickerOverlay',
    'Notepad/NotepadView.swift': 'NotepadPicker',
}
_APP_MENU_HEADERS = {'AgentView.swift', 'Notepad/NotepadView.swift'}
_MENU_FILES = _APP_MENU_HEADERS | set(_SCROLLING_MENU_ROWS) | set(_MORE_TYPES) | set(_MORE_KEYS) | set(_MENU_MOVES) | {'MenuSelectionNavigation.swift'}


def check_more_actions_scroll(root: Path) -> list[str]:
    """E40: clamp menu navigation and scroll More only for changed keyboard targets or a query reset."""
    errors = []
    for name in sorted(_MENU_FILES):
        rel = Path('App/Sources') / name
        if not (root / rel).exists():
            continue  # check_rule_targets owns missing files
        code = _swift_code((root / rel).read_text(encoding='utf-8'))

        def fail(pos, message):
            errors.append(_runtime_error(rel, code, pos, '[E40] ' + message))

        if name in _APP_MENU_HEADERS:
            for token in ('LauncherAppMenuTriggerPlaceholder(', 'LauncherAppMenuOverlay(', 'AppMenuHeader('):
                if token not in code:
                    fail(0, 'Use the shared application menu with window actions above the common catalog.')

        if name in _SCROLLING_MENU_ROWS:
            kind = _SCROLLING_MENU_ROWS[name]
            menus = _find_type_body(code, re.compile(r'\bstruct\s+' + kind + r'\b[^{]*\{'))
            if len(menus) != 1:
                fail(0, f'Expected one scrollable {kind}.')
            else:
                _, body, start = menus[0]
                if not all(token in body for token in ('MenuScrollReader', 'SearchResultsScrollView', '.menuScrollTarget(')):
                    fail(start, 'Use the bounded menu viewport and reserve clear space around keyboard targets.')
                if re.search(r'\.on(?:Continuous)?Hover\b', body):
                    fail(start, 'Scrolling can enter rows under a stationary pointer. Track mouse movement only.')

        requests = list(re.finditer(r'\.\s*revealFromKeyboard\s*\(', code))
        if name == 'MenuSelectionNavigation.swift':
            clamps = _find_type_body(code, re.compile(r'\bfunc\s+clampedIndex\s*\([^{]*\{'))
            # A special-case early return can wrap before reaching min/max.
            if (len(clamps) != 1 or len(re.findall(r'\breturn\b', clamps[0][1])) != 4
                    or 'returnmin(max(next,0),count-1)' not in re.sub(r'\s+', '', clamps[0][1])
                    or re.search(r'\bdestination\s*\(|%', code)):
                fail(0, 'Clamp the shared keyboard index to both boundaries.')
        if name in _MORE_KEYS or name in _MENU_MOVES:
            method, current = (_MORE_KEYS | _MENU_MOVES)[name]
            handlers = _find_type_body(code, re.compile(r'\bfunc\s+' + method + r'\s*\([^{]*\{'))
            if len(handlers) != 1:
                fail(0, f'Expected one bounded menu handler {method}.')
                continue
            _, body, start = handlers[0]
            compact = re.sub(r'\s+', '', body)
            clamp = ('min(max(mentionSelectionIndex+step,0),options.count-1)' if method == 'handleMentionKeyEvent'
                     else 'MenuSelectionNavigation.clamped')
            if re.search(r'\bdestination\s*\(|%', body) or clamp not in compact:
                fail(start, 'Menu navigation must clamp at both ends. Never wrap via destination or modulo.')
            if name in _MENU_MOVES and current.replace(' ', '') not in compact:
                fail(start, 'Ignore repeated menu moves at the boundary.')
            if current == 'next != highlighted' and not re.search(r'\bhighlighted\s*=\s*next\s*(?:\}|scrollRevision)', body):
                fail(start, 'Assign the clamped option directly without redirecting edge selections.')
            if name == 'Launcher/LauncherModel+Navigation.swift':
                if not all(token in compact for token in ('next!=positionelse{return}selection=order[next]',
                                                          'next!=selection{selection=next}')):
                    fail(start, 'Keep grouped and ungrouped launcher results bounded too.')
            if name in _MORE_KEYS:
                # Match the clamped assignment and request in the same changed-index branch.
                gate = (rf'ifletnext=MenuSelectionNavigation\.clampedIndex\(current:{current},'
                        rf'count:[\w.]+,delta:\w+\),next!={current}\{{{current}=next'
                        r'actionNavigation\.revealFromKeyboard\(next\)\}')
                if name == 'Launcher/LauncherAppMenu.swift':
                    gate = (r'letenabled=items\.indices\.filter\{!items\[\$0\]\.disabled\}'
                            r'.*ifletnext=MenuSelectionNavigation\.clampedElement\(in:enabled,current:selectedIndex,'
                            r'delta:step\),next!=selectedIndex\{selectedIndex=nextactionNavigation\.revealFromKeyboard\(next\)\}')
                writes = re.findall(r'\b' + current + r'\s*=(?!=)', body)
                if len(requests) != 1 or len(writes) != 1 or not re.search(gate, compact):
                    fail(start, 'Reveal only a changed, clamped keyboard selection, never an edge repeat.')
            elif name == 'Settings/Components/SettingsMoreMenu.swift':
                # Settings skips disabled rows and dividers, so reveal the stable ID at the clamped position.
                gate = ('highlightedID=ids[nextPosition]ifplacement.isScrollable,nextPosition!=currentPos{'
                        'navigation.revealFromKeyboard(ids[nextPosition])}')
                if len(requests) != 1 or gate not in compact:
                    fail(start, 'Settings may reveal only a changed, clamped keyboard target.')
        if name not in _MORE_KEYS and name != 'Settings/Components/SettingsMoreMenu.swift' and requests:
            fail(requests[0].start(), 'Do not turn pointer or selection updates into keyboard requests.')

        for kind in _MORE_TYPES.get(name, ()):
            bodies = _find_type_body(code, re.compile(r'\bstruct\s+' + kind + r'\b[^{]*\{'))
            if len(bodies) != 1:
                fail(0, f'Expected one {kind}. Update the More scroll gate if moved.')
                continue
            _, body, start = bodies[0]
            if kind in ('LauncherAction', 'LauncherActionsMenu', 'MoreActionsList', 'SearchableActionsMenu'):
                random_id = re.search(r'\bUUID\s*(?:\.\s*init\s*)?\(\s*\)|\.\s*random\s*\(', body)
                if random_id:
                    fail(start + random_id.start(), 'Use stable action and row IDs, never random identities.')
            if kind == 'LauncherAction' and not re.search(r'\bvar\s+id\s*:\s*Kind\s*\{\s*kind\s*\}', body):
                fail(start, 'Derive LauncherAction.id from its operation and payload.')
            if kind in ('LauncherActionsMenu', 'ClipboardActionsMenu', 'PreviewActionBar', 'LauncherMorphingAppMenu'):
                if '.menuScrollTarget(' not in body or 'MoreActionPointer(' not in body or re.search(r'\.on(?:Continuous)?Hover\b', body):
                    fail(start, 'Use MoreActionPointer for motion only. Row entry also fires during scrolling.')
            if kind == 'LauncherMorphingAppMenu' and 'SearchableActionsMenu(' not in body:
                fail(start, 'The application menu must pin the shared search footer below MoreActionsList.')
            if kind == 'MoreActionPointer' and re.search(r'\b(?:mouseEntered|mouseEnteredAndExited|revealFromKeyboard)\b', body):
                fail(start, 'Pointer tracking must only highlight rows on movement.')
            if kind == 'SearchResultsScrollView' and not re.search(r'\bvar\s+boundsVerticalScroll\s*=\s*true\b', body):
                fail(start, 'All menu viewports must default to bounded scrolling.')
            if kind == 'SearchResultsScrollView' and not re.search(r'\bboundsVerticalScroll\s*:\s*boundsVerticalScroll\b', body):
                fail(start, 'Forward the bounded scrolling option to the native scroll view.')
            if kind == 'ScrollIndicatorProbe' and not re.search(r'\.verticalScrollElasticity\s*=\s*\.none\b', body):
                fail(start, 'Keep vertical elasticity off for bounded menus.')
            allowed = set()
            if kind == 'MoreActionsList':
                if 'MenuScrollReader' not in body:
                    fail(start, 'Use the same keyboard clearances as the other scrolling menus.')
                if not re.search(r'\bboundsVerticalScroll\s*:\s*true\b', body):
                    fail(start, 'Bound the menu to its document. Elastic overshoot reverses the wheel.')
                if re.search(r'\.(?:onGeometryChange|onPreferenceChange|onScrollGeometryChange|id)\b', body):
                    fail(start, 'Use fixed list and viewport heights. Do not resize or recreate the scroll view.')
                for signal, target in [('navigation', r'request\.row'), ('query', '0')]:
                    change = re.compile(r'\.onChange\s*\(\s*of:\s*' + signal + r'\s*\)\s*\{')
                    before = len(allowed)
                    for _, block, offset in _find_type_body(body, change):
                        if re.search(r'\.on\w+\s*[(\{]', block):
                            continue
                        scroll = re.compile(r'\.scrollTo\s*\(\s*MoreActionsRowID\s*\(\s*' + target + r'\s*\)')
                        allowed.update(offset + m.start() for m in scroll.finditer(block))
                    if len(allowed) != before + 1:
                        fail(start, f'Expected exactly one More scroll request for {signal}.')
            for call in re.finditer(r'\.\s*(?:scrollTo|scrollPosition|scrollRectToVisible|scrollPoint)\b', body):
                if call.start() not in allowed:
                    fail(start + call.start(), 'More scrolling requires a keyboard request or query reset, never selection or hover.')
    return errors


# A native SwiftUI viewport belongs to one of these wrappers. Check the
# modifier on that exact call, never a sibling or a nested view's mask.
_FADE_WRAPPERS = {
    'FadingScrollIndicator.swift': ('AskyScrollView', '.scrollEdgeFade', 'metrics.fade'),
    'Settings/Components/SettingsSearchField.swift': ('SearchResultsScrollView', '.scrollEdgeFade', 'metrics.fade'),
    'Settings/Components/SettingsForm.swift': ('SettingsScrollView', '.scrollEdgeFade', 'fade'),
    'Settings/Chrome/SettingsSidebar.swift': ('SettingsSidebar', '.scrollEdgeFade', 'fade'),
    'Launcher/LauncherScrollView.swift': ('LauncherScrollView', '.scrollEdgeFade', 'metrics.fade'),
    'ChatMarkdownTableView.swift': ('ChatMarkdownTable', '.mask', 'ChatTableScrollFadeMask('),
    'Agent/TranscriptView.swift': ('CompatibleTranscriptScroll', '.scrollEdgeFade', 'fade'),
}

_FADE_CONTRACTS = {
    'LauncherActions.swift': {'SearchableActionsMenu': ('VStack(spacing:0){MoreActionsList(', 'rows:rows)LauncherActionsSearchFooter(')},
    'ClipboardDetailView.swift': {'ClipboardListDetail': ('clipboardID:item.id).padding(.bottom,-GlassWindowLayout.contentInset)',)},
    'Launcher/LauncherResultRowView.swift': {'SnippetPreviewCard': ('AskyScrollView{', '.padding(.bottom,8)}', '.padding(.top,8)')},

    'Launcher/PluginFields.swift': {'PluginFields': ('LauncherEditorColumns{',)},
    'Launcher/QuicklinkForm.swift': {'QuicklinkEditor': ('LauncherEditorColumns{',)},
    'Launcher/QuickActionForm.swift': {'QuickActionEditor': ('LauncherEditorColumns{',)},
    'Settings/Components/SettingsForm.swift': {
        'SettingsScrollView': ('.settingsScrollContent(fade:$fade,header:topInset)',
                               '.scrollEdgeFade(fade)'),
        'LegacyFormScrollProbe': ('installAskyFadingViewport(header:header,fadesBottom:header==0)',),
        'SettingsForm': ('.background(LegacyFormScrollProbe())',),
    },
    'Settings/Chrome/SettingsSidebar.swift': {'SettingsSidebar': (
        '.settingsScrollContent(fade:$fade,header:Self.headerInset)', '.scrollEdgeFade(fade)')},
    'FadingScrollIndicator.swift': {'AskyScrollView': ('ScrollViewportMetrics($0,fadesBottom:fadesBottom)', 'fadesBottom:Bool=true')},
    'DesignSystem/Storybook/Storybook.swift': {'DSStorybook': ('AskyScrollView{pages}',)},
    'Settings/Components/SettingsSearchField.swift': {'SearchResultsScrollView': ('ScrollViewportMetrics($0,compact:true)',)},
    'DesignSystem/Launcher/DSLauncherForms.swift': {
        'DSLauncherEditorColumns': ('LauncherEditorScrollView(width:width){', '.frame(width:columns,alignment:.trailing)',
                                  '.overlay(alignment:.leading){VStack(alignment:.leading,spacing:DSLauncherSizing.labelGap){editor}'),
    },
    'Launcher/LauncherForm.swift': {
        'LauncherEditorScrollView': (
            'LauncherScrollView(headerHeight:LauncherLayout.secondaryHeaderHeight,'
            'topInset:LauncherLayout.editorVerticalInset,footerHeight:LauncherLayout.actionBarHeight,'
            'indicatorTrailingInset:GlassWindowLayout.edgeInset-ScrollIndicatorStyle.edgeInset,fadeLeadingInset:width/2)',
            'content.frame(width:width,alignment:.center).padding(.bottom,bottom)',
            '.padding(.bottom,-bottom)', '.background(EditorScrollProbe())',
            'letbottom=LauncherLayout.actionBarHeight+LauncherLayout.editorVerticalInset',
        ),
        'LauncherFormLayout': ('.frame(height:LauncherLayout.actionBarHeight,alignment:.bottom).zIndex(1)',),
    },
    'Launcher/LauncherScrollView.swift': {
        'LauncherScrollView': ('ScrollViewportMetrics(geometry,header:headerHeight,footer:footerHeight)',
                               '.scrollEdgeFade(metrics.fade,leadingInset:fadeLeadingInset)',
                               '.padding(.bottom,dividerInset)', '.padding(.bottom,-dividerInset)',
                               '.padding(.top,overlap)', '.padding(.top,-overlap)', '.padding(.bottom,footerHeight)'),
    },
    'ScrollEdgeBlur.swift': {
        'ScrollEdgeFadeCurve': ('(0...24).map', '1-strength*ramp(t)', '(1-cos(.pi*t))/2', '(fadeStartY+(height-fadeStartY)*t)/height'),
        'ScrollEdgeFade': ('ScrollEdgeFadeCurve.topHeaderStops(', 'ScrollEdgeFadeCurve.bottomFooterStops(',
                           'blurSpec.topMaxRadius=min(', 'blurSpec.bottomMaxRadius=min(',
                           'iftopProgress>0', 'iffadesBottom&&bottomProgress>0', 'letlower=footer>0?footer:exposed', 'bottomStrength=bottomProgress',
                           'clearEnd:min(end,headerRim)', 'headerRim=upper*0.06',
                           'height:height,fadeStartY:start,strength:bottomStrength',
                           'compact:compact,fadesBottom:fadesBottom)'),
        'ScrollEdgeBlurOverlay': ('layer.filters=[filter]', 'ScrollEdgeFadeCurve.blurWeight(',
                                  'configureEdge(backdrop:&topBackdrop', 'configureEdge(backdrop:&bottomBackdrop'),
        'ScrollViewportMetrics': ('ScrollEdgeFade(frame:',),
    },
    'Agent/TranscriptView.swift': {'CompatibleTranscriptScroll': ('ScrollEdgeFade(frame:', 'header:AgentLayout.headerHeight,footer:bottom,preserveHeader:true)')},
    'AppKitScrollIndicator.swift': {
        'AppKitScrollIndicatorView': ('updateEdgeFade(current)', 'fade.stops(height:', 'layer.mask=mask',
                                       'host.spec=fade.blurSpec', 'footer:insets.bottom,fadesBottom:fadesBottom)',
                                       'addSubview(host,positioned:.below,relativeTo:self)'),
    },
    'PreviewInformation.swift': {'PreviewDetailPane': (
        'LauncherScrollView(headerHeight:0,footerHeight:LauncherLayout.actionBarHeight)',
        '.padding(.bottom,-LauncherLayout.actionBarHeight)',
    )},
}


def check_scroll_edge_fades(root: Path) -> list[str]:
    """E41: vertical viewports share progressive blur and fade underneath the thumb."""
    errors = []
    app = root / 'App/Sources'
    sources = {}
    native_types = {'NSScrollView'}
    for path in sorted(app.rglob('*.swift')):
        source = path.read_text(encoding='utf-8')
        name = path.relative_to(app).as_posix()
        if name in _FADE_CONTRACTS or name in _FADE_WRAPPERS or re.search(r'ScrollView|scrollableTextView|\bList\b', source):
            code = _swift_code(source)
            sources[name] = code
            native_types.update(re.findall(r'\bclass\s+(\w+)\s*:\s*(?:AppKit\.)?NSScrollView\b', code))
    native = re.compile(r'\b(?:' + '|'.join(sorted(native_types)) + r')(?:\s*\.\s*init)?\s*\(|\b\w+\.scrollableTextView\s*\(')
    for name, code in sources.items():
        rel = Path('App/Sources') / name

        def fail(pos, message):
            errors.append(_runtime_error(rel, code, pos, '[E41] ' + message))

        def scope(kind):
            return _find_type_body(code, re.compile(r'\b(?:struct|class|enum)\s+' + kind + r'\b[^{]*\{'))

        for kind, required in _FADE_CONTRACTS.get(name, {}).items():
            bodies = scope(kind)
            body = re.sub(r'\s+', '', bodies[0][1]) if bodies else ''
            if len(bodies) != 1 or not all(token in body for token in required) or (
                    kind == 'LauncherEditorScrollView' and '.clipped(' in body):
                fail(bodies[0][2] if bodies else 0, f'{kind} must preserve the shared dynamic scroll edge fade.')
        if name == 'Settings/Components/SettingsForm.swift' and (
                'ScrollEdgeFade(frame:geometry.frame(in:.scrollView),viewport:geometry.bounds(of:.scrollView)?.height??0,'
                'header:header,fadesBottom:header==0)' not in re.sub(r'\s+', '', code)):
            fail(0, 'Settings sidebar and detail must fade only under the header, with no bottom mask or blur.')
        if name != 'Settings/Components/SettingsForm.swift' and re.search(r'\bfadesBottom\s*:\s*false\b', code):
            fail(0, 'Only main Settings viewports may disable bottom fading.')
        if name == 'ScrollEdgeBlur.swift' and re.sub(r'\s+', '', code).count('fadesBottom:Bool=true') != 3:
            fail(0, 'Keep bottom fading enabled by default for Launcher and other scrolling surfaces.')
        if name == 'ScrollEdgeBlur.swift' and not re.search(
                r'funcscrollEdgeFade\([^{}]*\)[^{]*\{mask\{GeometryReader\{[^{}]*fade\.stops\([^{}]*\.padding\(\.leading,leadingInset\)\}\}'
                r'\.overlay\{iffade\.blurSpec\.isActive\{ScrollEdgeBlurOverlay\(spec:fade\.blurSpec\)'
                r'\.allowsHitTesting\(false\)\.padding\(\.leading,leadingInset\)', re.sub(r'\s+', '', code)):
            fail(0, 'Keep the shared gradient and noninteractive variable blur together before the thumb.')
        if name == 'Launcher/LauncherForm.swift' and not re.search(
                r'\btypealias\s+LauncherEditorColumns\s*<[^>]+>\s*=\s*DSLauncherEditorColumns\s*<', code):
            fail(0, 'Launcher editors must use the shared DSLauncherEditorColumns viewport.')
        if name == 'AppKitScrollIndicator.swift' and not re.search(
                r'installAskyScrollIndicator\([^)]*\)\.enableEdgeFade\(header:\s*header,\s*fadesBottom:\s*fadesBottom\)', code):
            fail(0, 'The native viewport must install its clip mask.')

        wrapper = _FADE_WRAPPERS.get(name)
        owners = scope(wrapper[0]) if wrapper else []
        calls = list(re.finditer(r'\b(?:ScrollView|List)\b(?:\s*\.\s*init)?\s*(?=[({])', code))
        if wrapper and (len(calls) != 1 or len(owners) != 1):
            fail(0, f'Expected one controlled viewport in {wrapper[0]}.')
        for call in calls:
            if not any(start <= call.start() < start + len(body) for _, body, start in owners):
                fail(call.start(), 'Use AskyScrollView or a shared fading scroll wrapper, never a bare viewport.')
                continue
            end = _scroll_call_end(code, call.end())
            modifiers = list(_modifier_calls(code, end))
            mask = next((i for i, (mod, args) in enumerate(modifiers)
                         if mod == wrapper[1] and wrapper[2] in re.sub(r'\s+', '', args)), None)
            if mask is None or any(mod == '.settingsScrollIndicator' or 'FadingScrollIndicator(' in args
                                   for mod, args in modifiers[:mask]):
                fail(call.start(), f'{wrapper[0]} needs its own dynamic edge mask before the indicator.')

        for call in native.finditer(code):
            # Only the existing editable text surfaces own internal scrolling.
            if (name, call.group().split('(')[0]) in {
                ('Settings/Components/SettingsMultilineTextEditor.swift', 'NSScrollView'),
                ('Settings/Components/SettingsMultilineTextEditor.swift', 'SettingsPassthroughScrollView'),
                ('ComposerTextEditor.swift', 'ComposerScrollView'),
            }:
                continue
            line = code[code.rfind('\n', 0, call.start()) + 1:call.start()]
            binding = re.search(r'\b(\w+)\s*(?::\s*\w+\s*)?=\s*(?:AppKit\.)?$', line)
            _, owner = _enclosing_func_body(code, call.start())
            if not binding or not re.search(r'\b' + binding[1] + r'\.installAskyFadingViewport\s*\(', owner):
                fail(call.start(), 'Use installAskyFadingViewport on this NSScrollView.')
    return errors


_FORM_CONTRACTS = {
    'App/Sources/Settings/Components/FormKeyLoop.swift': (
        'view is SettingsChoiceAnchorView', 'window.makeFirstResponder(next)', 'choice.openMenu()', 'kVK_Tab'),
    'App/Sources/Settings/Components/SettingsChoiceMenu.swift': (
        'override var acceptsFirstResponder: Bool { canFocus }',
        'canFocus: enabled && actionTitle == nil && !options.isEmpty', 'session.returnFocus = anchor'),
    'App/Sources/Settings/Pages/Model/ModelPicker.swift': ('SettingsChoiceAnchorReader(', 'canFocus: enabled'),
    'App/Sources/Launcher/QuicklinkApplicationPicker.swift': ('SettingsChoiceAnchorReader(', 'canFocus: enabled'),
    'App/Sources/Settings/Components/SettingsDialog.swift': ('FormKeyLoop.controls(in: card',),
    'App/Sources/Settings/Chrome/SettingsEditingWindow.swift': ('FormKeyLoop.handle(event, in: self)',),
    'App/Sources/Launcher/LauncherPanelController.swift': ('FormKeyLoop.handle(event, in: self)',),
    'App/Sources/Settings/Architecture/SettingsPreferences.swift': (
        'try c.encode(scriptAliases, forKey: .scriptAliases)', 'try c.encode(scriptHotKeys, forKey: .scriptHotKeys)'),
    'Packages/KulaCore/Sources/LocalStore/ScriptCommandStore.swift': (),
}


def check_form_choices_and_aliases(root: Path) -> list[str]:
    """E42: gate the shared focus path and the single persisted script alias."""
    errors = []
    for rel, required in _FORM_CONTRACTS.items():
        path = root / rel
        if not path.exists():
            continue
        text = _swift_strip_comments(path.read_text(encoding='utf-8'))
        compact = re.sub(r'\s+', '', text)
        for token in required:
            if re.sub(r'\s+', '', token) not in compact:
                errors.append(f'{rel}:1: [E42] Restore the shared form contract: {token}')
        if path.name in ('ScriptCommandStore.swift', 'SettingsPreferences.swift'):
            forbidden = r'\b(?:var|let)\s+(?:keyword|scriptKeywords?|scriptCommandAliases)\b'
            if path.name == 'ScriptCommandStore.swift':
                forbidden += r'|\b(?:var|let)\s+alias\b'
            for match in re.finditer(forbidden, _swift_code(text), re.I):
                errors.append(_runtime_error(Path(rel), text, match.start(), '[E42] Store script aliases only in scriptAliases.'))
    for area in ('Launcher', 'Settings'):
        for path in (root / 'App/Sources' / area).rglob('*.swift'):
            text = _swift_strip_comments(path.read_text(encoding='utf-8'))
            for match in re.finditer(r'"(?:关键词(?:（可选）)?|Keyword(?: \(Optional\))?)"', text):
                errors.append(_runtime_error(path.relative_to(root), text, match.start(),
                                             '[E42] Use the shared Alias label for command triggers.'))
    for lang in BUNDLED_LANGUAGES:
        directory = root / 'App/Resources' / (lang + '.lproj')
        if not directory.is_dir():
            continue
        for name in ('Localizable', 'Commands', 'Snippets'):
            path = directory / (name + '.strings')
            if not path.exists():
                continue
            values = dict(STRINGS_ENTRY.findall(path.read_text(encoding='utf-8')))
            if name == 'Localizable':
                alias = values.get('别名', '').casefold()
                subtitle = values.get('通过别名或快捷键运行本机脚本', '').casefold()
                if not alias or alias not in subtitle:
                    errors.append(f'{path.relative_to(root)}:1: [E42] Script description must use the shared alias term.')
            for key, value in values.items():
                if key in ('关键词', '关键词（可选）') or re.fullmatch(
                        r'关键词(?:（可选）)?|關鍵[詞字](?:（選填）)?|Keyword(?: \(Optional\))?', value, re.I):
                    errors.append(f'{path.relative_to(root)}:1: [E42] Retired trigger label in {key!r}.')
    return errors


# Match SwiftUI builder scopes on masked Swift, retaining original source offsets.
# A conditional HStack below a toggle is an extra row. A button *inside* the
# existing HStack is a trailing control and must stay legal.
_FEEDBACK_STATE = re.compile(
    r'error|warning|conflict|fail(?:ed|ure)?|requiresApproval|unavailable|denied|'
    r'notFound|unknown|status|problem|validation|loginItemSettingsButton|needsAuthorization', re.I)
_FEEDBACK_SCOPE = re.compile(
    r'\b(?P<layout>VStack|LazyVStack|HStack|ZStack|Section|SettingsForm|SettingsDialogCard|'
    r'SettingsCardRow|SettingsCommandRow|SettingsRowLabel|DSSettingsDialogTemplate|DSSectionCard|DSFormCardBlock|overlay|background)'
    r'\s*(?:\([^{}]*?\)\s*)?\{|\bif\s+(?P<condition>[^{}]+?)\s*\{|'
    r'\bstruct\s+\w*(?P<row>Row|Cell)\b[^{}]*\{|[{}]')
_FEEDBACK_VIEW = re.compile(r'\b(?:Text|Label|(?:Settings)?Button|SettingsRowLabel|errorLabel)\s*\(')


def check_toast_actions(root: Path) -> list[str]:
    """E43: keep single-line status capsules on the shared layout and actions free of underlines."""
    errors = []
    layouts = {
        'DesignSystem/Tokens/DSMetrics.swift': (
            r'\bsingleLineHeight\s*:\s*CGFloat\s*=\s*40\s*$',
            r'\binset\s*:\s*CGFloat\s*=\s*6\s*$',
        ),
        'DesignSystem/Components/DSFeedback.swift': (
            r'\.statusToastLayout\s*\(\s*hasAction:\s*hasAction\s*\)',
            r'\.frame\s*\(\s*height:\s*StatusToastLayout\.contentHeight\s*\)',
        ),
        'Screenshot/ScreenshotPinWindow.swift': (r'\.statusToastLayout\s*\(\s*\)',),
    }
    for name, patterns in layouts.items():
        path = root / 'App/Sources' / name
        if not path.exists():
            continue
        code = _swift_code(path.read_text(encoding='utf-8'))
        if any(not re.search(pattern, code, re.M) for pattern in patterns):
            errors.append(f'{path.relative_to(root)}:1: [E43] Use statusToastLayout with a 40 pt capsule and 6 pt action inset.')
    for path in sorted((root / 'App/Sources').rglob('*.swift')):
        source = path.read_text(encoding='utf-8')
        if 'underline' not in source:
            continue
        code = _swift_code(source)
        for view in re.finditer(r'\b(?:struct|class|extension)\s+\w*(?:Toast|HUD)\w*\b[^{}]*\{', code):
            span = _extract_brace_block(code, view.end() - 1)
            if span:
                for match in re.finditer(r'\.\s*underline\s*\(', code[view.end():span[1]]):
                    errors.append(_runtime_error(path.relative_to(root), source, view.end() + match.start(),
                        '[E43] Use the shared translucent capsule button for HUD and toast actions.'))
    return errors


def check_settings_cell_feedback(root: Path) -> list[str]:
    """E43: keep transient errors and their recovery actions out of row layout."""
    errors = []
    for path in sorted((root / 'App/Sources/Settings').rglob('*.swift')):
        source = path.read_text(encoding='utf-8')
        code = _swift_code(source)
        findings = set()
        scopes = []
        for match in _FEEDBACK_SCOPE.finditer(code):
            if match.group() == '}':
                if scopes:
                    scopes.pop()
                continue
            layout = match['layout'] or match['row']
            condition = match['condition']
            parent = next((item for item in reversed(scopes) if item), None)
            scopes.append(layout)
            if parent in (None, 'HStack', 'ZStack', 'overlay', 'background') and not layout:
                continue
            if condition:
                span = _extract_brace_block(code, match.end() - 1)
                if not span:
                    continue
                content = code[match.end():span[1]]
                if (_FEEDBACK_STATE.search(condition) and _FEEDBACK_VIEW.search(content)
                        or re.search(r'^\s*Text\s*\([^{}]*?\.(?:kWarning|kTextNegative|red)\b', content)):
                    findings.add(match.start())
            if layout in ('VStack', 'LazyVStack', 'Section', 'DSSectionCard', 'DSFormCardBlock', 'SettingsDialogCard', 'SettingsCardRow'):
                span = _extract_brace_block(code, match.end() - 1)
                if span:
                    # Also catch switch branches that do not have an if scope.
                    for case in re.finditer(r'\bcase\s+([^:{}]+):\s*(?:Text|SettingsButton|errorLabel)\s*\(',
                                            code[match.end():span[1]]):
                        if _FEEDBACK_STATE.search(case[1]):
                            findings.add(match.end() + case.start())
        for match in re.finditer(r'\b(?:SettingsRowLabel|SettingsCommandRow)\s*\(', code):
            end = _skip_balanced(code, match.end() - 1, '(', ')')
            args = code[match.end():end]
            if re.search(r'\berror\s*:', args) or any(
                    _FEEDBACK_STATE.search(value) for value in re.findall(r'\bsubtitle\s*:\s*([^,]+)', args)):
                findings.add(match.start())
        for offset in sorted(findings):
            errors.append(_runtime_error(path.relative_to(root), source, offset,
                '[E43] Keep Settings rows stable. Use settingsToast for user-initiated failures and recovery.'))
    return errors


# Only unmigrated renderers retain the historical capsule. New shared controls use sm.
_SETTINGS_ACTION_SHAPE = r'DSRadius\.shape\(DSRadius\.sm\)'

_SETTINGS_CAPSULES = {
    ('Components/SettingsMoreMenu.swift', 'SettingsMoreMenu'):
        r'\.contentShape\(\s*Capsule\(\)\s*\)|\.modifier\(GlassToolbarCapsule\(\)\)',
    ('Components/SettingsSearchField.swift', 'SettingsSearchField'): r'\.nativeGlassBackground\(in:\s*Capsule\(\)\)',
    ('Components/SettingsSearchField.swift', 'SettingsPageSearch'): r'let\s+surfaceShape\s*=\s*Capsule\(\)',
    ('Pages/About/AboutUpdateProgressView.swift', 'AboutUpdateProgressView'):
        r'Capsule\(style:\s*\.circular\)\s*\.fill\(LinearGradient\([^()]*\)\)\s*'
        r'\.frame\(width:\s*2\.5,\s*height:\s*height\)',
}


def _settings_control_violations(code: str):
    """Inspect the specific view's modifiers, excluding unrelated rows, fields and icon frames."""
    width = re.compile(r'\b(?:minWidth|minimumWidth|width)\s*:')
    rim = re.compile(r'\.(?:stroke(?:Border)?|border)\s*\(')
    for call in re.finditer(r'\b(SettingsStatusBadge|DSTag|SettingsButton|Button)\s*(?=[({])', code):
        end = call.end()
        titled = False
        if code[end] == '(':
            end = _skip_balanced(code, end, '(', ')')
            arguments = code[call.end() + 1:end - 1].strip()
            titled = bool(arguments) and not re.match(r'(?:action|role)\s*:', arguments)
            if width.search(arguments) and call[1] != 'Button':
                yield call.start(), 'Remove explicit label widths.'
        # A trailing action closure can contain unrelated controls.
        closure = re.compile(r'\s*\{').match(code, end)
        if closure:
            end = _skip_balanced(code, closure.end() - 1, '{', '}')
        if call[1] == 'Button':
            label = re.compile(r'\s*label\s*:\s*\{').match(code, end)
            if label:
                end = _skip_balanced(code, label.end() - 1, '{', '}')
            start = label.end() if label else closure.end() if closure else end
            content = code[start:end]
            for text in re.finditer(r'\bText\s*\(', content):
                after = _skip_balanced(content, text.end() - 1, '(', ')')
                if any(n == '.frame' and width.search(a) for n, a in _modifier_calls(content, after)):
                    yield call.start(), 'Size button text to its content.'
            if not titled and not re.search(r'\bText\s*\(', content):
                continue
        for name, args in _modifier_calls(code, end):
            if name == '.frame' and width.search(args):
                yield call.start(), 'Size labeled controls to their content.'
            if name == '.frame' and call[1] != 'Button' and re.search(r'\bheight\s*:', args):
                yield call.start(), 'Use the shared control height.'
            if call[1] != 'Button' and (name == '.border' or rim.search(args)):
                yield call.start(), 'Tags and labeled actions must have no outline.'

    for match, body, offset in _find_type_body(code, re.compile(
            r'\b(?:(?:struct|enum)\s+(\w+)|func\s+(settingsBadgeSurface)\b)[^{]*\{')):
        name = match[1] or match[2]
        if name.endswith(('Tag', 'Badge')) or name == 'settingsBadgeSurface':
            if rim.search(body) or width.search(body):
                yield offset, 'Tags must be borderless and content-sized.'
            if name != 'SettingsStatusBadge' and name != 'settingsBadgeSurface' and 'SettingsStatusBadge(' not in body:
                yield offset, 'Use SettingsStatusBadge for metadata and status tags.'
        if name in ('SettingsButton', 'SettingsActionStyle'):
            if rim.search(body):
                yield offset, 'Labeled actions must be borderless.'
            if name == 'SettingsActionStyle':
                if (width.search(body) or not re.search(r'let\s+shape\s*=\s*' + _SETTINGS_ACTION_SHAPE, body)
                        or '.background(fill, in: shape)' not in body):
                    yield offset, 'Use the shared content-sized 6 pt action shape.'
            if re.search(r'\b(?:minWidth|minimumWidth)\b', body):
                yield offset, 'Remove button minimum widths.'
            if name == 'SettingsButton':
                label = body.partition('private var label:')[0]
                if re.search(r'\.frame\s*\(\s*width\s*:\s*(?!\s*iconOnly\s*\?)\S', label):
                    yield offset, 'Only icon-only buttons have a fixed frame.'
                if not all(token in label for token in ('SettingsActionStyle(', 'SettingsMetrics.buttonInset',
                                                        'SettingsMetrics.buttonIconInset', '.fixedSize(horizontal: true, vertical: false)')):
                    yield offset, 'Use the shared content-sized action style and insets.'
                if 'SettingsMetrics.buttonHeight' not in label:
                    yield offset, 'Use the shared 24 pt button height.'
        if name == 'settingsBadgeSurface':
            if (not all(token in body for token in ('SettingsMetrics.badgeHeight', 'SettingsMetrics.badgeInset'))
                    or not re.search(r'\.background\(tone\.fill\(scheme\),\s*in:\s*' + _SETTINGS_ACTION_SHAPE, body)):
                yield offset, 'Use the shared 20 pt tag surface with 6 pt corners.'
        if name == 'SettingsStatusBadge' and '.settingsBadgeSurface(' not in body:
            yield offset, 'Render status using the shared tag surface.'
        if name == 'SettingsMetrics':
            for key, value in [('badgeHeight', 20), ('badgeInset', 8.5),
                               ('buttonHeight', 24), ('buttonInset', 12), ('buttonIconInset', 10)]:
                if not re.search(rf'\b{key}\s*:\s*CGFloat\s*=\s*{re.escape(str(value))}\s*$', body, re.M):
                    yield offset, f'Keep {key} at {value} pt.'


def check_settings_tag_shapes(root: Path) -> list[str]:
    """E45: Keep Settings and onboarding tags and buttons compact and content-sized."""
    base = root / 'App/Sources/Settings'
    errors = []
    forbidden = re.compile(
        r'\b(?:Capsule|GlassToolbarCapsule|OnboardingCapsule|InlineStatusPill)\b|\.\s*capsule\b|'
        r'(?:\bcornerRadius\s*[:=]|\.\s*cornerRadius\s*\()\s*'
        r'(?:\d{3,}|99\b|\.infinity\b|(?:\w+\.)*\w*[Hh]eight\s*(?:/\s*2\b|\*\s*0\.5\b))')
    onboarding = base.parent / 'Onboarding'
    for path in sorted([*base.rglob('*.swift'), *onboarding.rglob('*.swift')]):
        code = _swift_code(path.read_text(encoding='utf-8'))
        for offset, issue in _settings_control_violations(code):
            errors.append(_runtime_error(path.relative_to(root), code, offset, '[E45] ' + issue))
        if not forbidden.search(code):
            continue
        allowed = set()
        relative = path.relative_to(base).as_posix() if path.is_relative_to(base) else None
        for match, body, offset in _find_type_body(code, re.compile(r'\b(?:struct|func)\s+(\w+)\b[^{]*\{')):
            pattern = _SETTINGS_CAPSULES.get((relative, match[1]))
            if pattern:
                for use in re.finditer(pattern, body):
                    allowed.update(offset + token.start() for token in forbidden.finditer(body, *use.span()))
        for use in forbidden.finditer(code):
            if use.start() not in allowed:
                errors.append(_runtime_error(path.relative_to(root), code, use.start(),
                    '[E45] Use DSTag, DSButton or shared Settings controls for shared controls.'))
    template = base.parent / 'DesignSystem/Blocks/DSDialogShell.swift'
    if template.is_file():
        code = _swift_code(template.read_text(encoding='utf-8'))
        for style in ('dialogCancel', 'dialogSubmit'):
            if not re.search(r'DSButton\([^)]*style:\s*\.' + style + r'\b', code):
                errors.append(f'{template.relative_to(root)}: [E45] Use DSButton.{style} in the shared dialog footer.')
        for pattern in (r'case\s+\.commandReturn:\s*modifiers\s*==\s*\.command\b',
                        r'dialogShortcut:\s*primary\.shortcut', r'DSDialogKeyboard\(primary:\s*primary,\s*close:\s*close\)'):
            if not re.search(pattern, code):
                errors.append(f'{template.relative_to(root)}: [E45] Share submission policy between keyboard and keycaps.')
    # Keep the retired AppKit dialog renderer out of the shared glass controls.
    native = base.parent / 'NativeGlassBackground.swift'
    if native.is_file():
        code = _swift_code(native.read_text(encoding='utf-8'))
        for match in re.finditer(r'\bclass\s+LegacyCompatibleButton\b', code):
            errors.append(_runtime_error(native.relative_to(root), code, match.start(),
                '[E45] Use the shared DSButton dialog actions instead of LegacyCompatibleButton.'))
    return errors


# Recursively include new Settings pages and their editors from the start.
_DESIGN_SYSTEM_V2_PATHS = (
    'Settings/Pages', 'Settings/Architecture', 'Settings/Chrome/SettingsDetailHost.swift',
    'Settings/Components/SettingsDialog.swift', 'StarRepositoryRow.swift',
)
_DESIGN_SYSTEM_PATHS = ('DesignSystem/Components', 'DesignSystem/Blocks', 'DesignSystem/Launcher', 'DesignSystem/AI', 'DesignSystem/Storybook')
_DS_BANS = {
    'DSColor': r'\b(?:NS)?Color\s*(?:\.\s*init\s*)?\(\s*(?:(?:red|white|hue|(?:calibrated|device)\w*|srgbRed|hex)\s*:|\.(?:sRGB|displayP3)\b)'
               r'|\b(?:NS)?Color\s*\.\s*(?:black|white|primary|secondary|red|orange|yellow|green|blue|purple|pink|gray|accentColor)\b'
               r'|\b(?:NS)?Color\s*\(\s*0x[\da-fA-F]+\b',
    'DSTypography': r'\.\s*(?:font\s*\(\s*(?:Font\s*)?\.\s*system|lineSpacing|lineHeight)\s*\('
                    r'|\b(?:NSFont\s*\.\s*(?:monospacedSystemFont|systemFont)|Font\s*\.\s*system)\s*\(',
    'DSTypography.Token.metricValue': r'\bDINish\s*\.\s*bold\s*\(|\bDSTypography\s*\.\s*metric\b'
                                      r'|\b(?:Font|NSFont)\s*\.\s*custom\s*\(',
    'DSRadius': r'\bcornerRadius\s*(?::|=(?!=))(?!\s*DSRadius\s*\.)|\.\s*cornerRadius\s*\(',
    'DSBorderWidth': r'\b(?:lineWidth|borderWidth)\s*(?::|=(?!=))(?!\s*DSBorderWidth\s*\.)',
    'DSElevation': r'\.\s*shadow\s*\(',
    'DSBackdropBlur': r'\.\s*blur\s*\(\s*radius\s*:',
}


_FORM_LABEL_DECLARATION = re.compile(
    r'\b(?:struct|extension|func|var)\s+\w*(?:[Ff]ormLabel|[Ff]ieldLabel)\b[^{]*\{'
)
_FORM_INPUT = re.compile(
    r'\b(?:DS(?:Input|AddressField|SecureField|PathField|IconInput|MultilineField|Select|Slider|Switch|Stepper|SegmentedControl|Checkbox)|'
    r'SettingsMultilineTextEditor|LauncherFieldInput|TextField|SecureField|TextEditor|Toggle|control)\s*\('
)


_FORM_LABEL_GAP = re.compile(r'\s*(?:Spacer\([^()]*\)\s*)?')
_FORM_LABEL_INK = re.compile(r'\bDSColor\.Text\.(?:formLabel|tertiary)\b')


def _form_label_violations(code: str):
    """Check label declarations and per-use overrides without recoloring a control's value or a DSCell."""
    issue = 'Use DSColor.Text.formLabel (tertiary) for standalone form labels.'
    for _, body, start in _find_type_body(code, _FORM_LABEL_DECLARATION):
        if re.search(r'\b(?:Text|DSLabel)\s*\(', body) and not _FORM_LABEL_INK.search(body):
            yield start, issue
    # Catch a hand-written field label immediately preceding its editor, even in a new file.
    for call in re.finditer(r'\b(?:Text|DSLabel)\s*\(', code):
        end = _skip_balanced(code, call.end() - 1, '(', ')')
        for modifier, args in _modifier_calls(code, end):
            end = code.index(modifier, end) + len(modifier) + len(args)
        label = code[call.start():end]
        gap = _FORM_LABEL_GAP.match(code, end)
        if _FORM_INPUT.match(code, gap.end()) and '.sectionHeader' not in label and not _FORM_LABEL_INK.search(label):
            # Some settings cards build their own single-height switch rows.
            if '.cellTitle' in label:
                stack = code.rfind('HStack', 0, call.start())
                opening = code.find('{', stack, call.start()) if stack >= 0 else -1
                if opening >= 0:
                    row_end = _skip_balanced(code, opening, '{', '}')
                    modifiers = _extract_modifier_chain(code, row_end)
                    if row_end > gap.end() and '.dsRowBoundary(' in modifiers and 'DSSizing.cellSingleHeight' in modifiers:
                        continue
            yield call.start(), issue
    for call in re.finditer(r'\b\w*(?:FormLabel|FieldLabel)\s*\(', code):
        end = _skip_balanced(code, call.end() - 1, '(', ')')
        for modifier, args in _modifier_calls(code, end):
            if modifier in ('.foregroundStyle', '.foregroundColor', '.dsTextStyle') and not _FORM_LABEL_INK.search(args):
                yield call.start(), issue
                break


def _form_dialog_violations(code: str):
    forms = r'(?:DSFormDialog|DSSettingsDialogTemplate|DSDialogShell)'
    artwork = r'(?:\w*(?:icon|artwork|image|glyph|symbol)\w*)'
    error = 'Form dialog titles must be text-only. Remove the header artwork and its slot.'
    for call in re.finditer(r'\b' + forms + r'\s*(?:\.\s*init\s*)?\(', code):
        end = _skip_balanced(code, call.end() - 1, '(', ')')
        if re.search(r'\b' + artwork + r'\s*:', code[call.end():end], re.I):
            yield call.start(), error
    # Inspect the chrome declarations, leaving icons inside actual business fields alone.
    headers = re.compile(r'\b(?:struct|extension)\s+' + forms + r'\b[^{]*\{')
    for _, body, start in _find_type_body(code, headers):
        match = re.search(r'\b(?:var|let|func)\s+' + artwork + r'\b|'
                          r'\b(?:Image|NSImage|Label|DSIcon|LauncherSystemArtwork)\s*[(.]|'
                          r'\b(?:icon|iconAsset|titleIcon|headerIcon|artwork|glyph|symbol)\b', body, re.I)
        if match:
            yield start + match.start(), error


def _settings_input_violations(code: str):
    """Keep a field's own height separate from its enclosing 46 pt row."""
    for call in re.finditer(r'\b(?:DSInput|DSAddressField|DSSecureField|DSPathField|DSIconInput|TextField|SecureField)\s*\(', code):
        end = _skip_balanced(code, call.end() - 1, '(', ')')
        closure = re.match(r'\s*\{', code[end:])
        if closure:
            end = _skip_balanced(code, end + closure.end() - 1, '{', '}')
        for modifier, args in _modifier_calls(code, end):
            if modifier == '.environment' and 'settingsInputHeight' in args:
                yield call.start(), 'Use dsInlineFields() on the enclosing row.'
            if modifier == '.frame' and re.search(r'\b(?:height|minHeight|maxHeight)\s*:', args):
                if not re.search(r'\bheight\s*:\s*DSSizing\.(?:cellSingleHeight|inlineInputHeight)\b', args):
                    yield call.start(), 'Let single-line inputs inherit the row height.'
    for match in re.finditer(r'\bSecureField\s*\(', code):
        yield match.start(), 'Use DSSecureField for Settings credentials.'


def _ds_control_violations(code: str):
    for call in re.finditer(r'\bDSButton\s*\(', code):
        end = _skip_balanced(code, call.end() - 1, '(', ')')
        args = code[call.end():end]
        if re.search(r'\bicon\s*:', args) and not re.search(r'\bstyle\s*:\s*\.(?:iconOnly|liquidGlassCircle)\b', args):
            yield call.start(), 'Keep labeled DSButton actions text-only.'
        if re.search(r'\bstyle\s*:\s*(?:DSButton\s*\.\s*Style\s*)?\.\s*destructive\b', args):
            yield call.start(), 'Use neutral DSButton actions for deletion, clearing and reset.'
    # Restrict exceptions to the actual switch and the glass branch of DSButton.
    exceptions = []
    for match, body, offset in _find_type_body(code, re.compile(r'\bstruct\s+(DSSwitch|DSButton)\b[^{]*\{')):
        if match[1] == 'DSSwitch':
            exceptions.append((offset, offset + len(body), 'DSRadius.pill'))
        else:
            for _, branch, start in _find_type_body(body, re.compile(r'\bif\s+style\s*==\s*\.liquidGlassCircle\s*\{')):
                exceptions.append((offset + start, offset + start + len(branch), 'Circle'))
    for use in re.finditer(r'\bDSRadius\s*\.\s*pill\b|\b(?:Capsule|Circle)\b|\.\s*capsule\b', code):
        shape = re.sub(r'\s+', '', use[0])
        if not any(start <= use.start() < end and shape == allowed for start, end, allowed in exceptions):
            yield use.start(), 'Use continuous DSRadius corners. Reserve pills for DSSwitch and circles for glass navigation.'
    for field in re.finditer(r'\b(?:TextField|SecureField)\s*\(', code):
        end = _skip_balanced(code, field.end() - 1, '(', ')')
        if any(name in ('.dsTextStyle', '.baselineOffset') for name, _ in _modifier_calls(code, end)):
            yield field.start(), 'Use the control font directly on native editors.'


# Inspect style arguments, not animation math, indices or fixture data. AI
# samples take in-memory values and closures, never a real service or page.
_DS_AI_BANS = {
    'Use AI sizing and spacing tokens.':
        r'\b(?:spacing|width|height|minWidth|minHeight|maxWidth|maxHeight|fontSize)\s*:\s*-?\d'
        r'|\.\s*padding\s*\(\s*(?:\.\w+\s*,\s*)?-?\d',
    'Use semantic AI colors and motion tokens.':
        r'\.\s*opacity\s*\(\s*\d+(?:\.\d+)?\s*\)'
        r'|\.\s*(?:foregroundStyle|foregroundColor|fill|tint)\s*\(\s*\.(?:white|black|primary|secondary|red|blue|gray)\b',
    'Keep AI components independent of pages and external services.':
        r'\b(?:Settings\w*|Launcher\w*|AgentModel|AppModel|Keychain|URLSession|AsyncImage|NSWorkspace|'
        r'NSOpenPanel|NSPasteboard|FileManager|UserDefaults|AVAudioEngine|SCStream|MessageClipboard|'
        r'ChatLinkCard|ChatImageGallery|ChatSourcePreview|ReasoningEffortPicker)\b',
}


# The AI tab owns navigation, arrangement and the AppKit bridge only. Chat
# content must pass through the production root, including native text views.
def _ai_storybook_violations(code: str):
    for declaration in re.finditer(
            r'\b(?:struct|class|enum|extension)\s+(\w+)[^{]*?:[^{]*?\b(?:View|ViewModifier|Layout|'
            r'NSViewRepresentable|NSViewControllerRepresentable|NSView|NSHostingView|Shape)\b', code):
        if declaration[1] not in {'DSAIGallery', 'DSAIPanes', 'DSAINativePane'}:
            yield declaration.start(), 'Keep AI scene fixtures data-only. Mount AgentView in DSAINativePane.'
    for match in re.finditer(
            r'\b(?:Text|TextField|TextEditor|DSLabel|Label|Button|Image|Canvas|Path|Rectangle|Grid|GridRow|Table|'
            r'LazyVGrid|ZStack|Divider|Slider|NSButton|NSTextField|NSTextView|NSImageView|NSVisualEffectView|'
            r'DSAI\w*(?:Block|Badge|Menu|Tile|Tray|Track|Window|Transcript|Cards|Attachments))\s*[(\{]'
            r'|\.\s*(?:overlay|shadow|dsElevation|glassEffect|nativeGlassBackground|offset|fill|stroke|'
            r'addSubview|addSublayer|draw)\s*[(\{]|\.\s*shadow(?:Opacity|Radius|Color|Offset)\s*=', code):
        yield match.start(), 'Render AI content through AgentView. Do not redraw content, menus, material or shadows.'


def _ds_small_text(code: str):
    # Check literal font sizes, including the source of truth in Tokens. Artwork
    # dimensions, strokes and the three SF Symbol fonts are not text sizes.
    literal = r'(?P<size>\d+(?:\.\d+)?)\b'
    for match in re.finditer(
        r'(?:\b(?:systemFont|monospacedSystemFont|monospacedDigitSystemFont|boldSystemFont|NSFont|system|custom|font)\s*\([^(){}]*?'
        r'\b(?:ofSize|size|fixedSize)\s*:\s*|\bfontSize\s*(?::\s*\w+)?\s*[:=]\s*)' + literal, code
    ):
        prefix = code[code.rfind('\n', 0, match.start()) + 1:match.start()]
        if re.search(r'\bstatic let (?:keySymbol|minusSymbol|clearSymbol)\s*=\s*Font\.$', prefix):
            continue
        if float(match['size']) < 12:
            yield match.start('size')
    for sizes in re.finditer(r'\b(?:system|custom)\s*\([^(){}]*?\bsize\s*:\s*\[([^\]]+)\]', code):
        for item in re.finditer(literal, sizes[1]):
            if float(item['size']) < 12:
                yield sizes.start(1) + item.start()
    for _, body, start in _find_type_body(code, re.compile(r'\bvar\s+fontSize\s*:\s*CGFloat\s*\{')):
        for match in re.finditer(r'(?:\breturn\s+|:\s*|^\s*)' + literal, body, re.MULTILINE):
            if float(match['size']) < 12:
                yield start + match.start('size')


_FEEDBACK_TYPE = re.compile(
    r'\b(?:struct|class|extension)\s+(\w*(?:Toast|ErrorBanner|ErrorBar|ErrorBubble|ErrorHUD|ErrorOverlay|ErrorPill)\w*'
    r'|DSFeedback|QuickActionBubble|QuickActionRunner|WindowRoomHUD)\b[^{]*\{'
)


def _feedback_violations(source: str):
    """Check status views and Quick Action recovery only, leaving result toolbar icons alone."""
    code = _swift_code(source)
    literals = _swift_strip_comments(source)
    for view, body, start in _find_type_body(code, _FEEDBACK_TYPE):
        if view[1] == 'QuickActionBubble':
            if not re.search(r'\bDSFeedback\s*\(', body):
                yield start, 'Render Quick Action recovery through DSFeedback.'
            for _, status, offset in _find_type_body(body, re.compile(r'\bvar\s+(?:body|status)\s*:\s*some\s+View\s*\{')):
                yield from _feedback_style_violations(status, literals, start + offset)
        else:
            yield from _feedback_style_violations(body, literals, start)


def _feedback_style_violations(code: str, literals: str, start: int):
    for match in re.finditer(r'\bCapsule\s*\(|\.\s*capsule\b|\bDSRadius\s*\.\s*pill\b'
                             r'|\.\s*underline\s*\(|\bLink\s*\(|\bcircular\s*:\s*true\b'
                             r'|\b(?:radius|cornerRadius)\s*[:=]\s*'
                             r'(?:min\s*\([^)]*\)|[\w.]*[Hh]eight)\s*/\s*2\b', code):
        yield start + match.start(), 'Use DSFeedback for recovery and reserve round ends for compact feedback.'
    for match in re.finditer(r'[·•]', literals[start:start + len(code)]):
        yield start + match.start(), 'Use individual feedback actions instead of dot-separated labels.'


def check_design_system_tokens(root: Path) -> list[str]:
    """E46: Keep raw styling in Tokens and avoid trapping projections throughout DesignSystem."""
    errors = []
    projection = re.compile(
        r'\bBinding\s*(?:<[^(){};]+>\s*)?(?:\.\s*init\s*)?\(\s*'
        r'(?:\$|(?:\w+\s*\.\s*)*\$?\w+\s*\))'
    )
    for path in sorted((root / 'App/Sources').rglob('*.swift')):
        source = path.read_text(encoding='utf-8')
        if ('FormLabel' in source or 'FieldLabel' in source or _FORM_LABEL_DECLARATION.search(source)
                or _FORM_INPUT.search(source)):
            for offset, issue in _form_label_violations(_swift_code(source)):
                errors.append(_runtime_error(path.relative_to(root), source, offset, '[E46] ' + issue))
        if _FEEDBACK_TYPE.search(source):
            for offset, issue in _feedback_violations(source):
                errors.append(_runtime_error(path.relative_to(root), source, offset, '[E46] ' + issue))
    shared_chrome = ('Settings/Chrome', 'Settings/Components')
    for scope in ('DesignSystem', *shared_chrome, *_DESIGN_SYSTEM_V2_PATHS):
        target = root / 'App/Sources' / scope
        for path in ([target] if target.is_file() else sorted(target.rglob('*.swift'))):
            if scope in shared_chrome and path.relative_to(root / 'App/Sources').as_posix() in _DESIGN_SYSTEM_V2_PATHS:
                continue
            source = path.read_text(encoding='utf-8')
            code = _swift_code(source)
            relative = path.relative_to(root / 'App/Sources').as_posix()
            if relative.startswith(('DesignSystem/AI/', 'DesignSystem/Storybook/AI/')):
                for issue, pattern in _DS_AI_BANS.items():
                    for match in re.finditer(pattern, code):
                        errors.append(_runtime_error(path.relative_to(root), code, match.start(), '[E46] ' + issue))
            if relative.startswith('DesignSystem/Storybook/AI/'):
                for offset, issue in _ai_storybook_violations(code):
                    errors.append(_runtime_error(path.relative_to(root), code, offset, '[E46] ' + issue))
            for offset, issue in _alert_warning_violations(code, relative):
                errors.append(_runtime_error(path.relative_to(root), code, offset, '[E46] ' + issue))
            for offset, issue in _form_dialog_violations(code):
                errors.append(_runtime_error(path.relative_to(root), code, offset, '[E46] ' + issue))
            for offset in _ds_small_text(code):
                errors.append(_runtime_error(path.relative_to(root), code, offset,
                                             '[E46] Text must be at least 12 pt.'))
            if relative.startswith(('Settings/', 'DesignSystem/Blocks/', 'DesignSystem/Components/')):
                for match in re.finditer(r'\.(?:clipShape|background|overlay)\s*\([^{};\n]*?\bCircle\s*\(', code):
                    errors.append(_runtime_error(path.relative_to(root), code, match.start(),
                                                 '[E46] Use continuous DSRadius corners for inline actions.'))
                for match in re.finditer(r'\b(?:DSSectionCard|DSFormCardBlock|DSDivider)\s*\([^{}]*?\binset:\s*'
                                         r'(?!\s*DSSpacing\.cardRowHorizontalPadding\b)(?:DSSpacing\.\w+|\d+)', code):
                    errors.append(_runtime_error(path.relative_to(root), code, match.start(),
                                                 '[E46] Use the shared 16 pt cardRowHorizontalPadding.'))
                for match in re.finditer(r'\.padding\s*\(\s*\.horizontal\s*,\s*(?:12|14|18|20|DSSpacing\.md)\s*\)'
                                         r'[^{}\n]*?\.dsRowBoundary\s*\(', code):
                    errors.append(_runtime_error(path.relative_to(root), code, match.start(),
                                                 '[E46] Use the shared 16 pt cardRowHorizontalPadding.'))
            if relative.startswith('Settings/Pages/'):
                for offset, issue in _settings_input_violations(code):
                    errors.append(_runtime_error(path.relative_to(root), code, offset, '[E46] ' + issue))
            if scope in shared_chrome:
                continue
            if scope == 'DesignSystem':
                for match in projection.finditer(code):
                    errors.append(_runtime_error(path.relative_to(root), code, match.start(),
                                                 '[E46] Use Binding(get:set:) with a snapshot and guarded writes '
                                                 'instead of an optional binding projection.'))
                if not any(path.is_relative_to(root / 'App/Sources' / folder) for folder in _DESIGN_SYSTEM_PATHS):
                    continue
            for offset, issue in _ds_control_violations(code):
                errors.append(_runtime_error(path.relative_to(root), code, offset, '[E46] ' + issue))
            for token, pattern in _DS_BANS.items():
                for match in re.finditer(pattern, code):
                    errors.append(_runtime_error(path.relative_to(root), code, match.start(),
                                                 f'[E46] Use {token} instead of raw styling.'))
            for match in re.finditer(r'#(?:hex\b|[a-fA-F0-9]{3,4}\b|[a-fA-F0-9]{6}(?:[a-fA-F0-9]{2})?\b)',
                                     _swift_strip_comments(source)):
                errors.append(_runtime_error(path.relative_to(root), source, match.start(),
                                             '[E46] Use DSColor instead of a hex literal.'))
    return errors


# File-specific invariants must not turn green merely because their target moved.
# Keep partial rule fixtures independent by doing this only at the repository entry point.
_RULE_TARGETS = {
    'E46': ' '.join('App/Sources/' + path for path in (*_DESIGN_SYSTEM_PATHS, *_DESIGN_SYSTEM_V2_PATHS,
                                                       'DesignSystem/Tokens', 'QuickActions/QuickActionBubble.swift',
                                                       'DesignSystem/Components/DSFeedback.swift')),
    'E45': ('App/Sources/DesignSystem/Blocks/DSDialogShell.swift App/Sources/DesignSystem/Blocks/DSSettingsDialogTemplate.swift App/Sources/NativeGlassBackground.swift App/Sources/Settings/Components/SettingsDialog.swift '
            'App/Sources/Settings App/Sources/Settings/Components/SettingsMetrics.swift '
            'App/Sources/Settings/Components/SettingsControls.swift App/Sources/Onboarding/OnboardingWindow.swift'),
    'E43': 'App/Sources/Settings App/Sources/ClipboardStatusToast.swift App/Sources/Screenshot/ScreenshotPinWindow.swift',
    'E41': 'App/Tests/FormPolishRegression.swift ' + ' '.join(
        'App/Sources/' + name for name in sorted(_FADE_WRAPPERS.keys() | _FADE_CONTRACTS.keys())),
    'E42': ' '.join(_FORM_CONTRACTS),
    'E38': ' '.join(_LINK_FILES),
    'E39': _LAUNCHER_FORM,
    'E40': 'App/Tests/MoreActionsScrollRegression.swift ' + ' '.join(
        'App/Sources/' + name for name in sorted(_MENU_FILES)),
    'E1': 'App/Sources Packages/KulaCore/Sources/AgentHost Packages/KulaCore/Sources/DirectActions MCPBridge/Sources',
    'E3': 'App/Sources/Settings/Pages/Extensions',
    'E4': 'App/Sources/SurfaceWindow.swift App/Sources/Launcher App/Sources/QuickActions App/Sources/Agent',
    'E5': ('App/Sources/LauncherIconTile.swift App/Sources/LauncherFunctionIcon.swift '
           'scripts/mingcute-icons.json App/Sources/MingCute.swift App/Assets.xcassets/Agent.imageset '
           'Packages/KulaCore/Sources/ToolService/WindowTilingCommand.swift '
           'Packages/KulaCore/Sources/ToolService/SystemActionCatalog.swift '
           'Packages/KulaCore/Sources/ToolService/SystemSettingCatalog.swift '
           'Packages/KulaCore/Sources/ToolService/WindowRoom.swift'),
    'E6': 'Casks/asky.rb',
    'E7': 'AGENTS.md README.md docs/development.md',
    'E8': 'Packages/KulaCore/Sources/Contracts/Resources',
    'E12': 'App/Resources',
    'E14': ('App/Sources/QuickActions/QuickActionBubble.swift App/Sources/ChatSourcePreview.swift '
            'App/Sources/ChatTextSelection.swift App/Sources/LauncherView.swift '
            'App/Sources/Settings/Chrome/SettingsSubpageNavigation.swift App/Sources/Onboarding/OnboardingWindow.swift'),
    'E16': ('App/Sources/LauncherActions.swift App/Sources/ClipboardWindow.swift App/Sources/Launcher/LauncherForm.swift '
            'App/Sources/Settings/Components/SettingsMoreMenu.swift App/Sources/ContentPreviewWindow.swift'),
    'E17': 'App/Sources/Settings/Architecture/ShortcutCoordinator.swift',
    'E18': ('App/Sources/Settings/Chrome/SettingsWindow.swift App/Sources/AgentView.swift App/Sources/AppDialogModifier.swift '
            'App/Sources/AppDialogPresenter.swift App/Sources/Settings/Components/SettingsDialog.swift '
            'App/Sources/Settings/Chrome/SettingsSidebar.swift Packages/KulaCore/Sources/Theme/Tokens.swift'),
    'E19': 'project.yml',
    'E20': 'App/Tests/swift_source_strings.py',
    'E28': 'Packages/KulaCore/Sources/ToolService/GeneratedFileService.swift',
    'E29': 'App/Sources/AskyApp.swift',
    'E34': 'App/Sources/ChatMarkdownView.swift App/Sources/Launcher/PluginFields.swift',
    'E35': ('Packages/KulaCore/Sources/AgentHost/NativeSubagentRunner.swift Packages/KulaCore/Sources/Adapters/SoulUpdateTool.swift '
            'Packages/KulaCore/Sources/LocalStore/Schema.swift Packages/KulaCore/Sources/ToolService/ManagedStorageSweeper.swift'),
    'E36': ('Packages/KulaCore/Sources/Contracts/ToolResultCard.swift Packages/KulaCore/Sources/Contracts/Tools.swift '
            'App/Sources/ToolResultCardView.swift App/Sources/DataSourceIcon.swift App/Sources/ChatFormView.swift '
            'App/Sources/ChatForm.swift App/Sources/Agent/CardTemplates App/Tests/ChatCardCatalogRegression.swift '
            'App/Sources/ChatLinkCard.swift App/Sources/ChatImageGallery.swift App/Sources/ChatMarkdownTableView.swift'),
}


def check_rule_targets(root: Path) -> list[str]:
    errors = []
    for rule, targets in _RULE_TARGETS.items():
        for rel in targets.split():
            path = root / rel
            if not path.exists() or (path.is_dir() and 'Sources' in path.parts and not any(path.rglob('*.swift'))
                                     and path.name != 'Resources'):
                errors.append(f'{rel}:1: [{rule}] Missing scan target. Update the rule and its fixtures if moved.')
    return errors


def run_all_checks(root: Path) -> list[str]:
    checks = [
        check_rule_targets,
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
        check_design_system_tokens,
        check_filename_middle_truncation,
        check_app_localization_parity,
        check_textview_cursor_guard,
        check_back_button_surfaces,
        check_liquid_glass_morphing_invariants,
        check_sent_card_invariants,
        check_more_actions_menu_invariants,
        check_neutral_action_menus,
        check_shortcut_coordination_invariants,
        check_window_and_dialog_invariants,
        check_concurrency_and_plist_safety,
        check_unlocalized_errors_and_core_keys,
        check_swift_safety,
        check_glass_surface_fallback_invariants,
        check_cooperative_pool_blocking,
        check_wkwebview_preview_security,
        check_subprocess_tree_termination,
        check_ui_lifecycle_and_io_hazards,
        check_animation_timeline_discipline,
        check_menu_navigation_and_settings_bindings,
        check_resource_and_timer_leak_guards,
        check_gui_drawing_and_recursion_safety,
        check_voice_permissions,
        check_subagent_and_parallel_invariants,
        check_chat_card_templates,
        check_reply_protocol,
        check_launcher_deep_links,
        check_launcher_form_footer,
        check_more_actions_scroll,
        check_scroll_edge_fades,
        check_form_choices_and_aliases,
        check_settings_cell_feedback,
        check_settings_tag_shapes,
        check_toast_actions,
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
    print('PASS: all repository rule checks passed (E1-E46)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
