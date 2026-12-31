#if DEBUG
import SwiftUI
import ToolService

struct DSDialogGallery: View {
    enum Scene: String, CaseIterable {
        case confirm = "Confirm", delete = "Delete", permission = "Permissions"
        case form = "Form", input = "Input", multiple = "Multiple Actions"

        var variants: [String] {
            switch self {
            case .confirm: ["Approval queue", "Quit", "Download error"]
            case .delete: ["Provider", "Clear history", "Message", "Long list"]
            case .permission: ["Accessibility", "Denied", "Restricted", "Drag", "Retry", "Restart"]
            case .form: ["Translate", "Add Plugin"]
            case .input: ["URL", "Password"]
            case .multiple: ["Command link", "Tool approval"]
            }
        }
    }

    let appearance: DSStorybook.Appearance
    var exporting = false
    @State var scene: Scene = .confirm
    @State private var active = ColorScheme.light

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            DSSegmentedControl(selection: $scene, options: Scene.allCases.map { ($0, $0.rawValue) })
                .padding(.horizontal, DSSpacing.xl).padding(.vertical, DSSpacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading).background(DSColor.Background.grouped)
            if exporting {
                panes
            } else {
                GeometryReader { area in
                    AskyScrollView(.horizontal) {
                        AskyScrollView { panes.frame(minWidth: area.size.width, minHeight: area.size.height, alignment: .top) }
                    }
                }
            }
        }
    }

    private var panes: some View {
        HStack(alignment: .top, spacing: DSSpacing.none) {
            if appearance != .dark { pane(.light) }
            if appearance != .light { pane(.dark) }
        }
        .id(scene)
    }

    private func pane(_ scheme: ColorScheme) -> some View {
        DSDialogPane(scene: scene)
            .frame(minWidth: SettingsMetrics.dialogWidthStandard + 2 * DSSpacing.xxl, maxWidth: .infinity,
                   minHeight: DSSizing.previewHeight, maxHeight: .infinity, alignment: .top)
            .background(DSColor.Background.canvas)
            .environment(\.colorScheme, scheme)
            .environment(\.dsDialogKeyboardEnabled, appearance != .split || active == scheme)
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded { active = scheme })
    }
}

