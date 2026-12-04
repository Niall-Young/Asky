import AppKit
import SwiftUI
import Theme

// MARK: - Muse-style Action & Navigation Rows

enum SettingsActionTone {
    case accent
    case destructive
    case standard

    func color(for scheme: ColorScheme) -> Color {
        switch self {
        case .accent:
            scheme == .dark
                ? Color(.sRGB, red: 0.25, green: 0.61, blue: 1.0, opacity: 1)
                : Color(.sRGB, red: 0.0, green: 0.48, blue: 1.0, opacity: 1)
        case .destructive:
            ThemeColor.kTextNegative.color(for: scheme)
        case .standard:
            ThemeColor.kText.color(for: scheme)
        }
    }
}

/// Muse-style drill-down row with subtle inner hover pill, optional leading icon,
/// trailing status value, and chevron indicator for multi-level Settings navigation.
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

/// Full-width clickable action row inside a grouped card (e.g. "添加文件夹" or destructive "清空对话历史").
struct SettingsActionRow: View {
    let title: String
    var tone: SettingsActionTone = .accent
    var systemImage: String? = nil
    var isLoading: Bool = false
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 14, weight: .regular))
                Spacer(minLength: 12)
                if isLoading {
                    ProgressView().controlSize(.small)
                }
            }
            .foregroundStyle(tone.color(for: scheme).opacity(enabled ? 1 : 0.42))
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

/// Muse-style inline trailing link action (e.g. "在“系统设置”中管理").
struct SettingsLinkButton: View {
    let title: String
    var tone: SettingsActionTone = .accent
    let action: () -> Void

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(tone.color(for: scheme).opacity(enabled ? (hovered ? 0.78 : 1) : 0.42))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// Muse-style top privacy / context banner row inside a card.
struct SettingsInfoBanner: View {
    let systemImage: String
    let title: String
    let message: String
    var linkTitle: String? = nil
    var linkAction: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .frame(width: 24, height: 24)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText)
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
                if let linkTitle, let linkAction {
                    SettingsLinkButton(title: linkTitle, action: linkAction)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Multi-Level Sub-Page Bar

/// Native trailing action button displayed in the Settings window toolbar for a drilled-in sub-page.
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

/// Registers a drilled-in Settings sub-page with the window toolbar (native circular back button + title).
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
                SettingsLinkButton(title: trailingAction.title, action: trailingAction.action)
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
