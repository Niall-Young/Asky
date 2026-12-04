# 空 asky-form 标签过滤与提示词约束验证

日期：2026-12-04。针对模型在无需表单的回复末尾误输出空 `<asky-form>\n</asky-form>`（或空 ```` ```asky-form\n``` ````）并暴露给用户的问题，完成如下改动：

## 改动摘要
- `Packages/KulaCore/Sources/Contracts/AgentMessageSplit.swift`：新增 `strippingEmptyFormTags(_:)` 并在 `split(_:)` 与 `strippingMarkers(_:)` 中调用，在落库与分条前剥离非代码块内的空 `<asky-form>...</asky-form>`、`<asky-form/>`、`</asky-form>` 及空 ```` ```asky-form ```` 围栏，避免残留协议文本写入历史对话。
- `App/Sources/ChatForm.swift`：在 `ChatFormParser.parse(_:streaming:)` 中兼容清理历史消息与流式过程中的空 `<asky-form>` 标签与空表单围栏，并在 `<asky-form>` 包裹合法字段 JSON 时正常渲染表单；普通代码块中的示例保持原样。
- `Packages/KulaCore/Sources/AgentHost/NativeAgentPrompt.swift`：明确约束不使用 `<asky-form>` XML 标签，且不需要表单时不输出空表单或空标签。
- `Packages/KulaCore/Tests/ContractsTests/AgentMessageSplitTests.swift` 与 `App/Tests/ChatFormParserRegression.swift`：补充空标签剥离、流式不闪现、XML 合法表单解析及代码块保留用例。

## 验证记录
- `cd Packages/KulaCore && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`：通过（91 tests in 16 suites + 9 XCTest，0 failures）。
- `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc App/Sources/ChatForm.swift App/Tests/ChatFormParserRegression.swift -o <scratch>/chat-form-parser-regression && <scratch>/chat-form-parser-regression`：通过。
- `xcodegen generate && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug build CODE_SIGNING_ALLOWED=NO`：`** BUILD SUCCEEDED **`。
