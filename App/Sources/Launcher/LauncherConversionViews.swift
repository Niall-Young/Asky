import SwiftUI
import Theme

/// The input field owns editing and Return still copies the computed result.
struct CalculationView: View {
    let expression: String
    let result: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(expression)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(expression)
            Text(result)
                .font(.system(size: 28, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(result)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeColor.kBackgroundNeutral,
                    in: RoundedRectangle(cornerRadius: LauncherLayout.cardCornerRadius))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(expression) = \(result)")
        .padding(.horizontal, LauncherLayout.inputLeadingPadding)
        .padding(.top, 16)
        .padding(.bottom, 20)
    }
}

/// Units, explicit currencies and explicit time zones share the same read-only two-card layout.
struct ConversionPairView<Source: View, Destination: View>: View {
    var bottomPadding: CGFloat = 20
    @ViewBuilder var source: Source
    @ViewBuilder var destination: Destination

    var body: some View {
        HStack(spacing: 12) {
            source
            Image(mingCute: "arrow.up", size: 16)
                .rotationEffect(.degrees(90))
                .foregroundStyle(ThemeColor.kIcon)
                .accessibilityHidden(true)
            destination
        }
        .padding(.horizontal, LauncherLayout.inputLeadingPadding)
        .padding(.top, 16)
        .padding(.bottom, bottomPadding)
    }
}

struct ConversionValueCard: View {
    let title: String
    var subtitle: String? = nil
    var flag: String? = nil
    var badge: String? = nil
    let amount: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                if let flag {
                    Text(flag).font(.system(size: 22)).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .lineLimit(1)
                    }
                }
                if let badge {
                    Spacer(minLength: 4)
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ThemeColor.kBorder, in: Capsule())
                        .lineLimit(1)
                }
            }
            .frame(height: 34, alignment: .topLeading)
            Text(amount)
                .font(.system(size: 28, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ThemeColor.kBackgroundNeutral,
                    in: RoundedRectangle(cornerRadius: LauncherLayout.cardCornerRadius))
        .accessibilityElement(children: .combine)
    }
}
