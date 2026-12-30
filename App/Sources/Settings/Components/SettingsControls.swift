import AppKit
import SwiftUI
import Theme
import ToolService

/// Keep the Settings row layout while macOS draws and operates the switch.
struct SettingsSwitchToggleStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 24) {
            if showsLabel {
                configuration.label.accessibilityHidden(true)
                Spacer(minLength: 24)
            }
            Toggle(configuration)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .tint(SettingsPalette.brandTint(scheme))
                .fixedSize()
                .frame(minWidth: 40, minHeight: 24, alignment: .trailing)
        }
    }
}

extension ToggleStyle where Self == SettingsSwitchToggleStyle {
    static var settingsSwitch: SettingsSwitchToggleStyle {
        SettingsSwitchToggleStyle()
    }

    static func settingsSwitch(showsLabel: Bool) -> SettingsSwitchToggleStyle {
        SettingsSwitchToggleStyle(showsLabel: showsLabel)
    }
}

/// Give very fast manual refreshes time to register without delaying the request itself.
struct SettingsRefreshFeedback {
    private let earliestFinish = ContinuousClock.now + .milliseconds(450)

    func waitIfNeeded() async {
        try? await Task.sleep(until: earliestFinish, clock: .continuous)
    }
}

/// Only mounted while work is in progress. Refresh keeps its own glyph.
struct SettingsActivityIndicator: View {
    private let refreshImage: Image?
    private let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var windowVisible = true

    init(refresh: Bool = false, size: CGFloat = 14) {
        self.size = size
        refreshImage = refresh ? Image(mingCute: "arrow.clockwise", size: size) : nil
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || !windowVisible)) { context in
            frame(elapsed: context.date.timeIntervalSince(start), reduceMotion: reduceMotion)
        }
        .background(WindowVisibilityObserver(isVisible: $windowVisible))
        .accessibilityHidden(true)
    }

    func frame(elapsed: TimeInterval, reduceMotion: Bool) -> some View {
        Group {
            if let refreshImage, !reduceMotion {
                refreshImage.foregroundStyle(ThemeColor.kIcon)
            } else {
                Circle()
                    .inset(by: 1)
                    .trim(from: 0, to: 0.74)
                    .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(reduceMotion ? 0 : 360 * elapsed / 0.8))
    }
}

/// Borderless row action that mirrors `SettingsMoreMenu`'s glyph, hit target and hover fill.
struct SettingsIconButton: View {
    let systemImage: String
    var isLoading = false
    var iconColor: Color? = nil
    @Environment(\.colorScheme) private var scheme
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Group {
                if isLoading {
                    SettingsActivityIndicator(refresh: systemImage == "arrow.clockwise", size: SettingsMetrics.rowActionGlyphSize)
                } else {
                    Image(mingCute: systemImage, size: SettingsMetrics.rowActionGlyphSize)
                }
            }
            .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
            .foregroundStyle(iconColor ?? ThemeColor.kIconSubtle.color(for: scheme))
            .settingsRowHoverFill(hovered && enabled && !isLoading)
            .contentShape(Capsule())
        }
        .disabled(isLoading)
        .buttonStyle(.pressScale)
        .fixedSize()
        .onHover { hovered = $0 }
    }
}

struct SettingsRefreshButton: View {
    var title: String = L10n.text("刷新")
    let isLoading: Bool
    var iconColor: Color? = nil
    let action: () -> Void

    var body: some View {
        SettingsIconButton(systemImage: "arrow.clockwise", isLoading: isLoading, iconColor: iconColor, action: action)
            .help(title)
            .accessibilityLabel(title)
    }
}

private struct SettingsRowHoverFillModifier: ViewModifier {
    let shape: RoundedRectangle?
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background {
                Group {
                    if let shape {
                        shape.fill(ThemeColor.kInteractionHover)
                    } else {
                        Capsule().fill(ThemeColor.kInteractionHover)
                    }
                }
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: visible)
    }
}

extension View {
    func settingsRowHoverFill(_ visible: Bool, in shape: RoundedRectangle? = nil) -> some View {
        modifier(SettingsRowHoverFillModifier(shape: shape, visible: visible))
    }
}

/// Labeled action shared by Settings and standalone forms.
struct SettingsButton: View {
    let title: String
    let action: () -> Void
    var systemImage: String?
    var assetImage: String?
    var isLoading: Bool
    var loadingTitle: String?
    var isProminent: Bool
    let font: Font
    @Environment(\.settingsControlSurface) private var surface

    init(_ title: String, systemImage: String? = nil, assetImage: String? = nil,
         isLoading: Bool = false, loadingTitle: String? = nil,
         isProminent: Bool = false, font: Font = .system(size: 14), action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.assetImage = assetImage; self.action = action
        self.isLoading = isLoading; self.loadingTitle = loadingTitle
        self.isProminent = isProminent
        self.font = font
    }

