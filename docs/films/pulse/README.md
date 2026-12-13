# Asky · Pulse

33⅓ 秒中文产品短片，包含 Asky 搜索、剪贴板和 AI 的界面动效。演示中的音乐节、海报、文件和对话均为虚构。界面依据应用截图与布局重绘。图标来自仓库的 `docs/assets/icon.png` 和 `App/Branding/AskyNative.icon/Assets/Mark.svg`。

画面以 60 fps 渲染。每拍正好 25 帧，对应 144 BPM。配乐和音效由代码合成，没有使用参考片的音视频素材。

## 在 Mac 上渲染

需要 Apple Clang、Node.js 24 或更新版本、npm、带 NumPy 的 Python 3、FFmpeg（含 libx264）和 ffprobe。字体使用本机苹方与 SF Pro Display。首次运行会将 `@napi-rs/canvas@0.1.80` 安装到 `build/pulse`。请为渲染缓存和影片预留约 2 GB。

在仓库根目录运行以下命令。默认输出至 `build/pulse/out`。可在命令末尾指定其他输出目录，重渲染会覆盖其中同名的 MP4、WAV 和 JPG 文件。

```sh
bash docs/films/pulse/render.sh
```

| 文件 | 用途 |
| --- | --- |
| `pulse.mjs` | 按节拍编排镜头、文字与界面 |
| `beat.py` | 合成 808、鼓组、主旋律与转场音效 |
| `chrome.cpp` | 计算三维曲面、遮挡与环境反射 |
| `render.sh` | 渲染、编码并检查完整解码和音视频参数 |

---

## English

A 33⅓-second Chinese-language film featuring search, clipboard history and AI in Asky. The interface was reconstructed from product screenshots and layout measurements. The music festival, posters, files and chat are fictional. Brand assets come from `docs/assets/icon.png` and `App/Branding/AskyNative.icon/Assets/Mark.svg`.

At 60 fps, each beat spans 25 frames for a tempo of 144 BPM. The score and effects are synthesized in code. The film contains no audio or footage from the references.

### Rendering on macOS

Install Apple Clang, Node.js 24 or later, npm, Python 3 with NumPy, FFmpeg with libx264, ffprobe, PingFang and SF Pro Display. The first run installs `@napi-rs/canvas@0.1.80` in `build/pulse`. Allow about 2 GB for cached geometry renders and exports.

Run the command below at the repository root. The default output is `build/pulse/out`. An optional directory argument overrides the destination. Rendering again overwrites matching MP4, WAV and JPG files.

```sh
bash docs/films/pulse/render.sh
```

| File | Purpose |
| --- | --- |
| `pulse.mjs` | Beat-based timeline, typography and interface animation |
| `beat.py` | 808 bass, drums, lead and transition sound synthesis |
| `chrome.cpp` | 3D surface geometry, occlusion and studio reflections |
| `render.sh` | Rendering, encoding, full decode and stream checks |
