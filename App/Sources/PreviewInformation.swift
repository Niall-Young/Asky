import SwiftUI
import Theme

/// Shared right-hand detail layout for two-column launcher and clipboard panels.
/// Keeps the upper preview stage at a fixed height so additional metadata rows below
/// scroll independently instead of squeezing the preview.
struct PreviewDetailPane<Preview: View, Metadata: View>: View {
    /// Fixed height of the upper preview stage in a standard 480 pt shell (`360 pt` detail pane).
    static var previewStageHeight: CGFloat { 160 }
    static var dividerGap: CGFloat { GlassWindowLayout.contentInset }
    static var metadataTopPadding: CGFloat { 14 }
    static var metadataBottomPadding: CGFloat { 12 }
    /// Reserve space below the divider on unusually short screens.
    private static var minimumMetadataHeight: CGFloat { 112 }

    let showsMetadata: Bool
    @ViewBuilder let preview: () -> Preview
    @ViewBuilder let metadata: () -> Metadata

    init(showsMetadata: Bool = true,
         @ViewBuilder preview: @escaping () -> Preview,
         @ViewBuilder metadata: @escaping () -> Metadata) {
        self.showsMetadata = showsMetadata
        self.preview = preview
        self.metadata = metadata
    }

    static func resolvedPreviewStageHeight(forAvailableHeight height: CGFloat) -> CGFloat {
        let chrome = GlassWindowLayout.contentInset + dividerGap + 1
        let maxPreview = max(0, height - chrome - minimumMetadataHeight)
        return min(previewStageHeight, maxPreview)
    }

    var body: some View {
        if showsMetadata {
            GeometryReader { geometry in
                let stageHeight = Self.resolvedPreviewStageHeight(forAvailableHeight: geometry.size.height)
                VStack(spacing: 0) {
                    preview()
                        .frame(maxWidth: .infinity)
                        .frame(height: stageHeight)
                        .padding(.top, GlassWindowLayout.contentInset)
                        .padding(.bottom, Self.dividerGap)
                    Rectangle()
                        .fill(ThemeColor.kBorder)
                        .frame(height: 1)
                        .padding(.horizontal, GlassWindowLayout.contentInset)
                    // The stage ends at the divider. Only metadata continues under the actions.
                    LauncherScrollView(headerHeight: 0, footerHeight: LauncherLayout.actionBarHeight) {
                        metadata()
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.top, Self.metadataTopPadding)
                            .padding(.bottom, Self.metadataBottomPadding + LauncherLayout.actionBarHeight)
                    }
                    .padding(.bottom, -LauncherLayout.actionBarHeight)
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            preview()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, GlassWindowLayout.contentInset)
        }
    }
}

/// Two-column information below a preview.
struct PreviewInformation: View {
    struct Row {
        let label: String
        let value: AnyView

        init(_ label: String, @ViewBuilder value: () -> some View) {
            self.label = label
            self.value = AnyView(value())
        }
    }

    private let rows: [Row]
    private let labelWidth: CGFloat?

    init(rows: [Row], labelWidth: CGFloat? = nil) {
        self.rows = rows
        self.labelWidth = labelWidth
    }

    init(_ rows: Row?...) {
        self.init(rows: rows.compactMap { $0 })
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                HStack(spacing: 24) {
                    if let labelWidth {
                        Text(row.label).lineLimit(1).frame(width: labelWidth, alignment: .leading).help(row.label)
                    } else {
                        Text(row.label).fixedSize(horizontal: true, vertical: false)
                    }
                    row.value
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .background {
                    if !index.isMultiple(of: 2) {
                        // Extend into the gaps without moving the text or resizing the preview.
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(ThemeColor.kBackgroundNeutral.opacity(0.65))
                            .padding(.horizontal, -LauncherLayout.rowHorizontalPadding)
                            .padding(.vertical, -6)
                    }
                }
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kTextSubtlest)
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }
}
