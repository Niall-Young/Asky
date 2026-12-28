import Combine
import CoreText
import LocalStore
import SwiftUI
import Theme

struct UsageSettingsView: View {
    let store: LocalStore
    @Environment(\.colorScheme) private var scheme
    @State private var records: [UsageDay]?
    @State private var failed = false
    @State private var revision = 0
    @State private var period = UsagePeriod.all
    @State private var page = 0

    var body: some View {
        let snapshot = records.map { UsageSnapshot(records: $0, period: period, page: page) }
        SettingsPageScaffold(tab: .usage, share: snapshot.map { value in
            { ChatShareWindowController.shared.show(usage: value, colorScheme: scheme) }
        }) {
            SettingsPageScrollView {
                if failed {
                    HStack {
                        Text(L10n.text("无法读取使用情况"))
                        Spacer()
                        SettingsButton(L10n.text("重试")) { revision += 1 }
                    }
                } else if let snapshot {
                    summary(snapshot)
                    activity(snapshot)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .usageDidChange).receive(on: RunLoop.main)) { _ in
            revision += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in revision += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in revision += 1 }
        .task(id: revision) {
            let usage = UsageStore(store.db)
            do {
                let result = try await Task.detached(priority: .userInitiated) { try usage.days() }.value
                guard !Task.isCancelled else { return }
                records = result
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                records = nil
                failed = true
            }
        }
    }

    private func summary(_ snapshot: UsageSnapshot) -> some View {
        VStack(spacing: SettingsMetrics.sectionHeaderSpacing) {
            HStack(spacing: 10) {
                heading(L10n.text("使用统计"))
                Spacer()
                SettingsChoice(selection: $period, options: UsagePeriod.allCases.map { ($0, $0.title) })
                    .fixedSize()
            }
            UsageNumbers(snapshot: snapshot)
                .padding(.vertical, 18)
                .settingsCardSurface()
        }
    }

    private func activity(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
            heading(L10n.text("每日使用量"))
            VStack(spacing: 12) {
                UsageGrid(snapshot: snapshot)
                HStack(spacing: 4) {
                    Button { page += 1 } label: {
                        Image(mingCute: "chevron.left", size: SettingsMetrics.rowActionGlyphSize)
                            .frame(width: SettingsMetrics.rowActionSize, height: SettingsMetrics.rowActionSize)
                            .foregroundStyle(ThemeColor.kIconSubtle)
                            .contentShape(Rectangle())
                    }
                        .buttonStyle(.pressScale)
                        .disabled(!snapshot.canGoBack)
                        .opacity(snapshot.canGoBack ? 1 : 0.35)
                        .accessibilityLabel(L10n.text("前 20 周"))
                    SettingsIconButton(systemImage: "chevron.right") { page -= 1 }
                        .disabled(page == 0)
                        .opacity(page > 0 ? 1 : 0.35)
                        .accessibilityLabel(L10n.text("后 20 周"))
                    Text(snapshot.range).lineLimit(1).minimumScaleFactor(0.75)
                    Spacer()
                    UsageLegend()
                }
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kTextSubtle)
            }
            .padding(SettingsMetrics.rowHorizontalPadding)
            .settingsCardSurface()
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
            .foregroundStyle(ThemeColor.kTextSubtle)
            .padding(.leading, SettingsMetrics.rowHorizontalPadding)
    }
}

struct UsageNumbers: View {
    static let countFont = loadCountFont(in: .main)

