import SwiftUI

/// Callers own the actual work. Only indicators use this monotonic timeline.
/// Advancing an injected instant lets tests cover exact boundaries without sleeps.
struct DSAsyncActivityPresentation {
    typealias Instant = ContinuousClock.Instant
    static let showDelay: Duration = .milliseconds(180)
    static let minVisibleDuration: Duration = .milliseconds(450)
    private(set) var isBusy = false
    private(set) var deadline: Instant?
    private var visibleSince: Instant?
    var showsBusyUI: Bool { visibleSince != nil }

    mutating func setBusy(_ value: Bool, at now: Instant) {
        guard value != isBusy else { return }
        isBusy = value
        if value {
            // Re-entry during the minimum dwell keeps the same visible indicator.
            deadline = showsBusyUI ? nil : now + Self.showDelay
        } else if let visibleSince, now < visibleSince + Self.minVisibleDuration {
            deadline = visibleSince + Self.minVisibleDuration
        } else {
            reset()
        }
    }

    mutating func fire(_ scheduled: Instant, at now: Instant) {
        guard deadline == scheduled, now >= scheduled else { return }
        deadline = nil
        visibleSince = isBusy ? now : nil
    }

    mutating func reset() { self = Self() }
}

/// The deadline belongs to the mounted view. A changed deadline or disappearance
/// cancels the sleep, and a stale wake-up cannot modify a new activity.
struct DSAsyncActivity<Content: View>: View {
    let busy: Bool
    @ViewBuilder var content: (Bool) -> Content
    @State private var timeline = DSAsyncActivityPresentation()

    var body: some View {
        let scheduled = timeline.deadline
        content(timeline.showsBusyUI)
            .onChange(of: busy, initial: true) { _, value in
                timeline.setBusy(value, at: .now)
            }
            .task(id: scheduled) {
                guard let scheduled else { return }
                do { try await Task.sleep(until: scheduled, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled else { return }
                timeline.fire(scheduled, at: .now)
            }
            .onDisappear { timeline.reset() }
    }
}

/// Keep the previous settled value while delaying and the last genuine progress
/// sample while dwelling. Never postpone writes to the underlying model.
struct DSActivitySnapshot<Value: Equatable, Content: View>: View {
    let value: Value
    let busy: Bool
    let fallback: Value
    @ViewBuilder var content: (Value, Bool) -> Content
    @State private var settled: Value?
    @State private var progress: Value?

    var body: some View {
        DSAsyncActivity(busy: busy) { visible in
            let idle = busy ? settled ?? fallback : value
            let active = busy ? value : progress ?? value
            content(visible ? active : idle, visible)
        }
        .onChange(of: value, initial: true) { _, sample in
            if busy { progress = sample } else { settled = sample }
        }
    }
}

struct DSActivitySlot: View {
    let busy: Bool
    var body: some View {
        DSAsyncActivity(busy: busy) { visible in
            DSColor.Border.none.frame(width: DSSizing.indicator, height: DSSizing.indicator)
                .overlay { if visible { DSLoadingIndicator(ink: DSColor.Icon.secondary) } }
                .dsActivityFade(visible)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct DSActivityFade: ViewModifier {
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : DSSizing.feedback, value: visible)
    }
}

extension View {
    // Disable input immediately without flashing disabled tint across sibling
    // controls during a short transaction. Permanent unavailability still dims.
    func dsInteractionLocked(_ locked: Bool) -> some View {
        disabled(locked).environment(\.dsInteractionLocked, locked)
    }

    func dsActivityFade(_ visible: Bool) -> some View {
        modifier(DSActivityFade(visible: visible))
    }

    func dsActivityOverlay(_ busy: Bool) -> some View {
        DSAsyncActivity(busy: busy) { visible in
            opacity(visible ? 0 : 1)
                .overlay { if visible { DSLoadingIndicator(ink: DSColor.Icon.secondary) } }
                .dsActivityFade(visible)
        }
    }
}

extension EnvironmentValues {
    @Entry var dsInteractionLocked = false
}

struct DSLastActivityTime: View {
    let date: Date?
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    var body: some View {
        let text = date.map(Self.formatter.string(from:)) ?? "—"
        DSLabel(text).dsTextStyle(.cellTitle, color: DSColor.Text.tertiary).lineLimit(1).help(text)
    }
}
