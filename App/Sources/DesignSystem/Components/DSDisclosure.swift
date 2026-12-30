import SwiftUI

struct DSDisclosureTitle: View {
    let title: String
    var icon: LauncherFunctionIcon.Kind?
    @Binding var expanded: Bool
    var fillsRow = false
    var detail: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let toggle = {
            withAnimation(reduceMotion ? nil : DSSizing.disclosure) { expanded.toggle() }
        }
        Button(action: toggle) {
            HStack(spacing: DSSpacing.sm) {
                HStack(spacing: DSSpacing.sm) {
                    if let icon {
                        LauncherFunctionIcon(kind: icon).frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                            .accessibilityHidden(true)
                    }
                    DSLabel(title).dsTextStyle(icon == nil ? .cellTitle : .body).lineLimit(1)
                    Image(mingCute: "chevron.right", size: DSSizing.glyph)
                        .foregroundStyle(DSColor.Icon.secondary).rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(height: DSSizing.buttonHeight)
                .background {
                    DSRadius.shape(DSRadius.sm).fill(expanded ? DSColor.Surface.controlFill : DSColor.Border.none)
                        .padding(.horizontal, -DSSpacing.xs)
                }
                if fillsRow { Spacer(minLength: DSSpacing.none) }
                if let detail { DSLabel(detail).dsTextStyle(.subheadline, color: DSColor.Text.tertiary) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.pressless).dsControlFocus()
        .dsActionProbe(title, action: toggle).help(title)
    }
}

// Keep children at their natural height. Only the clipped viewport changes,
// so the next row follows its lower edge without moving the editor's baseline.
struct DSRevealLayout: Layout {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * min(1, max(0, progress)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: .init(width: bounds.width, height: nil))
    }
}

struct DSDisclosureContent<Content: View>: View {
    let expanded: Bool
    let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented: Bool
    @State private var mounted: Bool

    init(expanded: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.expanded = expanded
        self.content = content
        _presented = State(initialValue: expanded)
        _mounted = State(initialValue: expanded)
    }

    var body: some View {
        // A conditional transition removes the child's layout space at the start
        // of collapse. Keep it mounted until the animated height reaches zero.
        DSRevealLayout(progress: presented ? 1 : 0) {
            if mounted {
                VStack(alignment: .leading, spacing: DSSpacing.none, content: content)
                    .transition(.identity)
            }
        }
        .clipped().opacity(presented ? 1 : 0)
        .allowsHitTesting(expanded).accessibilityHidden(!expanded)
        .onChange(of: expanded) { _, open in
            if open { mounted = true }
            withAnimation(reduceMotion ? nil : DSSizing.disclosure, completionCriteria: .removed) {
                presented = open
            } completion: {
                if !presented { mounted = false }
            }
        }
    }
}

struct DSDisclosureCell<Content: View>: View {
    let title: String
    var detail: String?
    @Binding var expanded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.none) {
            DSDisclosureTitle(title: title, expanded: $expanded, fillsRow: true, detail: detail)
                .padding(.horizontal, DSSpacing.lg).frame(height: DSSizing.cellSingleHeight)
            DSDisclosureContent(expanded: expanded, content: content)
                .transformPreference(DSRowBounds.self) { $0.removeAll() }
        }.dsRowBoundary().dsMetrics()
    }
}
