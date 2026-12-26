import Contracts
import SwiftUI
import Theme

/// The renderer, never a caller, owns glyphs, their size and the fallback tile.
enum ChatCardIcon: View {
    case dataSource(DataSourceID)
    case fallbackSymbol

    var body: some View {
        switch self {
        case .dataSource(let source): DataSourceIcon(source: source)
        case .fallbackSymbol: DataSourceIcon(source: nil)
        }
    }
}

enum ChatCardHeaderTrailing: View {
    case none
    case copyIcon(action: () -> Bool, tooltip: String)
    case badge(String)
    case remainingCount(Int)
    case metadata(String)

    fileprivate var spacing: CGFloat {
        if case .none = self { return 0 }
        return 8
    }

    var body: some View {
        switch self {
        case .none:
            EmptyView()
        case .copyIcon(let action, let tooltip):
            ChatRichBlockActionBar(copyHelp: tooltip, onCopy: action)
        case .remainingCount(let count):
            Text(String(format: NSLocalizedString("还有 %d 项", comment: ""), count))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .lineLimit(1)
        case .badge(let label):
            SettingsStatusBadge(title: label)
        case .metadata(let label):
            Text(label)
                .font(.system(size: 14))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .lineLimit(1)
                .fixedSize()
                .frame(minHeight: ChatCardTokens.bodyLineHeight, alignment: .trailing)
        }
    }
}

struct ChatCardHeader: View {
    let title: String
    var subtitle: String? = nil
    var isFileName = false
    var subdued = false
    var icon: ChatCardIcon? = nil
    var trailing: ChatCardHeaderTrailing = .none

    var body: some View {
        HStack(spacing: isFileName ? 20 : ChatCardTokens.headerIconTitleSpacing) {
            if let icon {
                icon.frame(width: ChatCardTokens.headerIconSize, height: ChatCardTokens.headerIconSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if isFileName {
                        Text(title).fileNameLineLimit(1)
                    } else {
                        Text(title).lineLimit(1)
                    }
                }
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(subdued ? ThemeColor.kTextSubtle : ThemeColor.kText)
                .frame(maxWidth: isFileName ? .infinity : nil, minHeight: ChatCardTokens.bodyLineHeight, alignment: .leading)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                }
            }
            if !isFileName { Spacer(minLength: trailing.spacing) }
            trailing
        }
    }
}

/// Keep details flush with the title area. Approval values can contain a custom diff or time grid.
struct ChatCardDetailList<Content: View>: View {
    var spacing = ChatCardTokens.fieldSpacing
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
    }
}

struct ChatCardDetailRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let limit: Int
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        let visible = items.prefix(max(0, limit))
        ForEach(visible, content: row)
        if items.count > visible.count {
            Text(CoreLocalization.format("另外还有 %d 条", items.count - visible.count))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .lineLimit(1)
                .padding(.leading, 12)
        }
    }
}

struct ChatCardDetailRow<Value: View>: View {
    var label: String?
    @ViewBuilder let value: () -> Value

    var body: some View {
        VStack(alignment: .leading, spacing: ChatCardTokens.detailSpacing) {
            if let label, !label.isEmpty {
                Text(label)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChatCardDetailHeading: View {
    let text: String
    var lines: Int? = 2

    var body: some View {
        Text(text)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(ThemeColor.kText)
            .lineSpacing(4)
            .lineLimit(lines)
            .frame(maxWidth: .infinity, minHeight: lines == nil ? nil : ChatCardTokens.headingLineHeight, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct ChatCardDetailText: View {
    let text: String
    var isFileName = false
    var lines: Int? = nil

    var body: some View {
        Group {
            if isFileName {
                Text(text).fileNameLineLimit(lines ?? 1)
            } else {
                Text(text).lineLimit(lines)
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kTextSubtlest)
        .lineSpacing(5)
        .frame(maxWidth: .infinity, minHeight: lines == nil ? nil : ChatCardTokens.bodyLineHeight, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ChatCardPreviewFrame<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            SolidWindowPalette.generatedFilePreviewFill(scheme)
            content()
                .frame(maxWidth: .infinity, minHeight: ChatCardTokens.previewHeight,
                       maxHeight: ChatCardTokens.previewHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity)
        .frame(height: ChatCardTokens.previewHeight)
        .clipShape(RoundedRectangle(cornerRadius: ChatCardTokens.previewCornerRadius, style: .continuous))
        .mask(LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black, location: 0.54),
            .init(color: .black.opacity(0.72), location: 0.74),
            .init(color: .black.opacity(0.24), location: 0.90),
            .init(color: .clear, location: 1)
        ], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }
}

struct ChatCardProperty: View {
    let label: String
    let text: String
    var isFileName = false

    var body: some View {
        ChatCardDetailRow(label: label) {
            ChatCardDetailText(text: text, isFileName: isFileName, lines: 2)
        }
    }
}

struct ChatCardEntryList<Item: Identifiable, Row: View>: View {
    let title: String
    let items: [Item]
    var limit = ChatCardTokens.entryLimit
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ChatCardDetailList(spacing: ChatCardTokens.actionSpacing) {
            if !title.isEmpty { ChatCardDetailHeading(text: title) }
            ChatCardDetailList(spacing: ChatCardTokens.entrySpacing) {
                ChatCardDetailRows(items: items, limit: limit, row: row)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ChatCardBullet: View {
    let text: String

    var body: some View {
        if !text.isEmpty {
            HStack(alignment: .top, spacing: ChatCardTokens.entrySpacing) {
                Text("·").font(.system(size: 14, weight: .semibold))
                Text(text)
                    .font(.system(size: 14))
                    .lineSpacing(ChatCardTokens.detailSpacing)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(ThemeColor.kTextSubtlest)
        }
    }
}
