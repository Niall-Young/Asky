import SwiftUI
import Theme

struct LauncherCalendarSchedule: View {
    let model: LauncherModel
    @Bindable var form: LauncherCalendar
    let now: Date
    @State private var hovered: String?
    @State private var pointerSelection: String?
    @State private var leftTop = false
    @Environment(\.colorScheme) private var scheme
    private let calendar = Calendar.current

    var body: some View {
        let events = form.events
        ScrollViewReader { proxy in
            LauncherScrollView(footerHeight: LauncherLayout.actionBarHeight, origin: "calendar-origin") {
                LazyVStack(spacing: LauncherLayout.rowSpacing) {
                    if let next = form.nextEvent(at: now) {
                        nextUp(next)
                    }
                    CalendarPageButton(form: form, direction: .earlier)
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                        let group = section(event)
                        if index == 0 || section(events[index - 1]) != group {
                            header(group)
                        }
                        row(event, index: index).id(event.id)
                    }
                    CalendarPageButton(form: form, direction: .later)
                }
                .onGeometryChange(for: CalendarDirection?.self) { geometry in
                    guard let visible = geometry.bounds(of: .scrollView) else { return nil }
                    if visible.minY < 0 { return .earlier }
                    if visible.maxY >= geometry.size.height - 2 * LauncherLayout.rowHeight { return .later }
                    return nil
                } action: { edge in
                    // The first layout is already at the top. Wait for a return trip before
                    // fetching previous pages, so opening Calendar stays anchored on today.
                    if edge != .earlier { leftTop = true }
                    if let edge, leftTop, !form.paused.contains(edge) { form.requestPage(edge) }
                }
                .padding(.horizontal, LauncherLayout.listHorizontalPadding)
                .padding(.bottom, LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight)
            }
            .onChange(of: form.selectedEvent?.id, initial: true) { _, id in
                let fromPointer = pointerSelection == id && id != nil
                pointerSelection = nil
                if fromPointer { return }
                if form.selection == 0 { proxy.scrollTo("calendar-origin", anchor: .top) }
                else if let id { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: events.first?.id) { old, _ in
                // Prepending history must keep the previous boundary in view.
                if let old, events.contains(where: { $0.id == old }) {
                    proxy.scrollTo(old, anchor: .center)
                }
            }
        }
    }

    private func tint(_ event: LauncherCalendarEvent) -> Color {
        form.calendars.first { $0.id == event.calendarID }?.tint ?? SnippetTagTint.color(for: event.calendar, scheme: scheme)
    }

