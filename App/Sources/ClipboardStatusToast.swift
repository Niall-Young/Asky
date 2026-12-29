import AppKit
import SwiftUI
import Observation
import Theme

enum StatusToastKind: Equatable {
    case neutral
    case success
    case warning
    case error
    case loading

    var symbol: String? {
        switch self {
        case .neutral: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .error: "xmark.circle.fill"
        case .loading: nil
        }
    }

    var accent: ThemeColor {
        switch self {
        case .neutral, .loading: .kIcon
        case .success: .kTextPositive
        case .warning: .kWarning
        case .error: .kTextNegative
        }
    }
}

struct StatusToast: Equatable {
    let message: String
    let kind: StatusToastKind
    var actionTitle: String? = nil
}

struct SettingsToastItem: Equatable {
    let id: UUID
    let message: String
    let kind: StatusToastKind

    let actionTitle: String?

    init(id: UUID = UUID(), message: String, kind: StatusToastKind, actionTitle: String? = nil) {
        self.actionTitle = actionTitle
        self.id = id
        self.message = message
        self.kind = kind
    }
}

/// Transient feedback controller shared across every Settings page and subpage.
@MainActor @Observable
final class SettingsToastModel {
    static let defaultDuration: Duration = .seconds(2.6)
    static let errorDuration: Duration = .seconds(4.2)

    @ObservationIgnored private var action: (() -> Void)?
    private(set) var current: SettingsToastItem?
    #if DEBUG
    // Catch duplicate and immediately dismissed presentations in offscreen regressions.
    @ObservationIgnored private(set) var presentationCount = 0
    #endif
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    @discardableResult
    func show(_ message: String, kind: StatusToastKind = .neutral, duration: Duration? = nil,
              actionTitle: String? = nil, action: (() -> Void)? = nil) -> UUID {
        dismissTask?.cancel()
        dismissTask = nil
        self.action = nil
        let trimmed = message.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            current = nil
            return UUID()
        }
        let item = SettingsToastItem(message: trimmed, kind: kind, actionTitle: action == nil ? nil : actionTitle)
        if actionTitle != nil { self.action = action }
        #if DEBUG
        presentationCount += 1
        #endif
        current = item
        if kind != .loading {
            let timeout = duration ?? (kind == .error || action != nil ? Self.errorDuration : Self.defaultDuration)
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, self?.current?.id == item.id else { return }
                self?.dismiss()
            }
        }
        return item.id
    }

    @discardableResult
    func showSuccess(_ message: String, duration: Duration? = nil) -> UUID {
        show(message, kind: .success, duration: duration)
    }

    @discardableResult
    func showError(_ message: String, duration: Duration? = nil) -> UUID {
        show(message, kind: .error, duration: duration)
    }

    @discardableResult
    func showLoading(_ message: String) -> UUID {
        show(message, kind: .loading)
    }

    func dismiss(id: UUID? = nil) {
        if let id, current?.id != id { return }
        dismissTask?.cancel()
        dismissTask = nil
        action = nil
        current = nil
    }

    func performAction(id: UUID) {
        guard current?.id == id, let action else { return }
        dismiss()
        action()
    }

    func dismissNonLoading() {
        guard current?.kind != .loading else { return }
        dismiss()
    }
}

final class ToastActionHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        window is SurfacePanel || super.acceptsFirstMouse(for: event)
    }

    // Let controls behind the overlay receive clicks everywhere except on the action.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let action = actionFrame(in: self),
              action.bounds.contains(action.convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    var actionRectInWindow: CGRect? {
        guard let action = actionFrame(in: self) else { return nil }
        return action.convert(action.bounds, to: nil)
    }

    private func actionFrame(in view: NSView) -> NSView? {
        for child in view.subviews {
            if child.accessibilityIdentifier() == "settings-toast-action-frame" { return child }
            if let match = actionFrame(in: child) { return match }
        }
        return nil
    }
}

extension SurfacePanel {
    /// Standalone toasts get their glass from the panel. Only overlays draw SwiftUI glass.
    @discardableResult
    func setToast(_ toast: StatusToast, maxWidth: CGFloat, lineLimit: Int? = nil) -> NSSize {
        setToast(ClipboardStatusToast(message: toast.message, kind: toast.kind, lineLimit: lineLimit, inPanel: true),
                 maxWidth: maxWidth)
    }

    func setToast(_ view: ClipboardStatusToast, maxWidth: CGFloat) -> NSSize {
        let (view, size) = view.fittedToPanel(maxWidth: maxWidth)
        let radius = min(size.width, size.height) / 2
        self.setSurface(view, size: size, cornerRadius: radius, circular: true) { ToastActionHostingView(rootView: $0) }
        locksKeyAppearance = true
        return size
    }
}

@MainActor @Observable
final class ToastActionPointer {
    var inside = false
}

enum StatusToastLayout {
    static let singleLineHeight: CGFloat = 40
    static let inset: CGFloat = 6
    static let horizontalPadding: CGFloat = 16
    static let contentHeight = singleLineHeight - 2 * inset
}

