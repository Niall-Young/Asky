# 设置页保留时间与清空按钮单行排布

将设置 › 剪贴板中的「历史保留时间」选择器与「清空未固定的剪贴板历史」按钮，以及设置 › 智能体 › 数据控制中的「保留时间」选择器与「清空对话历史」按钮合并到同一行，移除原两行之间的分隔线，并保留禁用条件、清理中指示器与错误提示。

实际执行并通过：

- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`
- `xcodegen generate`
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/DerivedData build`
- `python3 App/Tests/run-settings-regression.py --conversation-retention`
- `build/SettingsRegression.app/Contents/MacOS/SettingsRegression --conversation-retention -AppleLanguages '(zh-Hans)'`

视觉核查了新生成的 `build/settings-conversation-history-light.png` 与 `build/settings-conversation-history-dark.png`，确认「保留时间」、选择框与「清空对话历史」在同一行且无多余分隔线。
