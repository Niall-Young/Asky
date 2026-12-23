import Contracts
import LocalStore
import MCPGateway
import SwiftUI
import Theme
import ToolService

struct MCPClientIcon: View {
    let preset: MCPClientPreset?

    var body: some View {
        if let preset, let icon = NSImage(named: "ModelProvider-\(preset.providerAssetID)") {
            ModelProviderIcon(image: icon, size: SettingsMetrics.listIconSize)
                .foregroundStyle(ThemeColor.kIconSubtle)
        } else {
            SettingsListGlyph(symbol: "link")
        }
    }
}

private struct MCPConnectionHero: View {
    let instance: MCPInstance
    let listening: Bool
    let subtitle: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: 11, style: .continuous)
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
                    .clipShape(tile)
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(listening && instance.enabled ? ThemeColor.kTextPositive : ThemeColor.kTextSubtlest)
                            .frame(width: 5, height: 5)
                    }
                }
                Group {
                    if let preset = MCPClientPreset.match(instanceName: instance.name),
                       let image = NSImage(named: "ModelProvider-\(preset.providerAssetID)") {
                        ModelProviderIcon(image: image, size: 26)
                    } else {
                        Image(mingCute: "link", size: 24)
                    }
                }
                .foregroundStyle(ThemeColor.kIconSubtle)
                .frame(width: 44, height: 44)
                .background(SolidWindowPalette.cardBackground(scheme), in: tile)
                .overlay(tile.strokeBorder(SettingsPalette.separator(scheme), lineWidth: 1 / scale))
            }
            .accessibilityHidden(true)
            .padding(.bottom, 6)
            Text(instance.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(subtitle)
                .font(.system(size: SettingsMetrics.rowSubtitleSize))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct MCPWritePermissionRow: View {
    @Binding var allowWrite: Bool

    var body: some View {
        SettingsCardRow {
            Toggle(isOn: $allowWrite) {
                SettingsRowLabel(
                    title: NSLocalizedString("允许写操作", comment: ""),
                    subtitle: NSLocalizedString("关闭时仅可读取；开启后每次写入都会先请你确认", comment: "")
                )
            }
            .toggleStyle(.settingsSwitch)
        }
    }
}

struct MCPConnectClientDialog: View {
    let app: AppModel
    let connectedNames: Set<String>
    let onConnectPreset: (MCPClientPreset) -> Void
    let onConnectCustom: (String, Bool) throws -> (MCPInstance, String)
    let close: () -> Void

    private enum Mode { case presets, custom }
    @State private var mode = Mode.presets
    @State private var customName = ""
    @FocusState private var nameFocused: Bool
    @State private var allowWrite = false
    @State private var handoff: (MCPInstance, String)?

    private var name: String { customName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func isConnected(_ name: String) -> Bool {
        connectedNames.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private var validationError: String? {
        if MCPClientPreset.match(instanceName: name) != nil {
            return NSLocalizedString("该应用已支持一键连接，请切换到“常用应用”直接配置", comment: "")
        }
        if !name.isEmpty && isConnected(name) {
            return NSLocalizedString("已存在同名应用，请使用其他名称", comment: "")
        }
        return nil
    }

    private func create() {
        guard handoff == nil, !name.isEmpty, validationError == nil else { return }
        do {
            handoff = try onConnectCustom(name, allowWrite)
        } catch {
            app.settingsToast.showError(error.localizedDescription)
        }
    }

    var body: some View {
        Group {
            if let (instance, credential) = handoff {
                MCPCredentialHandoffView(app: app, instance: instance, credential: credential, close: close)
            } else {
                VStack(alignment: .leading, spacing: SettingsMetrics.contentTopSpacing) {
                    SettingsDialogHeader(title: NSLocalizedString("连接应用", comment: ""), close: close)
                    SettingsSegmentedControl(selection: $mode, options: [
                        (.presets, NSLocalizedString("常用应用", comment: "")),
                        (.custom, NSLocalizedString("自定义应用", comment: ""))
                    ], accessibilityLabel: NSLocalizedString("连接应用", comment: ""))
                    VStack(alignment: .leading, spacing: 10) {
                        Text(mode == .presets
                            ? NSLocalizedString("选择外部 Agent，Asky 将自动写入对应 MCP 配置并完成连接", comment: "")
                            : NSLocalizedString("为任意支持 MCP 的外部 Agent 生成独立凭据与配置", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize(horizontal: false, vertical: true)
                        if mode == .presets {
                            presets
                        } else {
                            custom
                        }
                    }
                    if mode == .custom {
                        SettingsDialogActions(
                            primaryTitle: NSLocalizedString("创建并获取配置", comment: ""),
                            primaryDisabled: name.isEmpty || validationError != nil,
                            primaryAction: create,
                            cancelTitle: NSLocalizedString("取消", comment: ""),
                            cancelAction: close
                        )
                    }
                }
            }
        }
        .settingsDialogSurface(width: SettingsMetrics.dialogWidthStandard)
        .onExitCommand(perform: close)
    }

    private var presets: some View {
        SettingsDialogCard {
            ForEach(MCPClientPreset.allCases) { preset in
                let connected = isConnected(preset.displayName)
                let action = connected ? NSLocalizedString("重新连接", comment: "") : NSLocalizedString("连接", comment: "")
                if preset != MCPClientPreset.allCases.first { SettingsCardDivider() }
                HStack(spacing: SettingsMetrics.listIconSpacing) {
                    MCPClientIcon(preset: preset)
                    Text(preset.displayName)
                    if connected {
                        SettingsStatusBadge(title: NSLocalizedString("已连接", comment: ""), tone: .positive)
                    }
                    Spacer(minLength: 0)
                    SettingsButton(action) { onConnectPreset(preset) }
                        .accessibilityLabel(action + " " + preset.displayName)
                }
                .settingsCardRow(compact: true)
                .help(preset.displayConfigPath)
            }
        }
    }

    private var custom: some View {
        SettingsDialogCard {
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsTextField(
                        NSLocalizedString("应用名称", comment: ""), text: $customName,
                        prompt: Text(NSLocalizedString("例如 Windsurf、Cherry Studio、Raycast", comment: ""))
                            .font(.system(size: SettingsMetrics.rowSubtitleSize))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                    )
                    .focused($nameFocused)
                    .task { nameFocused = true }
                    .onSubmit(create)
                    if let validationError {
                        Text(validationError)
                            .font(.system(size: SettingsMetrics.errorTextSize))
                            .foregroundStyle(ThemeColor.kTextNegative)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            SettingsCardDivider()
            MCPWritePermissionRow(allowWrite: $allowWrite)
        }
    }
}

private struct MCPCredentialHandoffView: View {
    let app: AppModel
    let instance: MCPInstance
    let credential: String
    let regenerated: Bool
    let close: () -> Void

    private enum Format { case json, fields, toml }
    private enum FieldKey { case command, environment, credential }
    private enum CopyTarget: Equatable { case snippet(Format), field(FieldKey) }

    private let preset: MCPClientPreset?
    @Environment(\.displayScale) private var displayScale
    @State private var format: Format
    @State private var copiedTarget: CopyTarget?
    @State private var copyID: UUID?

    init(app: AppModel, instance: MCPInstance, credential: String, regenerated: Bool = false, close: @escaping () -> Void) {
        self.app = app
        self.instance = instance
        self.credential = credential
        self.regenerated = regenerated
        self.close = close
        let preset = MCPClientPreset.match(instanceName: instance.name)
        self.preset = preset
        _format = State(initialValue: preset == .codex ? .toml : .json)
    }

    private var snippet: String {
        switch format {
        case .json:
            if let preset, preset != .codex {
                return MCPClientConnector.configSnippet(
                    for: preset, bridgePath: AppModel.bridgeExecutablePath, credential: credential
                )
            }
            return DataAndMCPSettingsView.mcpConfigSnippet(credential: credential)
        case .toml:
            return MCPClientConnector.tomlConfigSnippet(bridgePath: AppModel.bridgeExecutablePath, credential: credential)
        case .fields:
            return ""
        }
    }

    // Match three standard Settings rows and two physical-pixel dividers.
    private var previewHeight: CGFloat {
        3 * (SettingsMetrics.rowMinHeight + 2 * SettingsMetrics.rowVerticalPadding) + 2 / displayScale
    }

    var body: some View {
        VStack(spacing: SettingsMetrics.contentTopSpacing) {
            MCPConnectionHero(
                instance: instance, listening: app.isMCPListening,
                subtitle: regenerated
                    ? NSLocalizedString("旧凭据已失效。新凭据仅在本次显示", comment: "")
                    : NSLocalizedString("凭据仅在本次显示，复制到目标 Agent 的 MCP 配置即可完成连接", comment: "")
            )
            .overlay(alignment: .topTrailing) { SettingsDialogHeader(title: "", close: close) }
            SettingsSegmentedControl(selection: $format, options: [
                (.json, "JSON"), (.fields, NSLocalizedString("字段", comment: "")), (.toml, "TOML")
            ], accessibilityLabel: NSLocalizedString("配置格式", comment: ""))
            SettingsDialogCard {
                if format == .fields {
                    field(.command, NSLocalizedString("命令路径", comment: ""), value: AppModel.bridgeExecutablePath)
                    SettingsCardDivider()
                    field(.environment, NSLocalizedString("环境变量", comment: ""), value: MCPClientConnector.credentialEnvKey)
                    SettingsCardDivider()
                    field(.credential, NSLocalizedString("凭据", comment: ""), value: credential)
                } else {
                    AskyScrollView {
                        Text(verbatim: snippet)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(ThemeColor.kText)
                            .textSelection(.disabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .frame(height: previewHeight)
                    .id(format)
                }
            }
            HStack {
                if format != .fields {
                    let copied = copiedTarget == .snippet(format)
                    SettingsButton(
                        copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制配置", comment: ""),
                        systemImage: copied ? "checkmark" : "copy"
                    ) { copy(snippet, to: .snippet(format)) }
                }
                Spacer()
                SettingsButton(NSLocalizedString("完成", comment: ""), isProminent: true, minimumWidth: 76, action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .task(id: copyID) {
            guard copyID != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copiedTarget = nil }
        }
    }

    private func field(_ key: FieldKey, _ title: String, value: String) -> some View {
        let target = CopyTarget.field(key)
        return SettingsCardRow {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Text(title).fixedSize()
                Text(verbatim: key == .credential ? "••••••••" + value.suffix(6) : value)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                SettingsIconButton(systemImage: copiedTarget == target ? "checkmark" : "copy") {
                    copy(value, to: target)
                }
                .accessibilityLabel(NSLocalizedString("复制", comment: "") + " " + title)
                .help(NSLocalizedString("复制", comment: ""))
                .settingsTrailingIcon()
            }
        }
    }

    private func copy(_ value: String, to target: CopyTarget) {
        let success: Bool
        switch target {
        case .snippet, .field(.credential):
            success = ClipboardAccess.copyConcealed(value)
        case .field(.command), .field(.environment):
            success = ClipboardAccess.copyText(value)
        }
        guard success else {
            copiedTarget = nil
            app.settingsToast.showError(NSLocalizedString("复制失败，请重试", comment: ""))
            return
        }
        copiedTarget = target
        copyID = app.settingsToast.showSuccess(NSLocalizedString("已复制", comment: ""))
    }
}

struct MCPConnectedAppDetailDialog: View {
    let app: AppModel
    let instance: MCPInstance
    let capabilities: Set<DataSourceID>
    let credential: String?
    @Binding var allowWrite: Bool
    let onRewrite: () -> Void
    let onReissue: () -> Void
    let onDisconnect: () -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if let credential {
                MCPCredentialHandoffView(app: app, instance: instance, credential: credential, regenerated: true, close: close)
            } else {
                VStack(spacing: SettingsMetrics.contentTopSpacing) {
                    MCPConnectionHero(instance: instance, listening: app.isMCPListening, subtitle: subtitle)
                        .overlay(alignment: .topTrailing) { SettingsDialogHeader(title: "", close: close) }
                    SettingsDialogCard {
                        MCPWritePermissionRow(allowWrite: $allowWrite)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            configActions
                            disconnectButton
                        }
                        VStack(spacing: 8) {
                            HStack(spacing: 8) { configActions }
                            disconnectButton
                        }
                    }
                    let prompts = examples
                    if !prompts.isEmpty {
                        VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                            Text(NSLocalizedString("试试这样用", comment: ""))
                                .font(.system(size: SettingsMetrics.rowSubtitleSize, weight: .medium))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .padding(.leading, SettingsMetrics.rowHorizontalPadding)
                            SettingsDialogCard {
                                ForEach(Array(prompts.enumerated()), id: \.offset) { index, prompt in
                                    if index > 0 { SettingsCardDivider() }
                                    MCPExampleRow(prompt: prompt, toast: app.settingsToast)
                                }
                            }
                        }
                    }
                }
            }
        }
        .settingsDialogSurface(width: SettingsMetrics.dialogWidthStandard)
        .onExitCommand(perform: close)
    }

    private var subtitle: String {
        let name = instance.name
        let shortName = name.count > 40 ? "\(name.prefix(22))…\(name.suffix(16))" : name
        return String(format: NSLocalizedString("连接本机的 %@。能用哪些内容，由你在 Asky MCP 共享列表里决定", comment: ""), shortName)
    }

    @ViewBuilder private var configActions: some View {
        if MCPClientPreset.match(instanceName: instance.name) != nil {
            SettingsButton(NSLocalizedString("重新写入配置", comment: ""), action: onRewrite)
        }
        SettingsButton(NSLocalizedString("重新生成配置", comment: ""), action: onReissue)
    }

    private var disconnectButton: some View {
        SettingsButton(NSLocalizedString("断开连接", comment: ""), role: .destructive, action: onDisconnect)
    }

    private var examples: [String] {
        let prompts: [(DataSourceID, String)] = [
            (.notepad, NSLocalizedString("在 Asky 记事本里找一下会议安排", comment: "")),
            (.snippets, NSLocalizedString("在 Asky 文本片段里找一下邮件签名", comment: "")),
            (.quicklinks, NSLocalizedString("列出我在 Asky 保存的快速链接", comment: "")),
            (.calendar, NSLocalizedString("查看我今天下午的日程", comment: "")),
            (.reminders, NSLocalizedString("列出今天到期的提醒事项", comment: "")),
            (.clipboard, NSLocalizedString("在剪贴板历史里找一下最近复制的链接", comment: "")),
            (.web, NSLocalizedString("搜索本周末的本地展览", comment: "")),
            (.notes, NSLocalizedString("在备忘录里找一下旅行清单", comment: "")),
            (.systemActions, NSLocalizedString("列出可用的 Mac 系统动作", comment: ""))
        ]
        return prompts.filter { capabilities.contains($0.0) }.prefix(3).map(\.1)
    }
}

private struct MCPExampleRow: View {
    let prompt: String
    let toast: SettingsToastModel
    @State private var hovered = false

    var body: some View {
        Button {
            if ClipboardAccess.copyText(prompt) {
                toast.showSuccess(NSLocalizedString("已复制示例提示词", comment: ""))
            } else {
                toast.showError(NSLocalizedString("复制失败，请重试", comment: ""))
            }
        } label: {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                Text(String(format: NSLocalizedString("“%@”", comment: ""), prompt))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                SettingsListGlyph(symbol: "copy")
            }
            .settingsCardRow(compact: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .background(ThemeColor.kInteractionHover.opacity(hovered ? 1 : 0))
        .onHover { hovered = $0 }
        .help(NSLocalizedString("复制", comment: ""))
    }
}