extension View {
    /// Keep one-line feedback stable as actions appear. Wrapped text can grow the capsule.
    func statusToastLayout(hasAction: Bool = false) -> some View {
        frame(minHeight: StatusToastLayout.contentHeight)
            .padding(.leading, StatusToastLayout.horizontalPadding)
            .padding(.trailing, hasAction ? StatusToastLayout.inset : StatusToastLayout.horizontalPadding)
            .padding(.vertical, StatusToastLayout.inset)
    }
}

/// A single translucent fill lets the host supply both refraction and contrast.
private struct ToastActionGlass: View {
    let kind: StatusToastKind
    let hovered: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = Capsule(style: .circular)
        let dark = scheme == .dark
        let tinted = kind != .neutral && kind != .loading
        let tint = (tinted ? kind.accent : ThemeColor.kText).color(for: scheme)
        let opacity: (fill: Double, edge: Double) = switch (tinted, dark) {
        case (true, false): hovered ? (0.17, 0.32) : (0.11, 0.22)
        case (true, true): hovered ? (0.155, 0.44) : (0.12, 0.32)
        case (false, false): hovered ? (0.08, 0.16) : (0.05, 0.11)
        case (false, true): hovered ? (0.065, 0.16) : (0.045, 0.11)
        }

        // Follow the toast's top glow without stacking an extra white highlight.
        shape.fill(LinearGradient(colors: [tint.opacity(opacity.fill), tint.opacity(opacity.fill * 0.7)],
                                  startPoint: .top, endPoint: .bottom))
            .overlay { shape.strokeBorder(tint.opacity(opacity.edge), lineWidth: 0.5) }
    }
}

struct ToastActionButton: View {
    let title: String
    let kind: StatusToastKind
    let action: () -> Void
    let pointer: ToastActionPointer?
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = pointer?.inside ?? hovered
        return Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ThemeColor.kText.color(for: scheme, opaque: scheme == .dark))
                .lineLimit(1)
                .fixedSize()
                #if DEBUG
                .background(SettingsToastFrameProbe(identifier: "settings-toast-action-text"))
                #endif
                .padding(.horizontal, 12)
                .frame(minHeight: StatusToastLayout.contentHeight, maxHeight: .infinity)
                .background(ToastActionGlass(kind: kind, hovered: active))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .accessibilityIdentifier("settings-toast-action")
        .background(SettingsToastFrameProbe(identifier: "settings-toast-action-frame"))
        .pointingHandCursor()
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
    }
}

struct ClipboardStatusToast: View {
    let message: String
    let kind: StatusToastKind
    var lineLimit: Int? = nil
    var inPanel = false
    var actionTitle: String?
    var action: (() -> Void)?
    var pointer: ToastActionPointer?
    private(set) var fillsPanel = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    // Dynamic errors and untranslated fallback keys can bypass E2's resource check.
    static func displayMessage(_ message: String, locale: Locale) -> String {
        guard locale.language.languageCode?.identifier == "zh" else { return message }
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("。") { text.removeLast() }
        return text
    }

    private let shape = Capsule(style: .circular)
    private var hasAction: Bool { actionTitle != nil && action != nil }

    func fittedToPanel(maxWidth: CGFloat) -> (ClipboardStatusToast, NSSize) {
        let size = SurfacePanel.fittingSize(of: self, maxWidth: maxWidth)
        // The host reserves a rounding point for glyphs. Keep it inside the message gap.
        var fitted = self
        fitted.fillsPanel = hasAction
        // During a width morph the host can still be narrower than the final single-line message.
        if size.height == StatusToastLayout.singleLineHeight { fitted.lineLimit = 1 }
        return (fitted, size)
    }

    var body: some View {
        if inPanel {
            content.windowSurfaceBackground(in: shape)
        } else {
            content.nativeGlassBackground(in: shape, followsLiquidGlassSetting: hasAction)
        }
    }

