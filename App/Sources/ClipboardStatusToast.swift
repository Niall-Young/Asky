import AppKit
import SwiftUI
import Observation
import Theme

enum StatusToastKind: Equatable {
    case neutral
    case success
    case error
    case loading
}

struct SettingsToastItem: Equatable {
    let id: UUID
    let message: String
    let kind: StatusToastKind

    init(id: UUID = UUID(), message: String, kind: StatusToastKind) {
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

    private(set) var current: SettingsToastItem?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    @discardableResult
    func show(_ message: String, kind: StatusToastKind = .neutral, duration: Duration? = nil) -> UUID {
        dismissTask?.cancel()
        dismissTask = nil
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            current = nil
            return UUID()
        }
        let item = SettingsToastItem(message: trimmed, kind: kind)
        current = item
        if kind != .loading {
            let timeout = duration ?? (kind == .error ? Self.errorDuration : Self.defaultDuration)
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, self?.current?.id == item.id else { return }
                self?.current = nil
                self?.dismissTask = nil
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
        current = nil
    }

    func dismissNonLoading() {
        guard current?.kind != .loading else { return }
        dismiss()
    }
}

/// Compact feedback in its own opaque window above the launcher or clipboard,
/// or as a floating top overlay in the AI chat and Settings windows.
struct ClipboardStatusToast: View {
    static let cornerRadius: CGFloat = 12
    let message: String
    var kind: StatusToastKind = .neutral
    var lineLimit: Int? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            leadingIndicator
            Text(message)
                .textStyle(.resultPrimary)
                .lineLimit(lineLimit)
                .multilineTextAlignment(kind == .error ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(ThemeColor.kText)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(ThemeColor.kBackground.color(for: scheme, opaque: true),
                    in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(ThemeColor.kBorder, lineWidth: 1)
        }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch kind {
        case .neutral:
            if message == NSLocalizedString("已复制", comment: "") {
                Image(mingCute: "checkmark", size: 12)
                    .accessibilityHidden(true)
            }
        case .success:
            Image(mingCute: "checkmark", size: 12)
                .foregroundStyle(ThemeColor.kTextPositive)
                .accessibilityHidden(true)
        case .error:
            Image(mingCute: "warning", size: 14)
                .foregroundStyle(ThemeColor.kTextNegative)
                .accessibilityHidden(true)
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
        }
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
                ClipboardStatusToast(message: toast.message, kind: toast.kind, lineLimit: 4)
                    .background(SettingsToastFrameProbe().allowsHitTesting(false))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.36 : 0.14), radius: 14, x: 0, y: 4)
                    .accessibilityElement(children: .combine)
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
        .allowsHitTesting(false)
        .animation(
            reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.86),
            value: toast
        )
    }
}

private struct SettingsToastFrameProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = PassiveProbeView()
        view.setAccessibilityIdentifier("settings-status-toast-surface")
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class PassiveProbeView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
