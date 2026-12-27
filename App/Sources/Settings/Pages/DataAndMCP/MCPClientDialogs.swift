import Contracts
import LocalStore
import MCPGateway
import SwiftUI
import Theme
import ToolService
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var mcpApplicationPaths: [String: String] = [:]
}

struct MCPClientApplication {
    let path: String
    let displayName: String
    let bundleIdentifier: String?

    init(url: URL) {
        path = url.path
        let name = FileManager.default.displayName(atPath: path)
        displayName = name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
        bundleIdentifier = ToolService.applicationBundleIdentifier(at: url)
    }
}

struct MCPClientDraft {
    var name = ""
    var application: MCPClientApplication?
    var connectionName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    mutating func select(_ url: URL) {
        let selection = MCPClientApplication(url: url)
        if connectionName.isEmpty || connectionName == application?.displayName {
            name = selection.displayName
        }
        application = selection
    }

    func instance(allowWrite: Bool, sources: [DataSourceID]) -> MCPInstance {
        MCPInstance(name: connectionName, enabled: true, readOnly: !allowWrite, sources: sources,
                    appPath: application?.path, bundleIdentifier: application?.bundleIdentifier)
    }
}

struct MCPClientArtwork: Equatable, Sendable {
    let path: String?
    let bundleIdentifier: String?

    func load() async -> LauncherRowPresentation? {
        // icon(forFile:) also returns generic artwork for missing paths. Try the moved app instead.
        if let path, FileManager.default.fileExists(atPath: path),
           let result = await ToolService.loadLauncherPresentation(for: .file(path: path)), result.icon != nil {
            return result
        }
        guard let bundleIdentifier else { return nil }
        return await ToolService.loadLauncherPresentation(for: .application(bundleID: bundleIdentifier))
    }
}

/// Give both sides of a connection one outline, including installed apps with a baked-in shadow.
private struct MCPConnectionTile<Content: View>: View {
    let size: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        content
            .frame(width: size, height: size)
            .background(SolidWindowPalette.cardBackground(scheme))
            .clipShape(tile)
            .overlay(tile.strokeBorder(SettingsPalette.separator(scheme), lineWidth: 1 / scale))
    }
}

struct MCPClientIcon: View {
    let name: String
    var appPath: String?
    var bundleIdentifier: String?
    @State private var image: NSImage?
    var size: CGFloat = SettingsMetrics.listIconSize
    @Environment(\.mcpApplicationPaths) private var paths

