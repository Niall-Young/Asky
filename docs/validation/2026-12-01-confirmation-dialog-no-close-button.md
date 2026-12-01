# 全局确认与提示弹窗移除右上角关闭按钮验证（2026-12-01）

## 变更范围

- [AppDialogPresenter.swift](../../App/Sources/AppDialogPresenter.swift)：从全局共享的 `AppDialogCard` 移除右上角圆形关闭按钮 `AppDialogCloseButton` 与相关关闭回调/标识，标题改为全宽左对齐展示，顶部内距调整为与左右、底部一致的 `22 pt`；覆盖层与独立面板仍保留取消按钮、`Esc` 与点击卡片外部关闭行为。设置表单类弹窗（`SettingsDialog`）保持不变。
- [ChatDeleteConfirmDialog.swift](../../App/Sources/ChatDeleteConfirmDialog.swift)：同步更新 `AppDialogCard` 调用参数，移除对话消息删除确认弹窗的右上角关闭按钮。
- [SettingsRegression.swift](../../App/Tests/SettingsRegression.swift)、[AgentReactionRegression.swift](../../App/Tests/AgentReactionRegression.swift)：更新确认弹窗回归断言，明确验证不再渲染右上角关闭按钮，同时保留弹窗顶部区域的箭头光标保护断言。
- [design-system.md](../design-system.md)：更新 `Dialog 与 Alert` 规范。

## 实际执行与结果

1. `KulaCore` 单元测试：
   - 命令：`cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
   - 结果：通过（退出码 0）。
2. Xcode 工程生成与 Debug 构建：
   - 命令：`xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData -skipPackageUpdates build`
   - 结果：通过（`BUILD SUCCEEDED`）。
3. 设置页「清空对话历史？」回归与视觉核查：
   - 命令：`python3 App/Tests/run-settings-regression.py --app-dialogs -AppleLanguages "(zh-Hans)"`
   - 结果：通过（`Settings clear-history Liquid Glass dialog regression passed in light and dark`）。
   - 核查实际截图 `build/settings-clear-history-light.png`、`build/settings-clear-history-dark.png`：亮暗模式均无右上角关闭按钮，标题左对齐且四边内距均衡，取消与红色清空按钮居中对齐。
4. 对话消息删除确认弹窗回归与视觉核查：
   - 命令：`python3 App/Tests/run-agent-reply-regression.py --delete-dialog-preview`
   - 结果：通过（退出码 0）。
   - 核查实际截图 `build/delete-dialog-dark.png`：无右上角关闭按钮，弹窗居中、箭头光标保护与 `Esc` 取消正常。
5. 启动器退出确认回归与视觉核查：
   - 命令：`python3 App/Tests/run-quit-asky-regression.py`
   - 结果：通过（退出码 0）。
   - 核查实际截图 `build/quit-asky-alert-NSAppearanceNameDarkAqua.png`：启动器内居中呈现，无右上角关闭按钮。
6. 剪贴板清空全部历史回归与视觉核查：
   - 命令：`python3 App/Tests/run-clipboard-regression.py --clear-all`
   - 结果：通过（`Clipboard Clear All: list confirmation, cancel, filtered >100 history, pinned items, assets and original files passed`）。
   - 核查实际截图 `build/clipboard-clear-all-list.png`：剪贴板面板内居中呈现，无右上角关闭按钮。