private struct DSDialogPane: View {
    let scene: DSDialogGallery.Scene
    @State private var selection = 0
    @State private var drag = PermissionAuthorizationModel(permission: .fullDiskAccess)
    @State private var disabled = false
    @State private var result: String?
    @State private var revision = 0
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: DSSpacing.xxl) {
            HStack(spacing: DSSpacing.md) {
                DSTag(title: scheme == .light ? "Light" : "Dark")
                if scene.variants.count > 1 {
                    DSSelect(selection: $selection, options: scene.variants.indices.map { ($0, scene.variants[$0]) })
                }
                Spacer()
                if scene == .delete || scene == .input || (scene == .form && selection == 1) {
                    let label = scene == .delete ? "Disabled" : "Busy"
                    DSLabel(label).dsTextStyle(.control)
                    DSSwitch(title: label, isOn: $disabled)
                }
                DSButton(title: "Reset", action: reset)
            }
            if let result {
                DSLabel(result).dsTextStyle(.body)
                DSButton(title: "Reopen", action: reset)
            } else {
                dialog.id(revision).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DSSpacing.xxl)
        .onChange(of: selection) { _, _ in reset() }
    }

    private func reset() {
        result = nil
        disabled = false
        revision += 1
    }

    private func finish(_ label: String) {
        guard result == nil else { return }
        result = label
    }

    private func cancel() { finish("Cancel") }

    @ViewBuilder private var dialog: some View {
        switch scene {
        case .confirm:
            if selection == 0 {
                DSConfirmDialog(title: "Create a reminder?", message: "",
                    details: ["Review the project notes tomorrow at 9 AM", "Two more actions are waiting for your approval.",
                              "Send the meeting agenda to Alex", "Schedule the weekly design review"],
                    buttons: [action(0, "Run", .prominent), action(1, "Don’t Run", .cancel)])
            } else if selection == 1 {
                let alert = QuitAskyCommand.makeAlert()
                DSConfirmDialog(title: alert.messageText, message: alert.informativeText,
                                buttons: AppDialogPresenter.makeButtonSpecs(from: alert.buttons) { index in
                                    finish(alert.buttons[index].title)
                                })
            } else {
                DSConfirmDialog(title: "Image download failed", message: "", details: ["The image is no longer available."],
                                buttons: [action(0, "OK", .prominent, enter: true)])
            }
        case .delete:
            let titles = ["Delete this provider?", "Clear conversation history?", "Delete this message?", "Delete files?"]
            let messages = ["This removes the configuration and its saved API key.",
                            "All conversations and their attachments will be permanently deleted.",
                            "This message will be permanently deleted. This action cannot be undone.",
                            "These files will be permanently deleted."]
            let details: [String] = switch selection {
            case 0: ["Local AI", "Qwen3 8B"]
            case 3: (1...18).map { "Project Archive / Research / Interview notes – session \($0).md" }
            default: []
            }
            DSConfirmDialog(title: titles[selection], message: messages[selection], details: details,
                            buttons: [action(0, selection == 1 ? "Clear" : "Delete", .prominent,
                                             disabled: disabled, isDestructive: true),
                                      action(1, "Cancel", .cancel)])
        case .permission:
            if selection == 3 || selection == 4 {
                DSPermissionDialog.Compact(model: drag, canDrag: true, simulateDrop: true, close: cancel,
                    reopenSettings: { finish("Settings") }, relaunch: { finish("Restart") },
                    dropEnded: { accepted in if accepted { finish("Drop") } })
                    .nativeGlassBackground(in: DSRadius.shape(DSRadius.xxl), followsLiquidGlassSetting: true)
                    .onAppear {
                        drag.docked = true
                        drag.preparing = false
                        drag.cardAbsent = false
                        drag.dropped = selection == 4
                    }
            } else {
                let step: DSPermissionDialog.Step = switch selection {
                case 1: .settings
                case 2: .restricted
                case 5: .restart
                default: .request
                }
                DSPermissionDialog(domain: .system(selection == 5 ? .screenRecording : .accessibility),
                    reason: selection == 5 ? L10n.text("开启 Asky 后，重新启动应用。")
                        : L10n.text("窗口操作需要辅助功能权限，请在系统设置中允许 Asky"),
                    step: step, proceed: { finish(step.action) }, close: cancel)
            }
        case .form:
            if selection == 0 {
                DSDialogPreview(onFinish: finish)
            } else {
                PluginInstallDialog(busy: disabled, browse: { _, _ in URL(filePath: "/Projects/Plugin") },
                                    submit: { _, _ in finish("Install") }, close: cancel)
            }
        case .input:
            if selection == 0 {
                DSLinkDialog(original: "", surface: .glass, busy: disabled,
                             submit: { _ in finish("OK") }, close: cancel)
            } else {
                RaycastPasswordDialog(busy: disabled, unlock: { _ in finish("Unlock") }, close: cancel)
            }
        case .multiple:
            if selection == 0 {
                DSConfirmDialog(title: "Allow this link to run a command?",
                    message: "Always Allow lets any app or website run this command using this link.",
                    details: ["Translate to English", "asky://commands/translate?language=en"],
                    buttons: [action(0, "Cancel", .cancel), action(1, "Run Once", .neutral),
                              action(2, "Always Allow", .prominent)])
            } else {
                DSConfirmDialog(title: "Create a reminder?",
                    message: "", details: ["Review the project notes tomorrow at 9 AM",
                                           "Two more actions are waiting for your approval."],
                    buttons: [action(0, "Run", .prominent), action(1, "Don’t Run", .cancel)])
            }
        }
    }

    private func action(_ id: Int, _ title: String, _ role: AppDialogButtonSpec.Role,
                        enter: Bool = false, disabled: Bool = false, isDestructive: Bool = false) -> AppDialogButtonSpec {
        AppDialogButtonSpec(id: id, title: title, role: role, keyEquivalent: enter ? "\r" : "",
                            isDisabled: disabled, isDestructive: isDestructive,
                            accessibilityID: "app-dialog-button-\(id)", action: { finish(title) })
    }
}

struct DSDialogPreview: View {
    struct Draft {
        var source = "Detect Language"
        var target = "English"
        var output = "Show in Asky"
        var name = "Translate to English"
    }
    @State private var draft = Draft()
    @State private var saved = Draft()
    var onFinish: (String) -> Void = { _ in }
    private let languages = ["English", "French", "Japanese"]

    var body: some View {
        DSFormDialog(
            title: "New Translate Command",
            width: SettingsMetrics.dialogWidthStandard, primaryTitle: "Create Command",
            primaryDisabled: draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryAction: { saved = draft; onFinish("Create Command") }, cancelTitle: "Cancel",
            close: { draft = saved; onFinish("Cancel") }
        ) {
            DSSectionCard {
                DSCell(title: "Translate From", subtitle: "Language to translate from") {
                    DSSelect(selection: $draft.source, options: (["Detect Language"] + languages).map { ($0, $0) })
                }
                DSCell(title: "Translate To", subtitle: "Language to translate to") {
                    DSSelect(selection: $draft.target, options: languages.map { ($0, $0) })
                }
                DSCell(title: "Output Behavior", subtitle: "Where to put the translation") {
                    DSSelect(selection: $draft.output, options: ["Show in Asky", "Copy to Clipboard"].map { ($0, $0) })
                }
            }
            DSSectionCard {
                DSCell(title: "Command Name") {
                    DSInput(text: $draft.name, placeholder: "Command Name").frame(width: DSSizing.ruleField)
                }
            }
        }
    }
}

#endif
