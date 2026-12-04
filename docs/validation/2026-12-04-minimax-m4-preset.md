# MiniMax M4 模型预设更新验证

日期：2026-12-04。

## 变更

1. **MiniMax 预设模型列表**：在 `App/Sources/ModelProviderPreset.swift` 中将 MiniMax（`https://api.minimax.cn/v1`）的模型列表更新为 `["MiniMax-M4", "MiniMax-M3.1-Flash", "MiniMax-M3"]`，默认选中 `MiniMax-M4`，同时保留 `MiniMax-M3.1-Flash` 与 `MiniMax-M3` 以兼容已有配置。
2. **协议与参数核对**：对照 MiniMax 官方 OpenAI 兼容文档，`MiniMax-M4` 通过 `/v1/chat/completions` 支持标准 `max_tokens`、工具调用与 `reasoning_content` 流式返回；`NativeModelClient` 与 `ModelCapabilityCheck` 不向 MiniMax 端点发送禁用思考参数或 OpenAI 专属参数，无需额外请求参数改动。
3. **回归测试**：在 `App/Tests/ModelProviderRegression.swift` 中更新 MiniMax 预设列表与默认模型断言，并补充 `MiniMax-M3.1-Flash` 历史配置保留断言。

## 实际检查

通过：

1. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -parse-as-library -swift-version 6 App/Sources/ModelProviderPreset.swift App/Tests/ModelProviderRegression.swift -o build/model-provider-regression && build/model-provider-regression`：通过，输出 `Provider presets, legacy preservation, custom draft restoration and credential boundaries passed`。
2. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/KulaCore`：通过（522 项 Swift Testing 测试与 12 项 XCTest 测试全部通过）。
3. `xcodegen generate` 与 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project Asky.xcodeproj -scheme Asky -configuration Debug -derivedDataPath build/ModelPresetDerivedData -skipPackageUpdates build`：构建成功（`BUILD SUCCEEDED`）。

未验证：未使用 MiniMax 真实付费 API Key 发起线上请求，不宣称线上账号权限与端到端响应已验收；未打包替换 `/Applications/Asky.app`。

## 文档与 Git

- `AGENTS.md` 无变化：沿用既有 App、KulaCore 与测试边界。
- `README.md` 无变化：未列举具体服务商模型版本号，构建与测试命令未变。