    var body: some View {
        let iconOnly = title.isEmpty
        let hasIcon = systemImage != nil || assetImage != nil
        let leading = hasIcon ? SettingsMetrics.buttonIconInset : SettingsMetrics.buttonInset

        let button = Button(action: action) {
            // Keep the resting label's intrinsic width throughout loading.
            label
                .opacity(isLoading ? 0 : 1)
                .animation(.easeOut(duration: 0.1), value: isLoading)
                .overlay {
                    if isLoading {
                        SettingsActivityIndicator(refresh: systemImage == "arrow.clockwise", size: iconOnly ? 13 : 14)
                            .foregroundStyle(ThemeColor.kIcon)
                    }
                }
                .font(font)
                .lineLimit(1)
                .padding(.leading, iconOnly ? 0 : leading)
                .padding(.trailing, iconOnly ? 0 : SettingsMetrics.buttonInset)
                .frame(width: iconOnly ? SettingsMetrics.controlHeight : nil,
                       height: iconOnly ? SettingsMetrics.controlHeight : SettingsMetrics.buttonHeight)
        }
        Group {
            if iconOnly {
                button.buttonStyle(SolidActionButtonStyle(prominent: isProminent, settings: true, loading: isLoading))
                    .focusEffectDisabled(surface != nil && !isProminent)
            } else {
                button.buttonStyle(SettingsActionStyle(prominent: isProminent, loading: isLoading))
            }
        }
        .accessibilityLabel(isLoading ? loadingTitle ?? title : title)
        .disabled(isLoading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var label: some View {
        HStack(spacing: 6) {
            if let assetImage {
                Image(assetImage)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
            } else if let systemImage {
                Image(mingCute: systemImage, size: title.isEmpty ? 13 : 14)
            }
            if !title.isEmpty { Text(title) }
        }
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var simulatedSettingsAction: SettingsActionPhase? = nil
}
#endif

private struct SettingsActionStyle: ButtonStyle {
    let prominent: Bool
    let loading: Bool
    @Environment(\.settingsControlSurface) private var surface
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @Environment(\.settingsRowsDimmed) private var dimmed
    @State private var hovered = false
    #if DEBUG
    @Environment(\.simulatedSettingsAction) private var simulation
    #endif

    private func phase(_ configuration: Configuration) -> SettingsActionPhase {
        guard enabled, !loading else { return .idle }
        #if DEBUG
        if let simulation { return simulation }
        #endif
        return SettingsActionPhase(pressed: configuration.isPressed, hovered: hovered)
    }

    func makeBody(configuration: Configuration) -> some View {
        let state = phase(configuration)
        let shape = Capsule(style: .continuous)
        let fill = prominent ? SolidWindowPalette.actionFill(scheme).opacity(state == .idle ? 1 : 0.90)
            : state.fill(scheme, surface: surface ?? .card, opaque: reduceTransparency || contrast == .increased)
        configuration.label
            .foregroundStyle(prominent ? SolidWindowPalette.actionForeground(scheme) : SettingsActionPhase.foreground(scheme))
            .background(fill, in: shape)
            .contentShape(shape)
            .contentShape(.focusEffect, shape)
            .opacity(enabled || loading || dimmed ? 1 : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: state)
            .onHover { hovered = $0 }
            .buttonPressScale(configuration.isPressed)
    }
}

struct SettingsListAddRow: View {
    private let symbol: String
    private let title: String
    private let identifier: String?
    private let accessibilityLabel: String?
    private let isDisabled: Bool
    private let action: () -> Void

    init(_ title: String = NSLocalizedString("添加", comment: ""),
         symbol: String = "add-square",
         identifier: String? = nil,
         accessibilityLabel: String? = nil,
         isDisabled: Bool = false,
         action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.identifier = identifier
        self.accessibilityLabel = accessibilityLabel
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        SettingsNavigationRow(title, action: action) {
            SettingsListGlyph(symbol: symbol)
        }
        .modifier(SettingsListAddAccessibility(identifier: identifier, label: accessibilityLabel))
        .disabled(isDisabled)
    }
}

private struct SettingsListAddAccessibility: ViewModifier {
    let identifier: String?
    let label: String?

    @ViewBuilder func body(content: Content) -> some View {
        if let identifier, let label {
            content.accessibilityIdentifier(identifier).accessibilityLabel(label)
        } else if let identifier {
            content.accessibilityIdentifier(identifier)
        } else if let label {
            content.accessibilityLabel(label)
        } else {
            content
        }
    }
}

/// Shared trailing picker control for selecting a file, folder, or application in Settings rows:
/// optional leading icon + truncated value text, a `SettingsButton` to choose/change, and an
/// optional `SettingsMoreMenu` for secondary actions such as revealing in Finder or resetting.
struct SettingsFilePicker<Leading: View>: View {
    let value: String?
    var helpText: String? = nil
    var onOpen: (() -> Void)?
    let emptyButtonTitle: String
    let changeButtonTitle: String
    var buttonIdentifier: String? = nil
    /// Rows that expose every operation through `moreMenuItems` can hide the trailing choose button.
    var showsChooseButton: Bool = true
    var moreMenuItems: [SettingsMoreMenuItem] = []
    let onChoose: () -> Void
    @ViewBuilder var leading: () -> Leading

    private var hasValue: Bool {
        if let value { return !value.isEmpty }
        return false
    }

    var body: some View {
        HStack(spacing: 8) {
            if let value, !value.isEmpty {
                leading()
                Group {
                    if let onOpen {
                        SettingsLinkButton(title: value, action: onOpen)
                    } else {
                        Text(value).foregroundStyle(ThemeColor.kText)
                    }
                }
                .fileNameLineLimit(1)
                .layoutPriority(-1)
                .help(helpText ?? value)
            }
            if showsChooseButton {
                if let buttonIdentifier {
                    SettingsButton(hasValue ? changeButtonTitle : emptyButtonTitle, action: onChoose)
                        .accessibilityIdentifier(buttonIdentifier)
                } else {
                    SettingsButton(hasValue ? changeButtonTitle : emptyButtonTitle, action: onChoose)
                }
            }
            SettingsRowActions(items: moreMenuItems)
                .settingsTrailingIcon()
        }
        .layoutPriority(-1)
    }
}

extension SettingsFilePicker where Leading == EmptyView {
    init(
        value: String?,
        helpText: String? = nil,
        onOpen: (() -> Void)? = nil,
        emptyButtonTitle: String,
        changeButtonTitle: String = NSLocalizedString("更换…", comment: ""),
        buttonIdentifier: String? = nil,
        showsChooseButton: Bool = true,
        moreMenuItems: [SettingsMoreMenuItem] = [],
        onChoose: @escaping () -> Void
    ) {
        self.init(
            value: value,
            helpText: helpText,
            onOpen: onOpen,
            emptyButtonTitle: emptyButtonTitle,
            changeButtonTitle: changeButtonTitle,
            buttonIdentifier: buttonIdentifier,
            showsChooseButton: showsChooseButton,
            moreMenuItems: moreMenuItems,
            onChoose: onChoose
        ) {
            EmptyView()
        }
    }
}

struct SettingsOutputDirectoryPicker: View {
    let title: String
    let directory: URL
    let defaultDirectory: URL
    let save: (String?) -> Void
    @State private var draft = ""
    @State private var choosing = false
    @State private var validation: Task<Void, Never>?
    @FocusState private var focus: String?

    var body: some View {
        PathInput(title: title, text: $draft, mode: .output(defaultDirectory),
                  focus: $focus, index: "output", initialPath: directory.path,
                  onChoosing: { active in
                      choosing = active
                      if active { resetDraft() }
                  }, onSelection: apply)
            .frame(width: SettingsMetrics.standardInputWidth)
            .onSubmit { commit() }
            .onChange(of: focus) { _, next in
                if next == nil { commit() }
            }
            .onChange(of: directory, initial: true) { _, _ in resetDraft() }
    }

    private func resetDraft() {
        validation?.cancel()
        draft = PathInputMode.display(directory)
    }

    private func commit() {
        guard !choosing else { return }
        validation?.cancel()
        let input = draft
        guard input != PathInputMode.display(directory) else { return }
        validation = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            let url = await PathInputMode.validatedOutput(input, defaultDirectory: defaultDirectory)
            guard !Task.isCancelled, draft == input else { return }
            if let url { apply(url) } else { resetDraft() }
        }
    }

    private func apply(_ url: URL) {
        draft = PathInputMode.display(url)
        let path = url.standardizedFileURL.path
        guard path != directory.path else { return }
        save(path == defaultDirectory.standardizedFileURL.path ? nil : path)
    }
}

struct SettingsCheckboxMark: View {
    nonisolated static let size: CGFloat = 16
    let isOn: Bool
    let contrast: ColorSchemeContrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .strokeBorder(SolidWindowPalette.inputBorder(scheme, contrast: contrast), lineWidth: 1)
            .frame(width: Self.size, height: Self.size)
            .overlay {
                if isOn {
                    Image(mingCute: "checkmark", size: 12).foregroundStyle(ThemeColor.kText)
                }
            }
    }
}

struct SettingsCheckboxStyle: ToggleStyle {
    var showsLabel = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 4) {
                if showsLabel { configuration.label }
                SettingsCheckboxMark(isOn: configuration.isOn, contrast: contrast)
                    .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.controlHeight)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .opacity(enabled ? 1 : 0.45)
        .settingsTrailingIcon(hasLeadingLabel: showsLabel)
        .accessibilityRepresentation { Toggle(configuration).toggleStyle(.checkbox) }
    }
}