    var body: some View {
        let preset = MCPClientPreset.match(instanceName: name)
        let appName = preset == .claudeDesktop ? "Claude" : name.trimmingCharacters(in: .whitespacesAndNewlines)
        let artwork = MCPClientArtwork(
            path: appPath ?? (bundleIdentifier == nil ? paths[appName.lowercased()] : nil),
            bundleIdentifier: bundleIdentifier
        )
        let isListIcon = size == SettingsMetrics.listIconSize
        Group {
            if isListIcon {
                icon(preset, name: appName, compact: true)
            } else {
                MCPConnectionTile(size: size) {
                    icon(preset, name: appName, compact: false)
                }
            }
        }
        .frame(width: size, height: size)
        .task(id: artwork) {
            image = nil
            // The launcher cache uses 64 px bitmaps. Use the large app representation for the hero.
            if !isListIcon, let path = artwork.path, path.lowercased().hasSuffix(".app"),
               let icon = await ToolService.loadLauncherFileDetail(at: path)?.largeIcon {
                guard !Task.isCancelled else { return }
                image = icon
                return
            }
            let result = await artwork.load()
            guard !Task.isCancelled else { return }
            image = result?.icon
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func icon(_ preset: MCPClientPreset?, name: String, compact: Bool) -> some View {
        if let image {
            // Fill the tile with the inner 80% of the macOS icon canvas.
            ModelProviderIcon(image: image, size: size * 1.25)
        } else if let preset, let icon = NSImage(named: "ModelProvider-\(preset.providerAssetID)") {
            if compact {
                ModelProviderIcon(image: icon, size: size).foregroundStyle(ThemeColor.kIconSubtle)
            } else {
                ModelProviderIcon(image: icon, size: size * 0.68)
            }
        } else {
            Text(verbatim: name.prefix(1).uppercased())
                .font(.system(size: size * 0.56, weight: .semibold, design: .rounded))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(width: size, height: size)
                .background {
                    if compact {
                        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                            .fill(ThemeColor.kInteractionHover)
                    }
                }
        }
    }
}

private struct MCPConnectionHero: View {
    private static let iconSize: CGFloat = 64
    let instance: MCPInstance
    let listening: Bool
    let subtitle: String

    var body: some View {
        VStack(spacing: SettingsMetrics.sectionSpacing) {
            HStack(spacing: 16) {
                MCPConnectionTile(size: Self.iconSize) {
                    Image("AskyLauncherMark")
                        .resizable()
                        .frame(width: Self.iconSize * 0.74, height: Self.iconSize * 0.74)
                        .foregroundStyle(ThemeColor.kText)
                }
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { _ in
                        Circle()
                            .fill(listening && instance.enabled ? ThemeColor.kTextPositive : ThemeColor.kTextSubtlest)
                            .frame(width: 5, height: 5)
                    }
                }
                MCPClientIcon(name: instance.name, appPath: instance.appPath,
                              bundleIdentifier: instance.bundleIdentifier, size: Self.iconSize)
            }
            .accessibilityHidden(true)
            .padding(.top, 6)
            VStack(spacing: 10) {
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
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 12)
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
    let onConnectCustom: (MCPClientDraft, Bool) throws -> (MCPInstance, String)
    let close: () -> Void

    private enum Mode { case presets, custom }
    @State private var mode = Mode.presets
    @State var draft = MCPClientDraft()
    @FocusState private var nameFocused: Bool
    @State private var allowWrite = false
    @State private var handoff: (MCPInstance, String)?

    private var name: String { draft.connectionName }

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
            handoff = try onConnectCustom(draft, allowWrite)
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
                    // Keep the preset list as the sizing reference without mounting an inactive text field.
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 10) {
                            description(NSLocalizedString("选择外部 Agent，Asky 将自动写入对应 MCP 配置并完成连接", comment: ""))
                            presets
                        }
                        .opacity(mode == .presets ? 1 : 0)
                        .allowsHitTesting(mode == .presets)
                        .disabled(mode != .presets)
                        .accessibilityHidden(mode != .presets)

                        if mode == .custom {
                            VStack(alignment: .leading, spacing: 10) {
                                description(NSLocalizedString("为任意支持 MCP 的外部 Agent 生成独立凭据与配置", comment: ""))
                                custom
                                Spacer(minLength: 6)
                                SettingsDialogActions(
                                    primaryTitle: NSLocalizedString("创建", comment: ""),
                                    primaryDisabled: name.isEmpty || validationError != nil,
                                    primaryAction: create,
                                    cancelTitle: NSLocalizedString("取消", comment: ""),
                                    cancelAction: close
                                )
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .settingsDialogSurface(width: SettingsMetrics.dialogWidthStandard)
        .onExitCommand(perform: close)
    }

    private func description(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SettingsMetrics.rowSubtitleSize))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var presets: some View {
        SettingsDialogCard {
            ForEach(MCPClientPreset.allCases) { preset in
                let connected = isConnected(preset.displayName)
                let action = connected ? NSLocalizedString("重新连接", comment: "") : NSLocalizedString("连接", comment: "")
                if preset != MCPClientPreset.allCases.first { SettingsCardDivider() }
                HStack(spacing: SettingsMetrics.listIconSpacing) {
                    SettingsIconLabel {
                        MCPClientIcon(name: preset.displayName)
                        Text(preset.displayName).settingsRowTitle()
                    }
                    if connected {
                        SettingsStatusBadge(title: NSLocalizedString("已连接", comment: ""), tone: .positive)
                    }
                    Spacer(minLength: 0)
                    SettingsButton(action) { onConnectPreset(preset) }
                        .accessibilityLabel(action + " " + preset.displayName)
                }
                .settingsCardRow()
                .help(preset.displayConfigPath)
            }
        }
    }

    static func makeApplicationPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let files = FileManager.default
        panel.directoryURL = files.fileExists(atPath: applications.path)
            ? applications : files.urls(for: .applicationDirectory, in: .systemDomainMask).first
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle, .application, .unixExecutable]
        return panel
    }

