# H1 — Quick Actions Selection, Focus Retention & Non-Activating Glass

- **Hotspot ID**: `H1-quick-actions`
- **Historical Fix Commits**: `d268a75f`, `f63085ac`, `5defbd84`, `043ed131`, `eed336c0`, `e8d222eb`, `7d876329`, `d16245b4`
- **Affected Paths**: `App/Sources/QuickActions/`, `Packages/KulaCore/Sources/ToolService/SelectionCopyTarget.swift`, `Packages/KulaCore/Sources/ToolService/ClipboardPasteTarget.swift`

## 故障现象（Symptoms）
1. 微信、飞书及网页编辑器中呼出快速操作时，读取不到选中文本或误判选区丢失。
2. 预览结果按回车置入目标输入框时，丢失微信/飞书输入焦点，或把回车重复穿透给目标应用导致消息被意外发出。
3. 非激活（non-activating）快速操作浮层在液态玻璃下显示失焦灰白材质。

## 引爆根因（Root Cause & Blast Chain）
1. **事件钩子自激循环**：`CGEvent.tapCreateForPid` 未过滤 `ClipboardPasteTarget.syntheticEventUserData`，合成的 `⌘V` 按键重新触发 tap 导致置入错乱。
2. **Return keyUp 透传**：只拦截 `keyDown` 未消费 repeat 与 `keyUp`，微信/飞书收到抬起事件或未保持原输入焦点。
3. **非激活窗口材质同步缺失**：非 key 面板未同步 `matchesActiveAppearance` / `.matchesActiveGlassAppearance`，导致 Liquid Glass 退化为失焦态。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 非激活浮层保持 `matchesActiveAppearance` 与 `.matchesActiveGlassAppearance` 同步，且配齐 `.windowSurfaceBackground(in:)`（E26）。
- [ ] 所有 `CGEvent.tapCreateForPid` 回调必须忽略 `ClipboardPasteTarget.syntheticEventUserData`（由 `scripts/review-diff.py` DIFF-GUARD 机械拦截）。
- [ ] Return 置入消费 repeat 与 `keyUp`，验证微信/飞书选区与焦点不丢失、不误触发送。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter ClipboardPasteTargetTests)
python3 App/Tests/run-launcher-window-regression.py --quick-actions
```
