import Contracts
import SwiftUI
import Theme

struct ChatCardRouteList: View {
    let headline: String
    let rows: [ToolResultCard.DetailRow]
    let segments: (String?) -> [String]

    var body: some View {
        ChatCardDetailList(spacing: 12) {
            routeHeadline

            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(row.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: ChatCardTokens.bodyLineHeight, alignment: .leading)

                        let segments = segments(row.subtitle)
                        if !segments.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                                    if index > 0 {
                                        Rectangle().fill(ThemeColor("borderPrimary")).frame(width: 1, height: 12)
                                    }
                                    Text(segment)
                                        .font(.system(size: 14, weight: .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(ThemeColor.kTextSubtlest)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.88)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(height: ChatCardTokens.bodyLineHeight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let trailing = row.trailing, !trailing.isEmpty {
                        Text(trailing)
                            .font(.system(size: 14, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(height: ChatCardTokens.bodyLineHeight)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var routeHeadline: some View {
        let components = headline.components(separatedBy: " → ")
        if components.count == 2 {
            HStack(spacing: 8) {
                Text(components[0])
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(NSLocalizedString("至", comment: ""))
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(components[1])
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .frame(height: ChatCardTokens.headingLineHeight)
        } else if !headline.isEmpty {
            ChatCardDetailHeading(text: headline)
        }
    }
}
