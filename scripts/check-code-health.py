#!/usr/bin/env python3
"""Repository code health, dead asset, performance, and boundary auditor for Asky.

Usage:
  python3 scripts/check-code-health.py
  python3 scripts/check-code-health.py --category dead-assets --category localization
  python3 scripts/check-code-health.py --json
  python3 scripts/check-code-health.py --fail-on-high   # exits non-zero when HIGH issues exist
  python3 scripts/check-code-health.py --strict         # exits non-zero when HIGH/MEDIUM issues exist
"""
from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import asdict, dataclass
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent

STRINGS_ENTRY = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)
BUNDLED_LANGUAGES = ("en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "pt")
EXCLUDED_DIRS = {"build", "DerivedData", "node_modules", ".git", ".build"}


@dataclass
class Finding:
    category: str
    severity: str  # HIGH | MEDIUM | LOW
    location: str
    message: str


def strip_swift_comments(text: str) -> str:
    return re.sub(r"(?m)^[ \t]*//.*$", "", text)


def iter_files(root: Path, rel_dirs: list[str], suffixes: set[str]) -> list[Path]:
    out: list[Path] = []
    for rel in rel_dirs:
        base = root / rel
        if not base.exists():
            continue
        for p in sorted(base.rglob("*")):
            rel_parts = p.relative_to(root).parts
            if any(part in EXCLUDED_DIRS or (part.startswith(".") and part != ".githooks") for part in rel_parts):
                continue
            if p.is_file() and p.suffix in suffixes:
                out.append(p)
    return out


def check_dead_assets(root: Path) -> list[Finding]:
    """H1: Detect dead .imageset/.colorset entries and unused MingCute icon aliases."""
    findings: list[Finding] = []
    xcassets = root / "App/Assets.xcassets"
    if not xcassets.exists():
        return findings

    prod_files = iter_files(
        root,
        ["App/Sources", "Packages/KulaCore/Sources", "MCPBridge/Sources", "PluginSupport", "examples"],
        {".swift", ".mjs", ".js", ".json"},
    )
    test_files = iter_files(root, ["App/Tests", "Packages/KulaCore/Tests"], {".swift", ".py"})

    non_mc_prod = "\n".join(
        strip_swift_comments(p.read_text(encoding="utf-8", errors="ignore"))
        for p in prod_files
        if p.name != "MingCute.swift"
    )
    test_concat = "\n".join(p.read_text(encoding="utf-8", errors="ignore") for p in test_files)
    project_yml = (root / "project.yml").read_text(encoding="utf-8") if (root / "project.yml").exists() else ""

    mingcute_swift = root / "App/Sources/MingCute.swift"
    mc_map: dict[str, str] = {}
    if mingcute_swift.exists():
        mc_map = dict(re.findall(r'"([^"]+)"\s*:\s*"([^"]+)"', mingcute_swift.read_text(encoding="utf-8")))
    reverse_mc: dict[str, list[str]] = {}
    for sym, asset in mc_map.items():
        reverse_mc.setdefault(asset, []).append(sym)

    dq_lit_re = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
    prod_literals = set(dq_lit_re.findall(non_mc_prod))
    test_literals = set(dq_lit_re.findall(test_concat))
    prod_words = set(re.findall(r"\b[A-Za-z0-9_]+\b", non_mc_prod))

    for sym, asset in sorted(mc_map.items()):
        if sym not in prod_literals and sym not in test_literals:
            findings.append(
                Finding(
                    category="dead-assets",
                    severity="LOW",
                    location="App/Sources/MingCute.swift",
                    message=f"Unused MingCute symbol alias {sym!r} -> {asset!r} (also in scripts/mingcute-icons.json)",
                )
            )

    # Dynamic prefix families resolved via string interpolation in App/Sources:
    # - ModelProvider-\(id) in AgentView.swift
    # - Settings-\(rawValue), SettingsSidebar-\(rawValue), SettingsHeader-\(rawValue) in SettingsTab.swift
    # - Launcher-quick-action-\(preset) and Launcher-\(key) in LauncherFunctionIcon.swift
    dynamic_prefixes = ("ModelProvider-", "Settings-", "SettingsSidebar-", "SettingsHeader-", "Launcher-quick-action-", "Launcher-")

    # SearchFeatureSettingsView and ScreenshotPreviewPositionCard compose exact
    # names. Check the lookup expressions too so deleted call sites surface again.
    if 'Image("Browser-" + browser.rawValue)' in non_mc_prod:
        prod_literals.update(f"Browser-{browser}" for browser in ("chrome", "dia", "ego", "safari"))
    if r'"ScreenshotPreview\(corner)\(scheme == .dark ? "Dark" : "Light")"' in non_mc_prod:
        prod_literals.update(f"ScreenshotPreview{corner}{theme}"
                             for corner in ("TopLeft", "TopRight", "BottomLeft", "BottomRight")
                             for theme in ("Light", "Dark"))

    # Protected brand asset enforced by check-repo-rules.py (Rule E5).
    protected_assets = {"Agent"}

    asset_sets = sorted(
        p for p in xcassets.rglob("*") if p.is_dir() and p.suffix in {".imageset", ".colorset", ".dataset"}
    )
    for asset_dir in asset_sets:
        name = asset_dir.stem
        if name in protected_assets:
            continue
        rel = str(asset_dir.relative_to(root))
        matched_prefix = next((pfx for pfx in dynamic_prefixes if name.startswith(pfx)), None)
        if matched_prefix:
            suffix = name[len(matched_prefix) :]
            if suffix in prod_literals or suffix in prod_words or any(suffix in lit for lit in prod_literals):
                continue

        in_yml = re.search(r"\b" + re.escape(name) + r"\b", project_yml) is not None
        mc_syms = reverse_mc.get(name, [])
        in_prod = (name in prod_literals) or in_yml or any(k in prod_literals for k in mc_syms)
        if not in_prod:
            in_tests = (name in test_literals) or any(k in test_literals for k in mc_syms)
            label = "Test-only legacy asset set (0 prod references)" if in_tests else "Unused asset set (0 references)"
            findings.append(Finding(category="dead-assets", severity="LOW", location=rel, message=label))

    return findings


def load_app_strings_tables(root: Path) -> dict[str, str]:
    """Load AppStringsTable case-to-table mappings from App/Sources/AppLocalization.swift."""
    table_case_map = {
        "localizable": "Localizable",
        "launcher": "Launcher",
        "clipboard": "Clipboard",
        "plugins": "Plugins",
        "systemActions": "SystemActions",
        "systemSettings": "SystemSettings",
        "windowManagement": "WindowManagement",
        "snippets": "Snippets",
        "notepad": "Notepad",
        "quickActions": "QuickActions",
        "commands": "Commands",
        "onboarding": "Onboarding",
    }
    app_l10n = root / "App/Sources/AppLocalization.swift"
    if app_l10n.exists():
        src = strip_swift_comments(app_l10n.read_text(encoding="utf-8"))
        for case_name, raw_value in re.findall(r'\bcase\s+([A-Za-z0-9_]+)\s*=\s*"([^"]+)"', src):
            table_case_map[case_name] = raw_value
    return table_case_map


def check_localization(root: Path) -> list[Finding]:
    """H2: Detect orphaned keys, cross-table duplicate keys, and untranslated UI calls."""
    findings: list[Finding] = []
    zh_app_dir = root / "App/Resources/zh-Hans.lproj"
    if not zh_app_dir.exists():
        return findings

    prod_files = iter_files(
        root,
        ["App/Sources", "Packages/KulaCore/Sources", "MCPBridge/Sources", "PluginSupport"],
        {".swift", ".mjs", ".js", ".json"},
    )
    prod_concat = "\n".join(strip_swift_comments(p.read_text(encoding="utf-8", errors="ignore")) for p in prod_files)

    tables: dict[str, list[tuple[int, str]]] = {}
    en_tables: dict[str, set[str]] = {}
    en_app_dir = root / "App/Resources/en.lproj"
    if en_app_dir.exists():
        for sfile in sorted(en_app_dir.glob("*.strings")):
            en_tables[sfile.stem] = {k for k, _ in STRINGS_ENTRY.findall(sfile.read_text(encoding="utf-8"))}

    for sfile in sorted(zh_app_dir.glob("*.strings")):
        if sfile.name == "InfoPlist.strings":
            continue
        txt = sfile.read_text(encoding="utf-8")
        entries: list[tuple[int, str]] = []
        for m in STRINGS_ENTRY.finditer(txt):
            line = txt.count("\n", 0, m.start()) + 1
            key = m.group(1)
            entries.append((line, key))
            raw_k = key.replace('\\"', '"').replace("\\n", "\n")
            if (key not in prod_concat) and (raw_k not in prod_concat):
                prefix = re.split(r"%[@dlf\d$]", key)[0]
                if len(prefix) >= 4 and prefix in prod_concat:
                    continue
                findings.append(
                    Finding(
                        category="localization",
                        severity="LOW",
                        location=f"{sfile.relative_to(root)}:{line}",
                        message=f"Orphaned localization key {key!r} (0 production references)",
                    )
                )
        tables[sfile.name] = entries

    seen_tables: dict[str, list[str]] = {}
    for tname, entries in tables.items():
        for _, key in entries:
            seen_tables.setdefault(key, []).append(tname)
    dup_keys = sorted((k, sorted(set(ts))) for k, ts in seen_tables.items() if len(set(ts)) > 1)
    if dup_keys:
        sample = ", ".join(f"{k!r} ({'/'.join(ts)})" for k, ts in dup_keys[:6])
        findings.append(
            Finding(
                category="localization",
                severity="LOW",
                location="App/Resources/*.lproj/*.strings",
                message=f"{len(dup_keys)} keys duplicated across multiple .strings tables across 8 languages; e.g. {sample}",
            )
        )

    # Check static L10n / NSLocalizedString / SwiftUI CJK calls missing from en.lproj target table
    table_case_map = load_app_strings_tables(root)
    l10n_re = re.compile(r'\bL10n\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)"(?:\s*,\s*table:\s*\.([A-Za-z0-9_]+))?')
    nsloc_re = re.compile(r'NSLocalizedString\(\s*"((?:[^"\\]|\\.)*)"(?:\s*,\s*tableName:\s*"([^"]+)")?')
    swiftui_re = re.compile(
        r'\b(?:Text|Button|Label|Picker|Section|TextField|accessibilityLabel|accessibilityHint|help)\("((?:[^"\\]|\\.)*)"'
    )
    if en_tables:
        for p in iter_files(root, ["App/Sources"], {".swift"}):
            src = strip_swift_comments(p.read_text(encoding="utf-8"))
            rel = p.relative_to(root)
            for m in l10n_re.finditer(src):
                key, tcase = m.group(1), m.group(2)
                table = table_case_map.get(tcase, "Localizable") if tcase else "Localizable"
                if "\\(" not in key and key not in en_tables.get(table, set()):
                    line = src.count("\n", 0, m.start()) + 1
                    findings.append(
                        Finding(
                            category="localization",
                            severity="MEDIUM",
                            location=f"{rel}:{line}",
                            message=f"L10n key {key!r} missing from en.lproj/{table}.strings",
                        )
                    )
            for m in nsloc_re.finditer(src):
                key, table = m.group(1), m.group(2) or "Localizable"
                if "\\(" not in key and key not in en_tables.get(table, set()):
                    line = src.count("\n", 0, m.start()) + 1
                    other = [t for t, ks in en_tables.items() if key in ks]
                    hint = f" (exists in {other[0]}.strings — wrong table?)" if other else ""
                    findings.append(
                        Finding(
                            category="localization",
                            severity="MEDIUM",
                            location=f"{rel}:{line}",
                            message=f"NSLocalizedString key {key!r} missing from en.lproj/{table}.strings{hint}",
                        )
                    )
            for m in swiftui_re.finditer(src):
                key = m.group(1)
                if re.search(r"[\u4e00-\u9fff]", key) and "\\(" not in key and key not in en_tables.get("Localizable", set()):
                    line = src.count("\n", 0, m.start()) + 1
                    findings.append(
                        Finding(
                            category="localization",
                            severity="MEDIUM",
                            location=f"{rel}:{line}",
                            message=f"SwiftUI Chinese literal {key!r} missing from en.lproj/Localizable.strings",
                        )
                    )

    return findings


def check_dead_code(root: Path) -> list[Finding]:
    """H3: Detect unreferenced top-level Swift types, test-only production types, and orphaned test suites."""
    findings: list[Finding] = []
    swift_prod = [
        (p, strip_swift_comments(p.read_text(encoding="utf-8")))
        for p in iter_files(root, ["App/Sources", "Packages/KulaCore/Sources", "MCPBridge/Sources"], {".swift"})
    ]
    test_files = [
        (p, p.read_text(encoding="utf-8", errors="ignore"))
        for p in iter_files(root, ["App/Tests", "Packages/KulaCore/Tests"], {".swift", ".py"})
    ]

    word_re = re.compile(r"\b[A-Za-z_][A-Za-z0-9_]*\b")
    prod_word_counts: Counter[str] = Counter()
    for _, src in swift_prod:
        prod_word_counts.update(word_re.findall(src))
    test_word_counts: Counter[str] = Counter()
    for _, txt in test_files:
        test_word_counts.update(word_re.findall(txt))

    type_decl = re.compile(
        r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:public\s+|internal\s+|package\s+)?(?:final\s+)?"
        r"(?:struct|class|enum|actor|protocol)\s+([A-Z][A-Za-z0-9_]*)\b",
        re.M,
    )
    entry_types = {"AskyApp", "AskyMain", "AskyMCPCommand", "AskyOCR"}
    for path, src in swift_prod:
        for m in type_decl.finditer(src):
            tname = m.group(1)
            if tname.endswith("Previews") or tname in entry_types:
                continue
            prod_hits = prod_word_counts[tname]
            if prod_hits <= 1:
                test_hits = test_word_counts[tname]
                line = src.count("\n", 0, m.start()) + 1
                rel = f"{path.relative_to(root)}:{line}"
                if test_hits == 0:
                    findings.append(
                        Finding(
                            category="dead-code",
                            severity="MEDIUM",
                            location=rel,
                            message=f"Top-level type '{tname}' has 0 references in production and tests",
                        )
                    )
                else:
                    findings.append(
                        Finding(
                            category="dead-code",
                            severity="LOW",
                            location=rel,
                            message=f"Production type '{tname}' has 0 production call sites (referenced {test_hits}x in tests only)",
                        )
                    )

    # Check orphaned @main regression files in App/Tests
    non_swift_repo_files = iter_files(root, ["App/Tests", "scripts", "docs"], {".py", ".sh", ".md"})
    wiring_concat = "\n".join(p.read_text(encoding="utf-8", errors="ignore") for p in non_swift_repo_files)
    for test_swift in sorted((root / "App/Tests").glob("*Regression.swift")):
        if test_swift.name not in wiring_concat and test_swift.stem not in wiring_concat:
            findings.append(
                Finding(
                    category="dead-code",
                    severity="MEDIUM",
                    location=str(test_swift.relative_to(root)),
                    message=f"Orphaned regression suite '{test_swift.name}' is not wired into any runner, script, or doc",
                )
            )

    return findings


