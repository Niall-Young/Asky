import SwiftUI
import Theme

struct UsageShareContent: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 8) {
                Image("AskyLogo").resizable().scaledToFit().frame(width: 24, height: 24)
                Text(verbatim: "Asky").font(.system(size: 16, weight: .semibold))
            }
            HStack {
                Text(L10n.text("我的使用情况")).font(.system(size: 20, weight: .semibold))
                Spacer()
                Text(snapshot.period.title).font(.system(size: 13)).foregroundStyle(ThemeColor.kTextSubtle)
            }
            UsageNumbers(snapshot: snapshot)
            Divider()
            HStack {
                Text(L10n.text("每日使用量") + " · " + snapshot.metric.title)
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                Text(snapshot.range).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextSubtle)
            }
            UsageGrid(snapshot: snapshot, interactive: false)
            UsageLegend()
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(ThemeColor.kText)
        .fixedSize(horizontal: false, vertical: true)
    }
}