    private var content: some View {
        let accent = kind.accent.color(for: scheme)
        let edge = ThemeColor.kIcon.color(for: scheme)
        let hasAction = self.hasAction
        return HStack(spacing: 10) {
            Group {
                if let symbol = kind.symbol {
                    Image(systemName: symbol)
                        .symbolRenderingMode(.monochrome)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(accent)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 18, height: 18)
            .background {
                RadialGradient(colors: [accent.opacity(scheme == .dark ? 0.24 : 0.14), accent.opacity(0)],
                               center: .center, startRadius: 2, endRadius: 27)
                    .frame(width: 54, height: 54)
            }
            .accessibilityHidden(true)
            Text(Self.displayMessage(message, locale: locale))
                .textStyle(.resultPrimary)
                .foregroundStyle(ThemeColor.kText)
                #if DEBUG
                .background {
                    if hasAction { SettingsToastFrameProbe(identifier: "settings-toast-message-text") }
                }
                #endif
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: fillsPanel ? .infinity : nil, alignment: .leading)
                .alignmentGuide(VerticalAlignment.center) { text in
                    // Subtract the extra lines without changing single-line alignment.
                    text[VerticalAlignment.center] - (hasAction ? 0 : (text[.lastTextBaseline] - text[.firstTextBaseline]) / 2)
                }
            if let actionTitle, let action {
                ToastActionButton(title: actionTitle, kind: kind, action: action, pointer: pointer)
            }
        }
        // Measure at the message’s intrinsic height, then fill the rounded panel height.
        .fixedSize(horizontal: false, vertical: hasAction && !fillsPanel)
        .statusToastLayout(hasAction: hasAction)
        .background {
            let nativeGlass = inPanel
                ? WindowSurface.usesNativeGlass
                : SurfaceCompatibility.usesNativeGlassControl(followsLiquidGlassSetting: hasAction,
                    reduceTransparency: reduceTransparency, contrast: contrast)
            if !nativeGlass {
                edge.opacity(scheme == .dark ? 0.065 : 0.02)
            }
            // Keep the glow near the top lip, even for a multiline message.
            LinearGradient(stops: [
                .init(color: accent.opacity(scheme == .dark ? 0.29 : 0.19), location: 0),
                .init(color: accent.opacity(scheme == .dark ? 0.11 : 0.07), location: 0.32),
                .init(color: accent.opacity(0), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .frame(maxHeight: 44)
            .frame(maxHeight: .infinity, alignment: .top)
            shape.strokeBorder(
                LinearGradient(
                    colors: nativeGlass
                        ? [accent.opacity(0.32), accent.opacity(0), .clear]
                        : [accent.opacity(0.36), edge.opacity(0.08), edge.opacity(0.18)],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 0.75
            )
        }
        .clipShape(shape)
    }
}

/// Floating toast overlay pinned at the bottom-center of the Settings window so it
/// spans both sidebar and detail panes without obscuring headers or controls.
struct SettingsToastOverlay: View {
    let model: SettingsToastModel
    var compact = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toast = model.current
        ZStack(alignment: .bottom) {
            if let toast {
                ClipboardStatusToast(message: toast.message, kind: toast.kind, lineLimit: 1,
                                     actionTitle: toast.actionTitle, action: { model.performAction(id: toast.id) })
                    .background(SolidWindowPalette.settingsWindowBackground(scheme), in: Capsule())
                    .background(SettingsToastFrameProbe().allowsHitTesting(false))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.36 : 0.14), radius: 14, x: 0, y: 4)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings-status-toast")
                    .padding(.top, 20)
                    // Leave the tour's two footer actions clear even for a long import summary.
                    .padding(.bottom, compact ? 90 : 24)
                    .padding(.horizontal, 48)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.96, anchor: .bottom))
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .bottom)
        .allowsHitTesting(toast?.actionTitle != nil)
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.86),
            value: toast
        )
    }
}

private struct SettingsToastFrameProbe: NSViewRepresentable {
    var identifier = "settings-status-toast-surface"

    func makeNSView(context: Context) -> NSView {
        let view = PassiveProbeView()
        view.setAccessibilityIdentifier(identifier)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class PassiveProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Keep feedback above SettingsDialogOverlay even when the presenting button is behind it.
@MainActor
final class SettingsToastPresenter {
    private let model: SettingsToastModel
    private weak var view: NSView?
    private let compact: Bool
    private var toastOverlay: ToastActionHostingView<SettingsToastOverlay>?
    private var toastDetachTask: Task<Void, Never>?

    init(model: SettingsToastModel, in view: NSView, compact: Bool = false) {
        self.model = model
        self.view = view
        self.compact = compact
        observeToastState()
    }

    private func observeToastState() {
        let hasToast = withObservationTracking {
            model.current != nil
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeToastState()
            }
        }
        syncToastOverlay(hasToast: hasToast)
    }

    private func syncToastOverlay(hasToast: Bool) {
        guard let view else { return }
        if hasToast {
            toastDetachTask?.cancel()
            toastDetachTask = nil
            if toastOverlay == nil {
                let overlay = ToastActionHostingView(rootView: SettingsToastOverlay(model: model, compact: compact))
                overlay.sizingOptions = [.intrinsicContentSize]
                overlay.safeAreaRegions = []
                overlay.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(overlay)
                NSLayoutConstraint.activate([
                    overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    overlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                    overlay.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor),
                ])
                toastOverlay = overlay
            } else if let overlay = toastOverlay, view.subviews.last !== overlay {
                // A dialog may have mounted while a previous toast was fading out.
                view.addSubview(overlay, positioned: .above, relativeTo: nil)
            }
        } else if toastOverlay != nil {
            toastDetachTask?.cancel()
            toastDetachTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self, self.model.current == nil else { return }
                self.toastOverlay?.removeFromSuperview()
                self.toastOverlay = nil
                self.toastDetachTask = nil
            }
        }
    }
}