def check_sqlite_and_hotpaths(root: Path) -> list[Finding]:
    """H4 & H5: Detect FTS5 UNINDEXED WHERE scans, duplicate index prefixes, and View.body blocking patterns."""
    findings: list[Finding] = []
    schema_path = root / "Packages/KulaCore/Sources/LocalStore/Schema.swift"
    unindexed_cols: dict[str, set[str]] = {}
    if schema_path.exists():
        schema_txt = strip_swift_comments(schema_path.read_text(encoding="utf-8"))
        for m in re.finditer(r"CREATE\s+VIRTUAL\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)\s+USING\s+fts5\(([^)]+)\)", schema_txt, re.I):
            table, cols_raw = m.group(1), m.group(2)
            for col_spec in cols_raw.split(","):
                tokens = col_spec.strip().split()
                if len(tokens) >= 2 and tokens[1].upper() == "UNINDEXED":
                    unindexed_cols.setdefault(table, set()).add(tokens[0])

        dropped_indexes = {
            m.group(1).lower()
            for m in re.finditer(r"DROP\s+INDEX\s+(?:IF\s+EXISTS\s+)?(\w+)", schema_txt, re.I)
        }
        # Detect prefix-redundant indexes on the same table
        idx_defs: list[tuple[int, str, str, list[str]]] = []
        for m in re.finditer(
            r"CREATE\s+INDEX\s+(?:IF\s+NOT\s+EXISTS\s+)?(\w+)\s+ON\s+(\w+)\(([^)]+)\)", schema_txt, re.I
        ):
            idx_name, table, cols_str = m.group(1), m.group(2), m.group(3)
            if idx_name.lower() in dropped_indexes:
                continue
            line = schema_txt.count("\n", 0, m.start()) + 1
            norm_cols = [c.strip().split()[0].lower() for c in cols_str.split(",")]
            idx_defs.append((line, idx_name, table.lower(), norm_cols))
        for line_a, name_a, tbl_a, cols_a in idx_defs:
            for _, name_b, tbl_b, cols_b in idx_defs:
                if name_a != name_b and tbl_a == tbl_b and len(cols_a) < len(cols_b) and cols_b[: len(cols_a)] == cols_a:
                    findings.append(
                        Finding(
                            category="sqlite-perf",
                            severity="MEDIUM",
                            location=f"Packages/KulaCore/Sources/LocalStore/Schema.swift:{line_a}",
                            message=f"Redundant prefix index '{name_a}' on {tbl_a}({', '.join(cols_a)}) is covered by '{name_b}'",
                        )
                    )

    if unindexed_cols:
        for p in iter_files(root, ["Packages/KulaCore/Sources"], {".swift"}):
            src = strip_swift_comments(p.read_text(encoding="utf-8"))
            for table, cols in unindexed_cols.items():
                for m in re.finditer(rf"\b(?:UPDATE|DELETE\s+FROM)\s+{re.escape(table)}\b[^\"\n]*?\bWHERE\b([^\"\n]*)", src, re.I):
                    where_clause = m.group(1)
                    if re.match(r"^\s*rowid\b", where_clause, re.I):
                        continue
                    hit_cols = sorted(c for c in cols if re.search(rf"\b{re.escape(c)}\b", where_clause))
                    if hit_cols:
                        line = src.count("\n", 0, m.start()) + 1
                        findings.append(
                            Finding(
                                category="sqlite-perf",
                                severity="HIGH",
                                location=f"{p.relative_to(root)}:{line}",
                                message=f"FTS5 table '{table}' filtered by UNINDEXED column(s) {hit_cols}, forcing full shadow-table scan",
                            )
                        )

    # Check View.body synchronous DB / disk calls and cliff-edge cache clear
    agent_model_path = root / "App/Sources/AgentModel.swift"
    form_is_unguarded = True
    if agent_model_path.exists():
        am_src = strip_swift_comments(agent_model_path.read_text(encoding="utf-8"))
        method = re.search(r'(?ms)^    func formIsActive\b.*?^    \}', am_src)
        if method:
            body = method[0]
            has_fast_path = re.search(r'item\.text\.contains\(\s*(?:"asky-form"|AgentReplyTag\.form\.rawValue)\s*\)', body)
            form_is_unguarded = not has_fast_path or bool(re.search(r'\bstore\s*\.\s*message\s*\(', body))

    cliff_re = re.compile(r"\.removeAll\(\s*keepingCapacity\s*:\s*true\s*\)")
    for p in iter_files(root, ["App/Sources", "Packages/KulaCore/Sources"], {".swift"}):
        src = strip_swift_comments(p.read_text(encoding="utf-8"))
        rel = p.relative_to(root)
        if form_is_unguarded:
            for m in re.finditer(r"\bformIsActive\s*\(", src):
                if p.name != "AgentModel.swift":
                    line = src.count("\n", 0, m.start()) + 1
                    findings.append(
                        Finding(
                            category="hotpath-perf",
                            severity="HIGH",
                            location=f"{rel}:{line}",
                            message="formIsActive(_:) must reject non-form text early and avoid synchronous store.message(...) on @MainActor",
                        )
                    )
        for m in cliff_re.finditer(src):
            window = src[max(0, m.start() - 160) : m.start()]
            if ".count >=" in window or ".count >" in window:
                line = src.count("\n", 0, m.start()) + 1
                findings.append(
                    Finding(
                        category="hotpath-perf",
                        severity="LOW",
                        location=f"{rel}:{line}",
                        message="Cliff-edge cache eviction via removeAll(keepingCapacity: true) instead of bounded LRU",
                    )
                )

    return findings


