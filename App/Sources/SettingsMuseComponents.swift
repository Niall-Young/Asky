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
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ThemeColor.kInteractionHover)
                .padding(.horizontal, -10)
                .padding(.vertical, -7)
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
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ThemeColor.kInteractionHover)
                .padding(.horizontal, -10)
                .padding(.vertical, -7)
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

/// Clean breadcrumb / back header shown at the top of a drilled-in Settings sub-page.
struct SettingsSubpageHeader<Trailing: View>: View {
    let parentTitle: String
    let title: String
    let onBack: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @State private var backHovered = false
    @Environment(\.colorScheme) private var scheme

    init(
        parentTitle: String,
        title: String,
        onBack: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.parentTitle = parentTitle
        self.title = title
        self.onBack = onBack
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onBack) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Text(parentTitle)
                        .font(.system(size: 13.5, weight: .medium))
                }
                .foregroundStyle(ThemeColor.kTextSubtle)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ThemeColor.kInteractionHover)
                        .opacity(backHovered ? 1 : 0)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { backHovered = $0 }
            .accessibilityLabel(NSLocalizedString("返回", comment: "") + " " + parentTitle)

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .accessibilityHidden(true)

            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)

            Spacer(minLength: 12)

            trailing()
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

extension SettingsSubpageHeader where Trailing == EmptyView {
    init(parentTitle: String, title: String, onBack: @escaping () -> Void) {
        self.init(parentTitle: parentTitle, title: title, onBack: onBack) { EmptyView() }
    }
}

/// Container that hosts a root Settings page and smoothly drills down into a sub-page.
struct SettingsSubpageContainer<Route: Equatable, Root: View, Detail: View>: View {
    @Binding var route: Route?
    @ViewBuilder var root: () -> Root
    @ViewBuilder var detail: (Route) -> Detail

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    }
}
