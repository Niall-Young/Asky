#!/usr/bin/env python3
"""Check bundled language parity, format arguments and static UI localization calls."""
from collections import Counter
from pathlib import Path
import re
from swift_source_strings import unlocalized_error_literals

root = Path(__file__).resolve().parents[2]
entry = re.compile(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)";', re.M)
placeholder = re.compile(r'%(?:\d+\$)?(?:[-+ #0]*\d*(?:\.\d+)?)(?:ll|l|z)?[@diuoxXfFeEgGcs]')
def arguments(value):
    slots = []
    for index, match in enumerate(placeholder.finditer(value.replace("%%", "")), 1):
        token = match.group()
        position = re.match(r"%(\d+)\$", token)
        slots.append((int(position[1]) if position else index, re.sub(r"%\d+\$", "%", token)))
    return Counter(slots)

languages = ("en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "fr", "pt")
catalogs = {}
errors = []
# Validate the documentation-only German supplement without treating it as a full app language.
supplement = root / "App/Resources/SettingsDocumentation-de.strings"
if entry.findall(supplement.read_text()) != [("查看文档教程", "Dokumentation anzeigen")]:
    errors.append("Missing or invalid German Settings documentation label")
for language in languages:
    catalogs[language] = {}
    paths = list((root / "App/Resources" / (language + ".lproj")).glob("*.strings"))
    paths += list((root / "Packages/KulaCore/Sources/Contracts/Resources" / (language + ".lproj")).glob("*.strings"))
    for path in sorted(paths):
        pairs = entry.findall(path.read_text())
        duplicate = [key for key, count in Counter(key for key, _ in pairs).items() if count > 1]
        if duplicate:
            errors.append(f"{path.relative_to(root)}: duplicate keys {duplicate}")
        # Check displayed copy, since existing lookup keys can contain punctuation.
        for key, value in pairs:
            if re.search(r"\s[·•]\s", value):
                errors.append(f"{path.relative_to(root)}: middle-dot field separator in display text for {key!r}")
            if value.rstrip().endswith(("…", "...")):
                errors.append(f"{path.relative_to(root)}: trailing ellipsis in display text for {key!r}")
        catalogs[language][path.stem] = dict(pairs)

    labels = catalogs[language]["Localizable"]
    for table, heading, row in [
        ("Localizable", "iCloud 同步", "启用 iCloud 同步"),
        ("Localizable", "终端指令", "触发指令"),
        ("WindowManagement", "分屏指令与快捷键", "配置分屏指令与快捷键"),
    ]:
        if catalogs[language][table].get(heading) == labels.get(row):
            errors.append(f"{language}: repeated Settings heading and first row for {heading!r}")

base_tables = catalogs["zh-Hans"].keys()
for language in languages:
    if catalogs[language].keys() != base_tables:
        errors.append(f"{language}: localization tables differ from zh-Hans: {sorted(catalogs[language].keys() ^ base_tables)}")

common_tables = set.intersection(*(set(catalogs[lang].keys()) for lang in languages))
for table in sorted(common_tables):
    chinese = catalogs["zh-Hans"][table]
    for language in languages:
        if language == "zh-Hans":
            continue
        other = catalogs[language][table]
        if other.keys() != chinese.keys():
            errors.append(f"{language}/{table}: language keys differ from zh-Hans: {sorted(other.keys() ^ chinese.keys())}")
    common_keys = set.intersection(*(set(catalogs[lang][table].keys()) for lang in languages))
    for key in common_keys:
        expected = arguments(key)
        for language in languages:
            actual = arguments(catalogs[language][table][key])
            if expected != actual:
                errors.append(f"{language}/{table}: format arguments differ for {key!r}")
        for language in ("en", "ko", "es", "fr", "pt"):
            if re.search(r'[\u4e00-\u9fff]', catalogs[language][table][key]):
                errors.append(f"{language}/{table}: untranslated Chinese in {key!r}")

# Direct literals and ternary literal keys. Dynamic names are checked by native regressions.
call = re.compile(r'NSLocalizedString\((.*?)\bcomment:\s*"(?:[^"\\]|\\.)*"\s*\)', re.S)
l10n_call = re.compile(r'\bL10n\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)"(?:\s*,\s*table:\s*\.([A-Za-z0-9_]+))?')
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
literal = re.compile(r'"((?:[^"\\]|\\.)*)"')
sources = list((root / "App/Sources").rglob("*.swift"))
sources += list((root / "Packages/KulaCore/Sources").rglob("*.swift"))
sources += list((root / "MCPBridge/Sources").rglob("*.swift"))
for path in sources:
    source = re.sub(r'(?m)^\s*//.*$', '', path.read_text())
    for match in re.finditer(r'\b(?:Text|Button|Label|Picker|Section|TextField|accessibilityLabel|accessibilityHint|help)\("((?:[^"\\]|\\.)*)"', source):
        key = match.group(1)
        if re.search(r'[\u4e00-\u9fff]', key) and "\\(" not in key and key not in catalogs["en"]["Localizable"]:
            errors.append(f"{path.relative_to(root)}: missing SwiftUI key {key!r}")
    for match in re.finditer(r'CoreLocalization\.(?:text|format)\("((?:[^"\\]|\\.)*)"', source):
        if match.group(1) not in catalogs["en"]["Core"]:
            errors.append(f"{path.relative_to(root)}: missing Core key {match.group(1)!r}")
    for line, value in unlocalized_error_literals(source):
        errors.append(f"{path.relative_to(root)}:{line}: unlocalized error literal {value}")
    for match in call.finditer(source):
        arguments = match.group(1)
        table_match = re.search(r'tableName:\s*"([^"]+)"', arguments)
        table = table_match.group(1) if table_match else "Localizable"
        first = arguments.split(", tableName:")[0]
        for key in literal.findall(first):
            if "\\(" not in key and key not in catalogs["en"].get(table, {}):
                errors.append(f"{path.relative_to(root)}: missing {table} key {key!r}")
    for match in l10n_call.finditer(source):
        key, table_case = match.group(1), match.group(2)
        table = table_case_map.get(table_case, "Localizable") if table_case else "Localizable"
        if "\\(" not in key and key not in catalogs["en"].get(table, {}):
            errors.append(f"{path.relative_to(root)}: missing {table} key {key!r}")

if errors:
    raise SystemExit("\n".join(errors))
print(f"PASS: {len(sources)} Swift sources; language parity, format arguments and static localization keys")
