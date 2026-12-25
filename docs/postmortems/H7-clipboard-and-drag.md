# H7 — Clipboard Image/File Classification & Cross-App Drag/Paste

- **Hotspot ID**: `H7-clipboard-and-drag`
- **Historical Fix Commits**: `a328ee34`, `9757222c`, `649c2c3a`, `232b0110`, `93a3e891`, `3b2e3bdb`
- **Affected Paths**: `App/Sources/ClipboardWindow.swift`, `Packages/KulaCore/Sources/ToolService/ClipboardAccess.swift`

## 故障现象（Symptoms）
1. 复制图片后被剪贴板误识别为普通文件或磁盘映像（`.dmg`），或视频/文件被误归类为图片；重复复制相同图片在磁盘残留孤儿图片文件。
2. 从剪贴板列表拖动文字到飞书空输入框或终端时无内容落入，或未固定面板拖拽结束后焦点/关闭时机异常。

## 引爆根因（Root Cause & Blast Chain）
1. **UTI/Pasteboard 类型优先级错位**：未先区分文件 URL 与内存位图/截图临时文件，导致混合 pasteboard 载荷按错误类型入库并绕过重复文件清理。
2. **目标应用拒绝原生拖放**：飞书/微信等 Electron/定制输入框在空态下拒收 `NSDraggingSession`，缺少失败回退剪贴板补粘贴路径。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 先筛选 `NSPasteboard` 变更与排除应用，再读取载荷；图片/文件/视频分类互不串扰，重复图片清理磁盘冗余文件。
- [ ] 拖放到飞书/终端等拒收原生拖拽的输入框时，补粘贴回退正确生效且 Esc 取消/非输入区不污染剪贴板。
- [ ] 固定（pinned）面板拖拽时维持面板可见且焦点正常归还。

## 必跑验证命令（Verification）
```sh
python3 App/Tests/run-clipboard-regression.py --chat-images --files
python3 App/Tests/run-clipboard-regression.py --drag-paste-target --list-drag --pinned-drag
```