OVERSIZED_FILE_DEFAULT_CEILING = 1500
# Ratchet ceilings for existing >1,500-line production Swift files (shrink-only; never allowed to grow).
OVERSIZED_FILE_CEILINGS: dict[str, int] = {
    'App/Sources/AgentModel.swift': 1953,
    'App/Sources/AppModel.swift': 1892,
    'App/Sources/ChatFormView.swift': 2053,
    'App/Sources/ChatLinkCard.swift': 1738,
    'App/Sources/ChatMarkdownView.swift': 3149,
    'App/Sources/ChatShareCard.swift': 1567,
    'App/Sources/ClipboardWindow.swift': 2035,
    'App/Sources/ComposerCardViews.swift': 1959,
    'App/Sources/ComposerTextEditor.swift': 1568,
    'App/Sources/ContentPreviewWindow.swift': 1733,
    'App/Sources/LauncherModel.swift': 1883,
    'App/Sources/Notepad/NotepadEditorView.swift': 2300,
    'App/Sources/SurfaceWindow.swift': 1615,
    'Packages/KulaCore/Sources/ToolService/ChatLinkService.swift': 1839,
    'Packages/KulaCore/Sources/ToolService/WebHTMLMarkdownExtractor.swift': 1573,
}


def check_subprocess_and_boundaries(root: Path) -> list[Finding]:
    """H6 & H8: Detect uncatchable NSFileHandle ObjC exception APIs, missing SIGKILL escalation, and oversized files."""
    findings: list[Finding] = []
    objc_fh_re = re.compile(r"\.(?:readDataToEndOfFile\s*\(\s*\)|availableData\b)")

    for p in iter_files(root, ["App/Sources", "Packages/KulaCore/Sources", "MCPBridge/Sources"], {".swift"}):
        raw = p.read_text(encoding="utf-8")
        src = strip_swift_comments(raw)
        rel = p.relative_to(root)
        rel_str = rel.as_posix()
        line_count = raw.count("\n") + 1
        ceiling = OVERSIZED_FILE_CEILINGS.get(rel_str, OVERSIZED_FILE_DEFAULT_CEILING)
        if line_count > ceiling:
            findings.append(
                Finding(
                    category="maintainability",
                    severity="HIGH",
                    location=rel_str,
                    message=f"Swift source file exceeded line-count ratchet ceiling ({line_count} > {ceiling} lines); split or refactor instead of growing",
                )
            )
        elif line_count > OVERSIZED_FILE_DEFAULT_CEILING:
            findings.append(
                Finding(
                    category="maintainability",
                    severity="LOW",
                    location=rel_str,
                    message=f"Oversized Swift source file ({line_count} lines > 1,500 line threshold; ratchet ceiling {ceiling})",
                )
            )
        for m in objc_fh_re.finditer(src):
            line = src.count("\n", 0, m.start()) + 1
            findings.append(
                Finding(
                    category="boundary-safety",
                    severity="HIGH",
                    location=f"{rel}:{line}",
                    message="Legacy NSFileHandle API (readDataToEndOfFile/availableData) throws uncatchable ObjC NSFileHandleOperationException on pipe EIO/EBADF; use throwing read(upToCount:)/readToEnd()",
                )
            )
        if "Process()" in src and ".terminate()" in src and "SIGKILL" not in src:
            line = src.count("\n", 0, src.find(".terminate()")) + 1
            findings.append(
                Finding(
                    category="boundary-safety",
                    severity="MEDIUM",
                    location=f"{rel}:{line}",
                    message="Subprocess timeout/cancel sends SIGTERM (.terminate()) without SIGKILL fallback escalation",
                )
            )

    # Check PublicFetchPolicy global proxy bypass vs per-URL direct route
    policy_file = root / "Packages/KulaCore/Sources/ToolService/PublicFetchPolicy.swift"
    transport_file = root / "Packages/KulaCore/Sources/ToolService/PublicFetchTransport.swift"
    if policy_file.exists() and transport_file.exists():
        pol_src = strip_swift_comments(policy_file.read_text(encoding="utf-8"))
        tr_src = strip_swift_comments(transport_file.read_text(encoding="utf-8"))
        if "if proxyState.isEnabled { return .allowed(addresses) }" in pol_src and "case .direct:" in tr_src:
            line = pol_src.count("\n", 0, pol_src.find("if proxyState.isEnabled")) + 1
            findings.append(
                Finding(
                    category="boundary-safety",
                    severity="HIGH",
                    location=f"Packages/KulaCore/Sources/ToolService/PublicFetchPolicy.swift:{line}",
                    message="Global proxyState.isEnabled skips IP range classification even when per-URL SystemProxyResolver.route(for:) resolves to .direct",
                )
            )
        if "Unmanaged.passUnretained(box)" in tr_src and "retain: nil" in tr_src:
            line = tr_src.count("\n", 0, tr_src.find("Unmanaged.passUnretained(box)")) + 1
            findings.append(
                Finding(
                    category="boundary-safety",
                    severity="HIGH",
                    location=f"Packages/KulaCore/Sources/ToolService/PublicFetchTransport.swift:{line}",
                    message="CFStreamClientContext uses Unmanaged.passUnretained(box) with retain: nil; PAC timeout causes Use-After-Free risk if CFNetwork callback fires late",
                )
            )

    return findings


