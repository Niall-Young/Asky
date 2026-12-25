# H10 — 8-Language Localization Parity & Command Icon Rules

- **Hotspot ID**: `H10-localization-and-icons`
- **Historical Fix Commits**: `332a4b86`, `36a16f16`, `16e60ff9`, `756f636c`, `31cf57fd`, `330bbea8`
- **Affected Paths**: `App/Resources/*.lproj/*.strings`, `Packages/KulaCore/Sources/Contracts/Resources/*.lproj/*.strings`, `App/Assets.xcassets/LauncherCommands/`, `App/Sources/LauncherFunctionIcon.swift`, `App/Sources/MingCute.swift`, `scripts/mingcute-icons.json`

## 故障现象（Symptoms）
1. 新增功能表或文案仅写入简体中文或英文表，导致其他 7 种内置语言缺失翻译、格式占位符不匹配，或在中文系统文案末尾带出句号 `。`。
2. 插件指令或系统功能图标混用 SF Symbols (`Image(systemName:)`)、缺少 `MingCute.swift` / `scripts/mingcute-icons.json` 映射，或纯色底块饱和度/内部尺寸与内置指令不一致。
3. 新增分表（如 `Notepad.strings` / `Onboarding.strings`）未同步加入审计工具表映射，引发批量误报或漏报。

## 引爆根因（Root Cause & Blast Chain）
1. **分表与多语种人工同步遗漏**：8 语种 `.strings` 目录与 `AppStringsTable` / `check-code-health.py` / `check-localization.py` 表映射未保持单一真源对齐。
2. **图标资源绕过导入脚本**：手写 SF Symbol 名称而未通过 `scripts/import-mingcute-icons.py` 登记到 manifest 与 Asset Catalog。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 全部 8 种语言（`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `es`, `fr`, `pt`）键集合与格式占位符 100% 对齐，中文系统文案禁止末尾 `。`（E2、E8、E12、`RATCHET-L10N`）。
- [ ] 新增 `AppStringsTable` 分表时同步更新 `App/Tests/check-localization.py`、`scripts/review-diff.py` 与 `scripts/check-code-health.py` 的表映射。
- [ ] 启动器与插件图标严格使用 `LauncherFunctionIcon` 或通过 `scripts/import-mingcute-icons.py` 注册的 MingCute 资产，不直接使用 `Image(systemName:)`（E5）。

## 必跑验证命令（Verification）
```sh
python3 scripts/check-repo-rules.py
python3 scripts/check-code-health.py --category localization --strict
python3 App/Tests/check-localization.py
```
