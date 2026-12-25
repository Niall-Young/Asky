# H12 — Screenshot, Pin, Scroll Capture & Annotations

- **Hotspot ID**: `H12-screenshot`
- **Historical Fix Commits**: `83373ab2`, `3b48e112`
- **Affected Paths**: `App/Sources/Screenshot/`, `Packages/KulaCore/Sources/ScreenshotCore/`

## 故障现象（Symptoms）
1. 截图交互式 `.screenSaver` 遮罩层在应用失活、切换 Space 或显示器变更后滞留屏上无法退出，或编辑返回后交接状态丢失。
2. 超大长图或贴图触发 Metal/CoreImage 显存峰值飙升，或 `.copyOnly` 截图意外落盘残留敏感图片文件。
3. 滤镜缓存满容后一次性 `removeAll()` 造成渲染帧率断崖抖动，或 `CADisplayLink` 强引用 `self` 引发窗口泄漏。

## 引爆根因（Root Cause & Blast Chain）
1. **高优先级浮层生命周期缺监听**：`.screenSaver` 级交互窗口未订阅 `didResignActiveNotification` 与 Space/屏幕变更通知（E30）。
2. **未界定的位图/滤镜资源预算**：未对 Metal/Beautify 与 `.buffered` pin 尺寸设硬上限，且使用悬崖式清空缓存而非单条淘汰 LRU。

## 防复发检查清单（Anti-Recurrence Checklist）
- [ ] 所有交互式 `.screenSaver` 浮层必须在应用失活、Space 或显示器变化时立即拆毁（E30），并验证编辑器返回交接路径。
- [ ] `.copyOnly` 截图绝不写盘；按需生成的拖拽临时文件强制 `0o600` 权限并在完成或取消后彻底清理。
- [ ] Metal / Beautify 尺寸上限 `16_000 px` / `64 MP`，`.buffered` 贴图底板上限 `8192 px` / `32 MP`；滤镜缓存使用有界 LRU 单条淘汰，禁止满容 `removeAll()`。
- [ ] `CADisplayLink` 始终通过弱引用代理持有目标（E30）。

## 必跑验证命令（Verification）
```sh
(cd Packages/KulaCore && swift test --filter Screenshot)
python3 App/Tests/run-launcher-window-regression.py --screenshot-annotation
```