CHECKS = {
    "dead-assets": check_dead_assets,
    "localization": check_localization,
    "dead-code": check_dead_code,
    "sqlite-and-hotpaths": check_sqlite_and_hotpaths,
    "subprocess-and-boundaries": check_subprocess_and_boundaries,
}


def main() -> int:
    parser = argparse.ArgumentParser(description="Audit Asky repository for dead code/assets, performance, and boundary risks.")
    parser.add_argument("--root", type=Path, default=ROOT, help="Repository root path")
    parser.add_argument(
        "--category",
        action="append",
        choices=sorted(CHECKS.keys()),
        help="Run only selected check group(s); defaults to all",
    )
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON output")
    parser.add_argument("--fail-on-high", action="store_true", help="Exit with code 1 if any HIGH findings exist")
    parser.add_argument("--strict", action="store_true", help="Exit with code 1 if any HIGH/MEDIUM findings exist")
    args = parser.parse_args()

    root = args.root.resolve()
    selected = args.category or list(CHECKS.keys())
    findings: list[Finding] = []
    for name in selected:
        findings.extend(CHECKS[name](root))

    if args.json:
        print(json.dumps([asdict(f) for f in findings], ensure_ascii=False, indent=2))
    else:
        by_sev = Counter(f.severity for f in findings)
        by_cat = Counter(f.category for f in findings)
        print(
            f"Asky Code Health Audit: {len(findings)} findings "
            f"(HIGH={by_sev['HIGH']}, MEDIUM={by_sev['MEDIUM']}, LOW={by_sev['LOW']})"
        )
        print("Categories:", ", ".join(f"{k}={v}" for k, v in sorted(by_cat.items())))
        print("-" * 80)
        sev_rank = {"HIGH": 0, "MEDIUM": 1, "LOW": 2}
        for f in sorted(findings, key=lambda x: (sev_rank.get(x.severity, 9), x.category, x.location)):
            print(f"[{f.severity:6s}] [{f.category}] {f.location}: {f.message}")

    if args.strict and any(f.severity in {"HIGH", "MEDIUM"} for f in findings):
        return 1
    if args.fail_on_high and any(f.severity == "HIGH" for f in findings):
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
