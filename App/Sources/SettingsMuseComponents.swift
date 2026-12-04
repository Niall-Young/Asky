import AppKit
import SwiftUI
import Theme

// MARK: - Drill-Down Navigation Row

/// Drill-down row with subtle hover fill, optional leading icon, trailing value, and chevron indicator.
struct SettingsNavigationRow<Leading: View>: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var showChevron: Bool = true
    var action: () -> Void
    @ViewBuilder var leading: () -> Leading

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        showChevron: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.showChevron = showChevron
        self.action = action
        self.leading = leading
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                leading()
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14))
                        .foregroundStyle(enabled ? ThemeColor.kText.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme))
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                if let value, !value.isEmpty {
                    Text(value)
                        .font(.system(size: 13.5))
                        .foregroundStyle(enabled ? ThemeColor.kTextSubtle.color(for: scheme) : ThemeColor.kTextSubtlest.color(for: scheme))
                        .lineLimit(1)
                }
                if showChevron && enabled {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            Rectangle()
                .fill(ThemeColor.kInteractionHover)
                .padding(.horizontal, -16)
                .padding(.vertical, -12)
                .opacity(hovered && enabled ? 1 : 0)
                .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
    }
}

extension SettingsNavigationRow where Leading == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        showChevron: Bool = true,
        action: @escaping () -> Void
    ) {
        self.init(title, subtitle: subtitle, value: value, showChevron: showChevron, action: action) {
            EmptyView()
        }
    }
}

// MARK: - Multi-Level Sub-Page Bar

/// Trailing action button displayed in the Settings window toolbar for a drilled-in sub-page.
struct SettingsSubpageTrailingAction {
    let title: String
    var isDisabled: Bool = false
    let action: () -> Void
}

/// Coordinates drilled-in sub-page title, back button, and trailing action with the Settings window toolbar.
@Observable
@MainActor
final class SettingsSubpageChrome {
    struct Entry {
        let token: UUID
        let title: String
        let onBack: () -> Void
        let trailingAction: SettingsSubpageTrailingAction?
    }

    private(set) var current: Entry?
    private(set) var resetCount = 0
    var onChange: (() -> Void)?

    func set(
        token: UUID,
        title: String,
        onBack: @escaping () -> Void,
        trailingAction: SettingsSubpageTrailingAction? = nil
    ) {
        current = Entry(token: token, title: title, onBack: onBack, trailingAction: trailingAction)
        onChange?()
    }

    func clear(token: UUID) {
        guard current?.token == token else { return }
        current = nil
        onChange?()
    }

    func popToRoot() {
        resetCount += 1
        if current != nil {
            current = nil
            onChange?()
        }
    }
}

/// Registers a drilled-in Settings sub-page with the window toolbar (circular back button + title).
/// Falls back to an inline single-row header only when rendered outside `SettingsWindow`.
struct SettingsSubpageHeader: View {
    let title: String
    let refreshKey: AnyHashable
    let onBack: () -> Void
    let trailingAction: SettingsSubpageTrailingAction?

    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?
    @State private var token = UUID()
    @State private var backHovered = false

    init(
        title: String,
        refreshKey: AnyHashable = 0,
        onBack: @escaping () -> Void,
        trailingAction: SettingsSubpageTrailingAction? = nil
    ) {
        self.title = title
        self.refreshKey = refreshKey
        self.onBack = onBack
        self.trailingAction = trailingAction
    }

    var body: some View {
        Group {
            if chrome != nil {
                Color.clear
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            } else {
                inlineFallback
            }
        }
        .onAppear(perform: publish)
        .onChange(of: title) { _, _ in publish() }
        .onChange(of: refreshKey) { _, _ in publish() }
        .onDisappear { chrome?.clear(token: token) }
    }

    private func publish() {
        chrome?.set(token: token, title: title, onBack: onBack, trailingAction: trailingAction)
    }

    private var inlineFallback: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                Image(nsImage: MingCute.image("chevron.left", size: 13))
                    .foregroundStyle(ThemeColor.kText)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(ThemeColor.kInteractionHover)
                            .opacity(backHovered ? 1 : 0.65)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { backHovered = $0 }
            .accessibilityLabel(NSLocalizedString("返回", comment: ""))

            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)

            Spacer(minLength: 12)

            if let trailingAction {
                SettingsButton(trailingAction.title, action: trailingAction.action)
                    .disabled(trailingAction.isDisabled)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

/// Container that hosts a root Settings page and smoothly drills down into a sub-page.
struct SettingsSubpageContainer<Route: Equatable, Root: View, Detail: View>: View {
    @Binding var route: Route?
    @ViewBuilder var root: () -> Root
    @ViewBuilder var detail: (Route) -> Detail

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SettingsSubpageChrome.self) private var chrome: SettingsSubpageChrome?

    var body: some View {
        ZStack {
            if let activeRoute = route {
                detail(activeRoute)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
            } else {
                root()
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: route)
        .onChange(of: chrome?.resetCount ?? 0) { _, _ in
            if route != nil {
                route = nil
            }
        }
    }
}
