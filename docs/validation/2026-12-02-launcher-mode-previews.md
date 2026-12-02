# 启动器窗口模式预览图验证

「设置 › 通用 › 窗口模式」的 138 × 84 pt 卡片使用按窗口模式与当前外观选择的 JPEG。四张 JPEG 均为 552 × 336 像素。简洁模式以浅色版为基准，展开模式以深色版为基准。使用 ImageGen 生成另一主题的玻璃材质，保留基准版壁纸，并用基准文字的像素轮廓对齐提示文字、放大镜和六行列表标题。浅色主题的选中和悬停描边外移 3 pt，让深色描边与图片边缘之间露出页面底色。

## 文件

修改了 `App/Sources/SettingsView.swift` 中的 `LauncherWindowModeCard`，新增本验证记录。下列目录均位于 `App/Assets.xcassets/`，各新增一个 `Contents.json` 和表中所列 JPEG。

| 目录 | JPEG | 像素 | 字节 |
| --- | --- | --- | ---: |
| LauncherModeCompactLight.imageset | compact-light.jpg | 552 × 336 | 34,528 |
| LauncherModeCompactDark.imageset | compact-dark.jpg | 552 × 336 | 35,998 |
| LauncherModeExpandedLight.imageset | expanded-light.jpg | 552 × 336 | 34,401 |
| LauncherModeExpandedDark.imageset | expanded-dark.jpg | 552 × 336 | 34,512 |

## 检查

以下命令从仓库根目录执行。

| 命令 | 结果 |
| --- | --- |
| `xcodegen generate` | 通过 |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build` | 通过 |
| `(cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test)` | 通过，共 528 个测试 |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --window-mode` | 通过。验证偏好默认值、旧偏好解码、持久化与两种外观下的设置布局 |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-launcher-window-regression.py --window-mode` | 失败。启动器展开时触发 `Missing MingCute icon: arrow.left.to.line`，子进程收到 SIGTRAP。工作区已有的 `LauncherFunctionIcon.swift` 改动引用了这一未注册图标 |
| `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun assetutil --info build/DerivedData/Build/Products/Debug/Asky.app/Contents/Resources/Assets.car` | 编译后的资源目录含四个具名 JPEG，均为 552 × 336 像素 |
| `sips -g pixelWidth -g pixelHeight App/Assets.xcassets/LauncherMode*.imageset/*.jpg` 和 `stat -f '%z %N' App/Assets.xcassets/LauncherMode*.imageset/*.jpg` | 尺寸与字节数见上表 |
| `git diff --check -- App/Sources/SettingsView.swift` | 通过 |

共享 Debug 产物在一次重复运行设置回归及截图工具期间被重新构建，Swift 编译器报告输入对象文件发生变化。最终复查使用同一批 Debug 产物的临时副本，命令如下。

```sh
ASKY_DERIVED_DATA=/tmp/asky-mode-cecc539a/DerivedData DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 App/Tests/run-settings-regression.py --window-mode
ASKY_DERIVED_DATA=/tmp/asky-mode-cecc539a/DerivedData PYTHONPATH=App/Tests DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer python3 /tmp/asky-mode-cecc539a/run.py
```

## 明暗配对复核

用最终 Debug 应用的 Assets.car 更新原生窗口截图工具与设置回归包后，分别执行了 `/tmp/asky-mode-cecc539a/Snapshots.app/Contents/MacOS/SettingsRegression` 和 `build/SettingsRegression.app/Contents/MacOS/SettingsRegression --window-mode`，两者均通过。检查了浅色和深色各自选择简洁、展开时的四张窗口截图。

`python3 /tmp/asky-mode-cecc539a/check-type.py` 对最终 JPEG 的文字区域提取高频亮度并反转明暗极性，以各区域峰值的 40% 测量可见像素边界。简洁模式的提示文字和放大镜四边相符。展开模式六个列表标题中五个的四边相符，剩余一个偏差 1 个资源像素（0.25 pt）。