    private func chooseApplication() {
        Self.makeApplicationPanel().beginSettingsSelection { url in
            draft.select(url)
            nameFocused = true
        }
    }

    private var custom: some View {
        SettingsDialogCard {
            SettingsCardRow {
                LabeledContent(NSLocalizedString("应用程序", comment: "")) {
                    SettingsFilePicker(
                        value: draft.application?.displayName,
                        helpText: draft.application?.path,
                        emptyButtonTitle: L10n.text("选择应用…", table: .commands) + "…",
                        changeButtonTitle: L10n.text("更换…") + "…",
                        onChoose: chooseApplication
                    ) {
                        if let app = draft.application {
                            MCPClientIcon(name: app.displayName, appPath: app.path, bundleIdentifier: app.bundleIdentifier)
                        }
                    }
                }
                .labeledContentStyle(SettingsLabelStyle())
            }
            SettingsCardDivider()
            SettingsCardRow {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsTextField(
                        NSLocalizedString("连接名称", comment: ""), text: $draft.name,
                        prompt: Text(NSLocalizedString("例如 asky-windsurf", comment: ""))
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
    @Environment(\.colorScheme) private var scheme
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

    private func snippet(_ format: Format, credential: String) -> String {
        if format == .toml {
            return MCPClientConnector.tomlConfigSnippet(bridgePath: AppModel.bridgeExecutablePath, credential: credential)
        }
        if let preset, preset != .codex {
            return MCPClientConnector.configSnippet(
                for: preset, bridgePath: AppModel.bridgeExecutablePath, credential: credential
            )
        }
        return DataAndMCPSettingsView.mcpConfigSnippet(credential: credential)
    }

    private var maskedCredential: String { "••••••••" + credential.suffix(6) }

    // Size all three formats from the longest one, including preset-specific JSON properties.
    private let lineHeight: CGFloat = 17
    private var previewHeight: CGFloat {
        let json = snippet(.json, credential: maskedCredential)
        return CGFloat(json.split(separator: "\n", omittingEmptySubsequences: false).count) * lineHeight + 24
    }

    private var codePreview: some View {
        let code = snippet(format, credential: maskedCredential)
        let styled = NSMutableAttributedString(string: code)
        MarkdownTextStyle.highlight(code, as: format == .toml ? .toml : .json, in: styled, scheme: scheme)
        let highlighted = AttributedString(styled)
        let lines = highlighted.characters.split(separator: "\n", omittingEmptySubsequences: false)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                Text(AttributedString(highlighted[line.startIndex..<line.endIndex]))
                    .fileNameLineLimit(1)
                    .frame(height: lineHeight)
            }
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(ThemeColor.kText)
        .textSelection(.disabled)
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    var body: some View {
        VStack(spacing: SettingsMetrics.contentTopSpacing) {
            MCPConnectionHero(
                instance: instance, listening: app.isMCPListening,
                subtitle: regenerated
                    ? NSLocalizedString("旧凭据已失效，请在关闭前复制新配置", comment: "")
                    : NSLocalizedString("请在关闭前复制配置，粘贴到目标应用的 MCP 设置中", comment: "")
            )
            .overlay(alignment: .topTrailing) { SettingsDialogHeader(title: "", close: close) }
            VStack(spacing: 12) {
                HStack {
                    SettingsSegmentedControl(selection: $format, options: [
                        (.json, "JSON"), (.fields, NSLocalizedString("字段", comment: "")), (.toml, "TOML")
                    ], accessibilityLabel: NSLocalizedString("配置格式", comment: ""))
                    Spacer()
                    if format != .fields {
                        let copied = copiedTarget == .snippet(format)
                        SettingsButton(
                            copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制配置", comment: ""),
                            systemImage: copied ? "checkmark" : "copy"
                        ) { copy(snippet(format, credential: credential), to: .snippet(format)) }
                    }
                }
                SettingsDialogCard {
                    if format == .fields {
                        field(.command, NSLocalizedString("命令路径", comment: ""), value: AppModel.bridgeExecutablePath)
                        SettingsCardDivider()
                        field(.environment, NSLocalizedString("环境变量", comment: ""), value: MCPClientConnector.credentialEnvKey)
                        SettingsCardDivider()
                        field(.credential, NSLocalizedString("凭据", comment: ""), value: credential)
                    } else {
                        codePreview
                    }
                }
                // Reserve the same space across tabs without stretching the three field rows.
                .frame(height: previewHeight, alignment: .top)
            }
            SettingsButton(NSLocalizedString("完成", comment: ""), isProminent: true, minimumWidth: 76, action: close)
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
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
                Text(verbatim: key == .credential ? maskedCredential : value)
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
    var availableHeight = SettingsMetrics.windowInitialSize.height

    var body: some View {
        Group {
            if let credential {
                MCPCredentialHandoffView(app: app, instance: instance, credential: credential, regenerated: true, close: close)
            } else {
                // Leave room for the dialog surface padding and a margin above and below the card.
                let limit = max(0, availableHeight - 80)
                ViewThatFits(in: .vertical) {
                    VStack(spacing: SettingsMetrics.contentTopSpacing) {
                        header
                        detailCards
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: SettingsMetrics.contentTopSpacing) {
                        header
                        AskyScrollView { detailCards }
                    }
                    .frame(idealHeight: limit, maxHeight: limit)
                }
                .frame(maxHeight: limit)
            }
        }
        .settingsDialogSurface(width: SettingsMetrics.dialogWidthStandard)
        .onExitCommand(perform: close)
    }

    private var header: some View {
        MCPConnectionHero(instance: instance, listening: app.isMCPListening, subtitle: subtitle)
            .overlay(alignment: .topTrailing) { SettingsDialogHeader(title: "", close: close) }
    }

    private var subtitle: String {
        let name = instance.name
        let shortName = name.count > 40 ? "\(name.prefix(22))…\(name.suffix(16))" : name
        return String(format: NSLocalizedString("连接本机的 %@。能用哪些内容，由你在 Asky MCP 共享列表里决定", comment: ""), shortName)
    }

    private var detailCards: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.contentTopSpacing) {
            SettingsDialogCard {
                MCPWritePermissionRow(allowWrite: $allowWrite)
                if MCPClientPreset.match(instanceName: instance.name) != nil {
                    actionRow(L10n.text("客户端配置"), button: L10n.text("重新写入配置"), action: onRewrite)
                }
                actionRow(L10n.text("访问凭据"), button: L10n.text("重新生成配置"), action: onReissue)
                actionRow(L10n.text("连接管理"), button: L10n.text("断开连接"), role: .destructive, action: onDisconnect)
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

    @ViewBuilder private func actionRow(_ title: String, button: String, role: ButtonRole? = nil,
                                        action: @escaping () -> Void) -> some View {
        SettingsCardDivider()
        SettingsCardRow {
            LabeledContent(title) {
                SettingsButton(button, role: role, action: action)
            }
            .labeledContentStyle(SettingsLabelStyle())
        }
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
            .settingsCardRow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .help(NSLocalizedString("复制", comment: ""))
    }
}
