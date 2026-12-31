import SwiftUI
import Theme

struct UsageShareContent: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            HStack(spacing: DSSpacing.sm) {
                Image("AskyLogo").resizable().scaledToFit().frame(width: DSSpacing.xxl, height: DSSpacing.xxl)
                DSLabel("Asky").dsTextStyle(.pageTitle)
            }
            HStack {
                DSLabel(L10n.text("我的使用情况")).dsTextStyle(.heroTitle)
                Spacer()
                DSLabel(snapshot.period.title).dsTextStyle(.body, color: DSColor.Text.secondary)
            }
            UsageNumbers(snapshot: snapshot)
            Divider()
            HStack {
                DSLabel(snapshot.activityHeading).dsTextStyle(.cellTitle)
                Spacer()
                DSLabel(snapshot.range).dsTextStyle(.subheadline, color: DSColor.Text.secondary)
            }
            UsageGrid(snapshot: snapshot, interactive: false)
            UsageLegend()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