    static func loadCountFont(in bundle: Bundle) -> NSFont {
        let size: CGFloat = 42
        guard let url = bundle.url(forResource: "DINish-Bold", withExtension: "ttf", subdirectory: "ThirdParty/DINish"),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else {
            return .systemFont(ofSize: size, weight: .bold)
        }
        // Register once per process. Use the bundled descriptor even if another version is installed.
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    @Environment(\.colorScheme) private var scheme
    let snapshot: UsageSnapshot
    var interactive = true

    var body: some View {
        HStack(spacing: 0) {
            number(L10n.text("启动器呼出次数"), snapshot.launches)
            Divider()
            number(L10n.text("AI 提问次数"), snapshot.questions)
            Divider()
            number(L10n.text("活跃天数"), snapshot.activeDays)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ label: String, _ value: Int) -> some View {
        let ink = ThemeColor.kText.color(for: scheme)
        let count = UsageCount(value)
        return VStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .minimumScaleFactor(0.75)
            Text(verbatim: count.display)
                .font(Font(Self.countFont))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
                .foregroundStyle(LinearGradient(colors: [ink.opacity(0.57), ink],
                                                startPoint: .top, endPoint: .bottom))
                .modifier(UsageCountTooltip(label: label, exact: interactive && count.display != count.exact ? count.exact : nil))
                .accessibilityLabel(Text(verbatim: count.exact))
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct UsageCountTooltip: ViewModifier {
    let label: String
    let exact: String?
    @State private var hovering = false

    func body(content: Content) -> some View {
        if let exact {
            content
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                // Avoid a second native tooltip while the structured bubble is visible.
                .help(hovering ? "" : exact)
                .settingsTooltipBubble(hovering ? TooltipBubble(metrics: [.init(label: label, value: exact)]) : nil)
        } else {
            content
        }
    }
}

private enum UsagePalette {
    static func color(_ level: Int, scheme: ColorScheme) -> Color {
        guard level > 0 else { return ThemeColor.kBackgroundSelected.color(for: scheme) }
        let blue = ThemeColor.kTextLink.color(for: scheme)
        return blue.opacity([0, 0.21, 0.44, 0.71, 1][level])
    }
}

struct UsageLegend: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 4) {
            Text(L10n.text("少"))
            ForEach(0..<5) { level in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(UsagePalette.color(level, scheme: scheme))
                    .frame(width: 11, height: 11)
            }
            Text(L10n.text("多"))
        }
    }
}

struct UsageGrid: View {
    let snapshot: UsageSnapshot
    var interactive = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { proxy in
                let pitch = proxy.size.width / CGFloat(UsageSnapshot.weeks)
                ForEach(0..<UsageSnapshot.weeks, id: \.self) { week in
                    let date = snapshot.days[week * 7].date
                    let start = snapshot.calendar.component(.day, from: date) <= 7
                    if start || (week == 0 && snapshot.calendar.component(.day, from: date) <= 14) {
                        Text(date.formatted(.dateTime.month(.abbreviated)))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .fixedSize()
                            .offset(x: min(CGFloat(week) * pitch, proxy.size.width - 36))
                    }
                }
            }
            .frame(height: 15)
            GeometryReader { proxy in
                let pitch = proxy.size.width / CGFloat(UsageSnapshot.weeks)
                let gap = pitch * 0.20
                let size = pitch - gap
                HStack(spacing: gap) {
                    ForEach(0..<UsageSnapshot.weeks, id: \.self) { week in
                        VStack(spacing: gap) {
                            ForEach(0..<7) { row in
                                let day = snapshot.days[week * 7 + row]
                                if day.date <= snapshot.today {
                                    cell(day, size: size)
                                } else {
                                    Color.clear.frame(width: size, height: size)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .aspectRatio(CGFloat(UsageSnapshot.weeks) / 7, contentMode: .fit)
        }
    }

    @ViewBuilder private func cell(_ day: UsageDay, size: CGFloat) -> some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(UsagePalette.color(snapshot.level(day), scheme: scheme))
            .frame(width: size, height: size)
        if interactive {
            tile.modifier(UsageDayTooltip(day: day))
                .accessibilityLabel(day.date.formatted(date: .long, time: .omitted))
                .accessibilityValue([L10n.text("总数") + " " + day.total.formatted(),
                                     L10n.text("启动器呼出次数") + " " + day.launcher.formatted(),
                                     L10n.text("AI 提问次数") + " " + day.questions.formatted()].joined(separator: "\n"))
        } else {
            tile
        }
    }
}

private struct UsageDayTooltip: ViewModifier {
    let day: UsageDay
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .settingsTooltipBubble(hovering ? TooltipBubble(text: day.date.formatted(date: .long, time: .omitted),
                                                           metrics: day.usageMetrics) : nil)
    }
}
