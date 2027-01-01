import SwiftUI
import ToolService

extension LauncherCatalogPage {
    init(app: AppModel, tab: SettingsTab, commands: [String], search: SettingsPageSearch? = nil,
         extraChords: [String] = [], @ViewBuilder content: @escaping () -> Content) {
        let labels = commands.map { CommandShortcut.launcher(app, commandID: $0).label }
        self.init(tab: tab, router: app.settingsRouter, search: search, chords: labels + extraChords, content: content)
    }
}

struct FeatureSwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        DSCell(title: title) { DSSwitch(title: title, isOn: $isOn) }
    }
}

struct FeaturePermissionCell: View {
    let permission: SystemPermission
    let toast: SettingsToastModel

    var body: some View {
        FeaturePermissionRow(permission: permission, toast: toast)
    }
}

/// DSSelect's inline trigger with the native menu's image and search support.
struct FeatureChoice<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    var images: [Value: NSImage] = [:]
    var searchable = false
    var searchPlaceholder = L10n.text("搜索…")
    var searchKeywords: [Value: String] = [:]
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let selected = options.first { $0.0 == selection } ?? options.first
        let shape = DSRadius.shape(DSRadius.sm)
        SettingsChoice(selection: $selection, options: options, images: images, searchable: searchable,
                       searchPlaceholder: searchPlaceholder, searchKeywords: searchKeywords,
                       triggerSize: .compact, customTrigger: { expanded, focused in
            AnyView(HStack(spacing: DSSpacing.xs) {
                if let selected, let image = images[selected.0] {
                    Image(nsImage: image).resizable().scaledToFit()
                        .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                }
                DSLabel(selected?.1 ?? "").dsTextStyle(.control).lineLimit(1)
                SelectChevron(expanded: expanded, size: DSSizing.glyph, slot: DSSizing.compactIcon)
                    .foregroundStyle(DSColor.Icon.secondary)
            }
            .padding(.leading, DSSpacing.sm).frame(height: DSSizing.buttonHeight)
            .contentShape(Rectangle())
            .background((hovered || expanded) && enabled ? DSColor.Surface.controlFill : DSColor.Border.none, in: shape)
            .overlay {
                if focused { shape.strokeBorder(DSColor.Border.focus, lineWidth: DSBorderWidth.regular) }
            })
        })
        .onHover { hovered = $0 }
    }
}

/// Only output directories require validation. Terminal paths are saved verbatim.
struct FeatureDirectoryField: View {
    let title: String
    let value: String
    let mode: PathInputMode
    let save: (String) -> Void
    @State private var draft = ""
    @State private var choosing = false
    @State private var pending: Task<Void, Never>?
    @State private var anchor = AppDialogWeakViewBox()
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: DSSpacing.accessoryGap) {
            if case .output(let fallback) = mode, PathInputMode.absolute(value) != fallback.standardizedFileURL.path {
                DSResetButton {
                    pending?.cancel()
                    draft = PathInputMode.display(fallback)
                    save(draft)
                }
            }
            pathField
        }
    }

    private var pathField: some View {
        DSPathField(path: $draft, placeholder: title, browse: browse)
            .frame(width: SettingsMetrics.standardInputWidth)
            .background(AppDialogViewReader(box: anchor))
            .focused($focused)
            .onSubmit { commit() }
            .onChange(of: focused) { _, active in if !active { commit() } }
            .onChange(of: value, initial: true) { _, newValue in
                guard !focused || isOutput else { return }
                pending?.cancel()
                draft = newValue
            }
            .onChange(of: draft) { _, input in
                pending?.cancel()
                guard !isOutput, input != value else { return }
                pending = Task {
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                    commit()
                }
            }
            .onDisappear { commit() }
    }

    private var isOutput: Bool {
        if case .output = mode { return true }
        return false
    }

    private func commit() {
        guard !choosing else { return }
        pending?.cancel()
        let input = draft
        guard input != value else { return }
        guard case .output(let fallback) = mode else {
            save(input)
            return
        }
        pending = Task {
            let url = await PathInputMode.validatedOutput(input, defaultDirectory: fallback)
            guard !Task.isCancelled, draft == input else { return }
            draft = url.map(PathInputMode.display) ?? value
            if draft != value { save(draft) }
        }
    }

    private func browse() {
        guard !choosing, let window = anchor.view?.window else { return }
        choosing = true
        pending?.cancel()
        if isOutput { draft = value }
        Task {
            defer { choosing = false }
            guard let url = await mode.choose(draft, in: window) else { return }
            draft = isOutput ? PathInputMode.display(url) : url.path
            if draft != value { save(draft) }
        }
    }
}