    private func nextUp(_ event: LauncherCalendarEvent) -> some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("下一项"))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(ThemeColor.kTextSubtle)
                Text(event.title)
                    .font(.system(size: 18, weight: .semibold)).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if !event.calendar.isEmpty {
                        LauncherTagDot(tag: event.calendar, tint: tint(event))
                            .offset(y: 0.5) // Optically center the ring beside the 13 pt calendar label.
                        Text(event.calendar)
                    }
                    if !event.location.isEmpty {
                        Text(event.location)
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .padding(.leading, event.calendar.isEmpty ? 0 : 6)
                    }
                }
                .font(.system(size: 13)).foregroundStyle(ThemeColor.kTextSubtle).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Text(event.allDay ? shortDate(event.start) : clock(event.start))
                    .font(.system(size: 34, weight: .semibold)).monospacedDigit()
                Text(event.countdown(at: now))
                    .font(.system(size: 13)).foregroundStyle(ThemeColor.kTextSubtle)
            }
            .fixedSize()
        }
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .padding(.top, 6)
        .padding(.bottom, 14)
        .help(event.details)
    }

    private func section(_ event: LauncherCalendarEvent) -> String {
        let day = max(event.start, calendar.startOfDay(for: now))
        if calendar.isDate(day, inSameDayAs: now) { return L10n.text("今天") }
        if day > now, calendar.isDate(day, equalTo: now, toGranularity: .weekOfYear) {
            return L10n.text("本周")
        }
        if let next = calendar.date(byAdding: .weekOfYear, value: 1, to: now),
           calendar.isDate(day, equalTo: next, toGranularity: .weekOfYear) { return L10n.text("下周") }
        return day.formatted(.dateTime.year().month(.wide))
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 12) {
            Text(title).foregroundStyle(ThemeColor.kTextSubtle)
            if title == L10n.text("今天") {
                Text(shortDate(now)).foregroundStyle(ThemeColor.kTextSubtlest)
            }
        }
        .font(LauncherTypography.sectionHeader)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, minHeight: LauncherLayout.sectionHeaderHeight, alignment: .bottomLeading)
    }

    private func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func when(_ event: LauncherCalendarEvent) -> Text {
        let last = event.allDay ? event.end.addingTimeInterval(-1) : event.end
        let today = calendar.isDate(event.start, inSameDayAs: now)
        if event.allDay {
            if !calendar.isDate(event.start, inSameDayAs: last) {
                return Text(shortDate(event.start) + " – " + shortDate(last))
            }
            return Text(today ? L10n.text("全天") : event.start.formatted(.dateTime.weekday().day().month()))
        }
        if today && calendar.isDate(last, inSameDayAs: now) {
            let end = Text(" – " + clock(last)).foregroundColor(ThemeColor.kTextSubtle.color(for: scheme))
            return Text("\(clock(event.start))\(end)")
        }
        return Text(shortDate(event.start) + " " + clock(event.start))
    }

    private func row(_ event: LauncherCalendarEvent, index: Int) -> some View {
        let selected = form.selection == index
        let color = tint(event)
        return HStack(spacing: LauncherLayout.iconSpacing) {
            Circle().fill(color.opacity(0.18)).overlay(Circle().strokeBorder(color, lineWidth: 1.5))
                .frame(width: 22, height: 22)
                .accessibilityLabel(event.calendar)
            when(event).monospacedDigit().minimumScaleFactor(0.8)
                .frame(width: 128, alignment: .leading)
            Text(event.title).frame(maxWidth: .infinity, alignment: .leading)
            if event.recurring {
                Image(mingCute: "arrow.clockwise", size: 16).foregroundStyle(ThemeColor.kIconSubtle)
            }
        }
        .font(LauncherTypography.rowTitle)
        .lineLimit(1)
        .opacity(event.hasEnded(at: now) ? 0.5 : 1)
        .padding(.horizontal, LauncherLayout.rowHorizontalPadding)
        .frame(height: LauncherLayout.rowHeight)
        .background(selected ? AnyShapeStyle(ThemeColor.kBackgroundSelected) :
                    hovered == event.id ? AnyShapeStyle(ThemeColor.kBackgroundHover) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = event.id } else if hovered == event.id { hovered = nil }
        }
        .onTapGesture {
            if form.selection != index {
                pointerSelection = event.id
                form.selection = index
            }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if form.selection != index {
                pointerSelection = event.id
                form.selection = index
            }
            model.performCalendarOperation(.open)
        })
        .help(event.details)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(event.details)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
        .accessibilityAction { form.selection = index }
    }
}

extension LauncherCalendar {
    func nextEvent(at now: Date) -> LauncherCalendarEvent? {
        events.first { $0.start > now }
    }
}

extension LauncherCalendarEvent {
    func hasEnded(at now: Date) -> Bool { end <= now }

    func countdown(at now: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
        formatter.dateTimeStyle = .numeric
        let delta = start.timeIntervalSince(now)
        let relative = delta < 3600
            ? formatter.localizedString(from: DateComponents(minute: max(1, Int(ceil(delta / 60)))))
            : formatter.localizedString(for: start, relativeTo: now)
        if allDay { return "\(L10n.text("全天")) (\(relative))" }
        if Calendar.current.isDate(start, inSameDayAs: now) { return relative }
        return "\(start.formatted(.dateTime.month().day())) (\(relative))"
    }
}

struct CalendarPageButton: View {
    let form: LauncherCalendar
    let direction: CalendarDirection

    var body: some View {
        if form.hasPage(direction) {
            pageControl.frame(height: LauncherLayout.sectionHeaderHeight)
        }
    }

    @ViewBuilder private var pageControl: some View {
        if form.pageRequest?.direction == direction {
            ProgressView().controlSize(.small)
        } else {
            Button { form.requestPage(direction) } label: {
                HStack(spacing: 10) {
                    if let error = form.pageErrors[direction] {
                        Text(error)
                        Text(L10n.text("重试")).foregroundStyle(ThemeColor.kText)
                    } else {
                        Text(direction == .earlier ? L10n.text("加载更早的日程") : L10n.text("加载更晚的日程"))
                        if let boundary = form.emptyBoundary(direction) {
                            Text(boundary.formatted(date: .abbreviated, time: .omitted))
                                .foregroundStyle(ThemeColor.kText)
                        }
                    }
                }
                .font(LauncherTypography.sectionHeader)
                .foregroundStyle(ThemeColor.kTextSubtle)
            }
            .buttonStyle(.pressless)
            .disabled(form.pageRequest != nil)
        }
    }
}
