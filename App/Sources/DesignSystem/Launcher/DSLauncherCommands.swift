import SwiftUI
import Theme

struct LauncherSelectionMotion {
    let namespace: Namespace.ID
    let listID: Int
}

extension EnvironmentValues {
    // Opt in only for scripted browsing. Live keyboard selection stays immediate.
    @Entry var launcherSelectionMotion: LauncherSelectionMotion?
}

struct DSLauncherSelectionBackground: View {
    @Environment(\.launcherSelectionMotion) private var motion
    let selected: Bool
    var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let fill = DSRadius.shape(DSRadius.launcherRow)
            .fill(DSColor.Launcher.row(selected: selected, hovered: hovered, enabled: enabled))
            .allowsHitTesting(false)
        if let motion {
            if selected {
                fill.matchedGeometryEffect(id: motion.listID, in: motion.namespace).transition(.identity)
            }
        } else {
            fill
        }
    }
}

struct DSLauncherCommandBar<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let input: LauncherSearchField
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: DSLauncherSizing.iconGap) {
            leading.frame(width: DSLauncherSizing.icon, height: DSLauncherSizing.icon)
            input.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
            trailing
        }
        .padding(.horizontal, DSLauncherSizing.contentRailInset)
        .frame(height: DSLauncherSizing.search)
        // Keep the gaps transparent to the caller's WindowSnapDragArea.
        // A full-bar content shape here intercepts hits before the background.
        .dsMetrics()
    }
}

struct DSLauncherSectionHeader: View {
    let title: String
    var isFirst = true
    var detail: String?

    var body: some View {
        let top = isFirst ? DSLauncherSizing.firstSectionTopGap : DSLauncherSizing.sectionTopGap
        HStack(spacing: DSSpacing.md) {
            DSLabel(title).dsTextStyle(DSLauncherSizing.sectionType, color: DSColor.Text.secondary)
            if let detail {
                DSLabel(detail).dsTextStyle(DSLauncherSizing.sectionType, color: DSColor.Text.tertiary)
            }
        }
        .lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DSLauncherSizing.rowInnerHorizontalPadding)
        .padding(.top, top - DSLauncherSizing.sectionHalfLeading)
        .padding(.bottom, DSLauncherSizing.sectionToFirstRowGap - DSLauncherSizing.sectionHalfLeading)
        .dsMetrics()
    }
}

struct DSLauncherAccessoryCluster<Content: View>: View {
    var alignment: VerticalAlignment = .center
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: alignment, spacing: DSLauncherSizing.accessoryGap) { content }
            .layoutPriority(2)
    }
}

struct DSLauncherAlias: View {
    let text: String
    var emphasized = false

    var body: some View {
        DSLabel(text).font(DSLauncherType.tag.font).foregroundStyle(DSColor.Text.secondary)
            .padding(.horizontal, DSLauncherSizing.aliasInset)
            .launcherMicroLabel(height: DSLauncherSizing.compactKey)
            .background(emphasized ? DSColor.Launcher.selectedAlias : DSColor.Launcher.alias,
                        in: DSRadius.shape(DSRadius.sm))
    }
}

extension View {
    func launcherRowIcon() -> some View {
        environment(\.launcherCommandIconScale, DSLauncherSizing.rowIcon / LauncherIconTile.size)
            .frame(width: DSLauncherSizing.rowIcon, height: DSLauncherSizing.rowIcon)
    }
}

/// The caller owns the row ID, activation, pointer eligibility and scroll target.
struct DSLauncherCommandRow<Content: View>: View {
    let selected: Bool
    var hovered = false
    var height = DSLauncherSizing.row
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, DSLauncherSizing.rowInnerHorizontalPadding)
            .frame(height: height)
            .background { DSLauncherSelectionBackground(selected: selected, hovered: hovered) }
            .dsMetrics()
    }
}

struct DSLauncherCommandList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVStack(spacing: DSLauncherSizing.rowSpacing) { content }
    }
}

struct DSLauncherMark: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image("AskyLauncherMark").resizable()
            .frame(width: LauncherLayout.searchIconSize, height: LauncherLayout.searchIconSize)
            .foregroundStyle(ThemeColor.kIconSubtle.color(for: scheme))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct DSLauncherShell<Content: View>: View {
    let height: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DSRadius.launcherWindow, style: .circular)
        content.frame(maxWidth: .infinity).frame(height: height, alignment: .top)
            .foregroundStyle(ThemeColor.kText.color(for: scheme))
            .contentShape(shape).clipShape(shape)
            .windowSurfaceBackground(in: shape)
            .contentShape(shape)
    }
}

extension View {
    func launcherMenus<Panel: View, AppMenu: View>(
        enabled: Bool, presented: Bool, menuActions: @escaping () -> [LauncherAction],
        onMenuFrameChange: @escaping (CGRect) -> Void = { _ in },
        @ViewBuilder panel: @escaping (CGFloat, [LauncherAction]) -> Panel,
        @ViewBuilder appMenu: @escaping (Anchor<CGRect>) -> AppMenu
    ) -> some View {
        return self
            .overlayPreferenceValue(LauncherMoreAnchorKey.self) { anchor in
                GeometryReader { geometry in
                    if enabled, let anchor {
                        let rect = geometry[anchor]
                        let availableHeight = max(32, rect.maxY - 12)
                        let width = LauncherLayout.searchableActionsMenuWidth
                        let actions = presented ? menuActions() : []
                        let height = LauncherMorphingActions.menuHeight(for: actions, availableHeight: availableHeight)
                        let hitRect = CGRect(x: rect.maxX - width, y: geometry.size.height - rect.maxY,
                                             width: width, height: height)
                        let surfaceWidth = presented ? width : rect.width
                        let surfaceHeight = presented ? height : rect.height
                        panel(height, actions)
                            .frame(width: surfaceWidth, height: surfaceHeight, alignment: .bottomTrailing)
                            .position(x: rect.maxX - surfaceWidth / 2, y: rect.maxY - surfaceHeight / 2)
                            .onChange(of: hitRect, initial: true) { _, frame in
                                onMenuFrameChange(frame)
                            }
                    }
                }
            }
            .overlayPreferenceValue(LauncherAppMenuAnchorKey.self) { anchor in
                if enabled, let anchor {
                    appMenu(anchor)
                }
            }
    }
}
