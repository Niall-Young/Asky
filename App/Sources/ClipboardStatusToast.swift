import AppKit
import SwiftUI
import Observation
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
    func setToast(_ toast: StatusToast, maxWidth: CGFloat) -> NSSize {
        setToast(ClipboardStatusToast(message: toast.message, kind: toast.kind, inPanel: true),
                 maxWidth: maxWidth)
    }

    func setToast(_ view: ClipboardStatusToast, maxWidth: CGFloat) -> NSSize {
        let (view, size) = view.fittedToPanel(maxWidth: maxWidth)
        let shape = DSRadius.Feedback(height: size.height)
        self.setSurface(view, size: size, cornerRadius: shape.radius, circular: shape.circular) { ToastActionHostingView(rootView: $0) }
        locksKeyAppearance = true
        return size
    }
}

/// Retain the concrete hosting type used for pointer routing and loading transitions.
struct ClipboardStatusToast: View {
    let message: String
    let kind: StatusToastKind
    var inPanel = false
    var actionTitle: String?
    var action: (() -> Void)?
    var pointer: ToastActionPointer?
    private(set) var fittedShape: DSRadius.Feedback?

    func fittedToPanel(maxWidth: CGFloat) -> (ClipboardStatusToast, NSSize) {
        let size = SurfacePanel.fittingSize(of: self, maxWidth: maxWidth)
        var fitted = self
        // Freeze the measured layout while a loading HUD animates through narrower widths.
        fitted.fittedShape = .init(height: size.height)
        return (fitted, size)
    }

    var body: some View {
        let actions: [DSFeedback.Action] = if let actionTitle, let action {
            [.init(title: actionTitle, perform: action)]
        } else { [] }
        DSFeedback(message: message, kind: kind, actions: actions,
                   surface: inPanel ? .panel : .overlay, pointer: pointer, fittedShape: fittedShape)
    }
}

/// Floating toast overlay pinned at the bottom-center of the Settings window so it
/// spans both sidebar and detail panes without obscuring headers or controls.
struct SettingsToastOverlay: View {
    let model: SettingsToastModel
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toast = model.current
        ZStack(alignment: .bottom) {
            if let toast {
                ClipboardStatusToast(message: toast.message, kind: toast.kind,
                                     actionTitle: toast.actionTitle, action: { model.performAction(id: toast.id) })
                    .background(SettingsToastFrameProbe().allowsHitTesting(false))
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

struct SettingsToastFrameProbe: NSViewRepresentable {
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
