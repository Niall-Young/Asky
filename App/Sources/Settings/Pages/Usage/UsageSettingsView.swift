import Combine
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
    @State private var metric = UsageSnapshot.Activity.total

    var body: some View {
        let snapshot = records.map { UsageSnapshot(records: $0, period: period, page: page, activity: metric) }
        SettingsPageScaffold(tab: .usage, share: snapshot.map { value in
            { ChatShareWindowController.shared.show(usage: value, colorScheme: scheme) }
        }) {
            SettingsPageScrollView {
                let layout = snapshot ?? UsageSnapshot(records: [], period: period, page: page, activity: metric)
                VStack(spacing: DSSpacing.sectionGap) {
                    summary(layout)
                    activity(layout)
                }
                .opacity(snapshot == nil ? 0 : 1)
                .allowsHitTesting(snapshot != nil).accessibilityHidden(snapshot == nil)
                .overlay(alignment: .top) {
                    DSActivitySlot(busy: snapshot == nil && !failed)
                    if failed {
                        DSFormCardBlock {
                            DSCell(title: L10n.text("无法读取使用情况")) {
                                DSButton(title: L10n.text("重试")) {
                                    failed = false
                                    revision += 1
                                }
                            }
                        }
                    }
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
        let numbers = UsageNumbers(snapshot: snapshot)
        let periods = UsagePeriod.allCases
        let activities = UsageSnapshot.Activity.allCases
        return DSMetricOverviewBlock(
            title: L10n.text("使用统计"),
            period: Binding(get: { period.title }, set: { title in
                if let value = periods.first(where: { $0.title == title }) { period = value }
            }),
            periods: periods.map(\.title),
            tab: Binding(get: { metric.title }, set: { title in
                if let value = activities.first(where: { $0.title == title }) { metric = value }
            }),
            tabs: activities.map(\.title),
            metrics: numbers.values.map { .init(title: $0.label, value: $0.count.display) }
        )
        // The overview renders compact numbers. Keep the exact values accessible
        // and attach hover targets to the card only, leaving both controls live.
        .overlay(alignment: .bottom) {
            HStack(spacing: DSSpacing.none) {
                ForEach(numbers.values, id: \.label) { entry in
                    DSColor.Border.none
                        .modifier(UsageCountTooltip(label: entry.label,
                            exact: entry.count.display == entry.count.exact ? nil : entry.count.exact))
                }
            }
            .frame(height: DSSizing.metricHeight)
        }
        .accessibilityRepresentation {
            VStack {
                DSSelect(selection: $period, options: periods.map { ($0, $0.title) })
                DSSegmentedControl(selection: $metric, options: activities.map { ($0, $0.title) })
                numbers
            }
        }
    }

    private func activity(_ snapshot: UsageSnapshot) -> some View {
        DSFormCardBlock(heading: snapshot.activityHeading) {
            VStack(spacing: DSSpacing.md) {
                UsageGrid(snapshot: snapshot)
                HStack(spacing: DSSpacing.xs) {
                    DSButton(title: L10n.text("前 20 周"), style: .iconOnly, icon: "chevron.left") { page += 1 }
                        .disabled(!snapshot.canGoBack)
                    DSButton(title: L10n.text("后 20 周"), style: .iconOnly, icon: "chevron.right") { page -= 1 }
                        .disabled(page == 0)
                    DSLabel(snapshot.range).dsTextStyle(.subheadline, color: DSColor.Text.secondary)
                        .lineLimit(1)
                    Spacer()
                    UsageLegend()
                }
            }
            .padding(DSSpacing.lg)
        }
    }
}

extension UsageSnapshot {
    var activityHeading: String {
        switch activity {
        case .total: L10n.text("每日使用量")
        case .launcher: L10n.text("启动器呼出次数")
        case .questions: L10n.text("AI 提问次数")
        }
    }
}

struct UsageNumbers: View {
    static let countFont = DSTypography.Token.metricValue.font
    let snapshot: UsageSnapshot

    var values: [(label: String, count: UsageCount)] {
        [(L10n.text("启动器呼出次数"), UsageCount(snapshot.launches)),
         (L10n.text("AI 提问次数"), UsageCount(snapshot.questions)),
         (L10n.text("活跃天数"), UsageCount(snapshot.activeDays))]
    }

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            ForEach(values, id: \.label) { entry in
                if entry.label != values.first?.label { Divider() }
                VStack(spacing: DSSpacing.xs) {
                    DSLabel(entry.label).dsTextStyle(.caption, color: DSColor.Text.tertiary)
                    DSLabel(entry.count.display).dsTextStyle(.metricValue)
                        .monospacedDigit().minimumScaleFactor(0.6)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(entry.label)
                .accessibilityValue(entry.count.exact)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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
        HStack(spacing: DSSpacing.xs) {
            DSLabel(L10n.text("少")).dsTextStyle(.subheadline, color: DSColor.Text.secondary)
            ForEach(0..<5) { level in
                DSRadius.shape(DSRadius.xs)
                    .fill(UsagePalette.color(level, scheme: scheme))
                    .frame(width: 11, height: 11)
            }
            DSLabel(L10n.text("多")).dsTextStyle(.subheadline, color: DSColor.Text.secondary)
        }
    }
}

struct UsageGrid: View {
    let snapshot: UsageSnapshot
    var interactive = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: DSSpacing.sm) {
            GeometryReader { proxy in
                let pitch = proxy.size.width / CGFloat(UsageSnapshot.weeks)
                ForEach(0..<UsageSnapshot.weeks, id: \.self) { week in
                    let date = snapshot.days[week * 7].date
                    let start = snapshot.calendar.component(.day, from: date) <= 7
                    if start || (week == 0 && snapshot.calendar.component(.day, from: date) <= 14) {
                        DSLabel(date.formatted(.dateTime.month(.abbreviated)))
                            .dsTextStyle(.control, color: DSColor.Text.secondary)
                            .fixedSize()
                            .offset(x: min(CGFloat(week) * pitch, proxy.size.width - 36))
                    }
                }
            }
            .frame(height: DSTypography.Token.control.lineHeight)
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
                                    DSColor.Border.none.frame(width: size, height: size)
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
        let tile = DSRadius.shape(DSRadius.xs)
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

extension UsageDay {
    var usageTooltip: TooltipBubble {
        TooltipBubble(text: date.formatted(date: .long, time: .omitted), metrics: usageMetrics)
    }
}

#if DEBUG
extension EnvironmentValues {
    @Entry var previewUsageDay: Date? = nil
}
#endif

private struct UsageDayTooltip: ViewModifier {
    let day: UsageDay
    @State private var hovering = false
    #if DEBUG
    @Environment(\.previewUsageDay) private var previewUsageDay
    #endif

    private var showTooltip: Bool {
        #if DEBUG
        if day.date == previewUsageDay { return true }
        #endif
        return hovering
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .settingsTooltipBubble(showTooltip ? day.usageTooltip : nil)
    }
}
