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
        let size = Self.fittingSize(of: view, maxWidth: maxWidth)
        let radius = min(size.width, size.height) / 2
        self.setSurface(view, size: size, cornerRadius: radius, circular: true) { ToastActionHostingView(rootView: $0) }
        locksKeyAppearance = true
        return size
    }
}

struct ClipboardStatusToast: View {
    let message: String
    let kind: StatusToastKind
    var lineLimit: Int? = nil
    var inPanel = false
    var actionTitle: String?
    var action: (() -> Void)?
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

    var body: some View {
        if inPanel {
            content.windowSurfaceBackground(in: shape)
        } else {
            content.nativeGlassBackground(in: shape)
        }
    }

    private func toastText(_ title: String, isAction: Bool = false) -> some View {
        Text(title)
            .underline(isAction)
            .textStyle(.resultPrimary)
            .foregroundStyle(ThemeColor.kText)
            #if DEBUG
            .background {
                if actionTitle != nil {
                    SettingsToastFrameProbe(identifier: isAction ? "settings-toast-link-text" : "settings-toast-message-text")
                }
            }
            #endif
    }

    private var content: some View {
        let accent = kind.accent.color(for: scheme)
        let edge = ThemeColor.kIcon.color(for: scheme)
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
            toastText(Self.displayMessage(message, locale: locale))
                .lineLimit(lineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .alignmentGuide(VerticalAlignment.center) { text in
                    // Subtract the extra lines without changing single-line alignment.
                    text[VerticalAlignment.center] - (text[.lastTextBaseline] - text[.firstTextBaseline]) / 2
                }
            if let actionTitle, let action {
                Button(action: action) {
                    toastText(actionTitle, isAction: true)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .accessibilityIdentifier("settings-toast-action")
                .background(SettingsToastFrameProbe(identifier: "settings-toast-action-frame"))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .background {
            let nativeGlass = inPanel
                ? WindowSurface.usesNativeGlass
                : (SurfaceCompatibility.supportsLiquidGlass && !reduceTransparency && contrast != .increased)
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
                    .padding(.bottom, 24)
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
