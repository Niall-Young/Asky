import AppKit
import Observation
import QuartzCore
import SwiftUI
import Contracts
import Scheduler
import Theme
import ToolService

struct MessageCalendarChoice: Identifiable {
    let id: String
    let name: String
    let account: String
    var isDefault = false
    var tagImage: NSImage?
    var tint: Color?

    @MainActor static func writableChoices(_ value: JSONValue?) -> [Self] {
        choices(value, writableOnly: true)
    }

    @MainActor static func choices(_ value: JSONValue?, writableOnly: Bool) -> [Self] {
        (value?.arrayValue ?? []).compactMap {
            guard !writableOnly || $0["writable"]?.boolValue == true,
                  let id = $0["id"]?.stringValue, !id.isEmpty, let name = $0["name"]?.stringValue else { return nil }
            let tint = tagColor(rgb: $0["colorRGB"]?.arrayValue)
            return Self(id: id, name: name, account: $0["account"]?.stringValue ?? "",
                        isDefault: $0["isDefault"]?.boolValue == true,
                        tagImage: tint.flatMap { tagImage(name: name, tint: $0) }, tint: tint)
        }
    }

    @MainActor private static func tagColor(rgb: [JSONValue]?) -> Color? {
        guard let rgb, rgb.count == 3 else { return nil }
        let channels = rgb.compactMap(\.numberValue)
        guard channels.count == 3, channels.allSatisfy({ (0...1).contains($0) }) else { return nil }
        let bytes = channels.map { UInt8(($0 * 255).rounded()) }
        return ScreenColor(red: bytes[0], green: bytes[1], blue: bytes[2]).previewColor
    }

    @MainActor private static func tagImage(name: String, tint: Color) -> NSImage? {
        let size = SettingsChoiceLayout.iconSize
        let renderer = ImageRenderer(content: LauncherTagDot(tag: name, tint: tint).frame(width: size, height: size))
        renderer.scale = 2
        return renderer.nsImage
    }
}

extension Array where Element == MessageCalendarChoice {
    var calendarOptions: [(String, String)] {
        let groups = Dictionary(grouping: self, by: \.name)
        return map { choice in
            let distinguish = !choice.account.isEmpty && groups[choice.name]?.contains { $0.account != choice.account } == true
            return (choice.id, distinguish ? choice.name + " · " + choice.account : choice.name)
        }
    }
}

@MainActor @Observable
final class MessageCalendarEditorModel {
    var title: String
    var start: Date
    var end: Date
    var location: String
    var notes: String
    var calendarID: String
    let calendars: [MessageCalendarChoice]
    var saving = false
    var uncertain = false
    var error: String?

    init(_ draft: MessageCalendarDraft, calendars: [MessageCalendarChoice], source: String) {
        title = draft.title
        start = draft.start
        end = draft.proposedEnd
        location = draft.location ?? ""
        notes = draft.notes ?? source
        self.calendars = calendars
        calendarID = calendars.first { $0.id == draft.calendar }?.id
            ?? calendars.first { $0.isDefault }?.id ?? calendars.first?.id ?? ""
    }

    var draft: MessageCalendarDraft {
        .init(title: title, start: start, end: end, location: location, calendar: calendarID, notes: notes)
    }

    var isValid: Bool { draft.isValid(at: Date()) && calendars.contains { $0.id == calendarID } }
    var isStartInPast: Bool { start <= Date() }
    var isEndBeforeStart: Bool { end <= start }

    /// Preserves the current duration (defaulting to 1 hour if invalid) when moving the start timestamp.
    func updateStart(_ newStart: Date) {
        let duration = end > start ? end.timeIntervalSince(start) : 3600
        start = newStart
        end = newStart.addingTimeInterval(duration)
    }

    func updateStartDate(_ day: Date, calendar: Calendar = .current) {
        if let updated = CalendarMonthPicker.selecting(day, preservingTimeFrom: start, calendar: calendar) {
            updateStart(updated)
        }
    }

    func updateStartTime(hour: Int, minute: Int, calendar: Calendar = .current) {
        if let updated = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: start) {
            updateStart(updated)
        }
    }

    func updateEndDate(_ day: Date, calendar: Calendar = .current) {
        if let updated = CalendarMonthPicker.selecting(day, preservingTimeFrom: end, calendar: calendar) {
            end = updated
        }
    }

    func updateEndTime(hour: Int, minute: Int, calendar: Calendar = .current) {
        if let updated = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: end) {
            end = updated
        }
    }

    var formattedDuration: String? {
        let interval = end.timeIntervalSince(start)
        guard interval > 0 else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = interval >= 86400 ? [.day, .hour] : [.hour, .minute]
        formatter.maximumUnitCount = 2
        return formatter.string(from: interval)
    }
}

@MainActor @Observable
final class CalendarEditorEntranceState {
    var isPresented: Bool

    init(isPresented: Bool = true) {
        self.isPresented = isPresented
    }
}

@MainActor
enum MessageCalendarEditor {
    static let windowSize = NSSize(width: 460, height: 580)
    static let cornerRadius: CGFloat = 24

    static func present(_ draft: MessageCalendarDraft, calendars: [MessageCalendarChoice], source: String,
                        submit: @escaping @MainActor (MessageCalendarDraft) async -> ExecutionResult) async -> ExecutionResult? {
        let session = Session(model: MessageCalendarEditorModel(draft, calendars: calendars, source: source), submit: submit)
        return await session.present()
    }

    @MainActor private final class Session: NSObject, NSWindowDelegate {
        let model: MessageCalendarEditorModel
        let submit: @MainActor (MessageCalendarDraft) async -> ExecutionResult
        private let presentation = WindowPresentation.shared
        private let entranceAnimator = WindowEntranceAnimator()
        private var entranceState: CalendarEditorEntranceState?
        var window: CalendarEditorWindow?
        var continuation: CheckedContinuation<ExecutionResult?, Never>?

        init(model: MessageCalendarEditorModel,
             submit: @escaping @MainActor (MessageCalendarDraft) async -> ExecutionResult) {
            self.model = model
            self.submit = submit
        }

        func present() async -> ExecutionResult? {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let entrance = CalendarEditorEntranceState(isPresented: reduceMotion)
                entranceState = entrance

                let view = MessageCalendarEditorView(
                    model: model,
                    entrance: entrance,
                    cancel: { [weak self] in self?.finish(nil) },
                    create: { [weak self] in Task { @MainActor in await self?.create() } }
                )
                let host = NSHostingView(rootView: view
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea())
                host.sizingOptions = []
                let size = MessageCalendarEditor.windowSize
                host.frame = NSRect(origin: .zero, size: size)

                let panel = CalendarEditorWindow(
                    contentRect: host.frame,
                    styleMask: [.borderless, .fullSizeContentView],
                    backing: .buffered,
                    defer: false
                )
                panel.delegate = self
                panel.onCancel = { [weak self] in self?.finish(nil) }
                panel.title = NSLocalizedString("新建日程", comment: "")
                panel.titleVisibility = .hidden
                panel.titlebarAppearsTransparent = true
                panel.isReleasedWhenClosed = false
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = true
                panel.level = .floating
                panel.hidesOnDeactivate = false
                panel.isMovableByWindowBackground = false
                panel.contentView = WindowSurface.glassContentView(host, cornerRadius: MessageCalendarEditor.cornerRadius)
                if let surface = panel.contentView {
                    WindowSurface.updateCorners(of: surface, radius: MessageCalendarEditor.cornerRadius, circular: true)
                }
                panel.center()
                let targetOrigin = panel.frame.origin
                window = panel

                presentation.show(panel, level: .floating) { [weak self] revealedWindow, targetAlpha in
                    self?.beginEntrance(
                        window: revealedWindow,
                        targetOrigin: targetOrigin,
                        targetAlpha: targetAlpha,
                        entrance: entrance
                    )
                }
            }
        }

        private func beginEntrance(
            window: NSWindow,
            targetOrigin: NSPoint,
            targetAlpha: CGFloat,
            entrance: CalendarEditorEntranceState
        ) {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            entranceAnimator.start(
                window: window,
                targetOrigin: targetOrigin,
                targetAlpha: targetAlpha,
                reduceMotion: reduceMotion
            )
            guard !reduceMotion else {
                entrance.isPresented = true
                return
            }
            DispatchQueue.main.async { [weak self, weak entrance] in
                guard let self, let entrance, self.entranceState === entrance else { return }
                entrance.isPresented = true
            }
        }

        func create() async {
            guard model.isValid, !model.saving, !model.uncertain else { return }
            model.saving = true
            model.error = nil
            let result = await submit(model.draft)
            model.saving = false
            if result.status == .completed { finish(result) }
            else {
                model.uncertain = result.status == .pendingVerification
                model.error = model.uncertain ? NSLocalizedString("创建结果待核实，请勿重复创建。", comment: "")
                    : result.error?.message ?? NSLocalizedString("日程未创建，请重试。", comment: "")
            }
        }

        func finish(_ result: ExecutionResult?) {
            guard !model.saving, let continuation else { return }
            self.continuation = nil
            entranceAnimator.stop()
            entranceState = nil
            let closingWindow = window
            window = nil
            closingWindow?.delegate = nil
            if closingWindow?.isVisible == true {
                closingWindow?.close()
            } else {
                closingWindow?.orderOut(nil)
            }
            closingWindow?.alphaValue = 1
            closingWindow?.contentView = nil
            continuation.resume(returning: result)
        }

        func windowWillMove(_ notification: Notification) {
            if !entranceAnimator.isUpdatingFrame {
                entranceAnimator.cancelPositionMotion()
            }
        }

        func windowWillClose(_ notification: Notification) {
            finish(nil)
        }
    }
}

final class CalendarEditorWindow: NSWindow {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        endEditingIfOutsideClick(event)
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

struct MessageCalendarEditorView: View {
    @Bindable var model: MessageCalendarEditorModel
    var entrance: CalendarEditorEntranceState
    var cancel: () -> Void
    var create: () -> Void

    @State private var formPickerOverlay = FormPickerOverlayController()
    @FocusState private var notesFocused: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: MessageCalendarEditorModel,
        entrance: CalendarEditorEntranceState = CalendarEditorEntranceState(isPresented: true),
        cancel: @escaping () -> Void,
        create: @escaping () -> Void
    ) {
        self.model = model
        self.entrance = entrance
        self.cancel = cancel
        self.create = create
    }

    private var revealed: Bool { entrance.isPresented || reduceMotion }
    private var fieldsEnabled: Bool { !model.saving && !model.uncertain }
    private var titleError: String? {
        model.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? NSLocalizedString("请填写日程标题", comment: "")
            : nil
    }
    private var timeRangeError: String? {
        if model.isStartInPast { return NSLocalizedString("须晚于当前时间", comment: "") }
        if model.end == model.start { return NSLocalizedString("请选择结束时间", comment: "") }
        if model.isEndBeforeStart { return NSLocalizedString("须晚于开始时间", comment: "") }
        return nil
    }
    private var timeRangeHint: String? {
        timeRangeError == nil ? model.formattedDuration : nil
    }
    private var displayedError: String? {
        guard let raw = model.error?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        return raw.hasSuffix("。") ? String(raw.dropLast()) : raw
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 6)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: revealed)

            AskyScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    CalendarFormField(title: NSLocalizedString("日程标题", comment: ""), required: true, error: titleError) {
                        SettingsInputField(NSLocalizedString("日程标题", comment: ""), text: $model.title)
                            .background(ChatFormControlMarker(id: "calendar-editor-title"))
                            .accessibilityIdentifier("calendar-editor-title")
                    }

                    CalendarFormField(
                        title: NSLocalizedString("时间", comment: ""),
                        required: true,
                        trailingHint: timeRangeHint,
                        error: timeRangeError
                    ) {
                        CalendarEditorDateTimeRangeField(
                            accessibilityLabel: NSLocalizedString("时间", comment: ""),
                            fieldID: "calendar-editor-time-range",
                            pickerID: "calendar-editor-time-range-picker",
                            start: $model.start,
                            end: $model.end,
                            active: fieldsEnabled
                        )
                    }

                    CalendarFormField(title: NSLocalizedString("地点", comment: "")) {
                        SettingsInputField(NSLocalizedString("添加地点", comment: ""), text: $model.location)
                            .background(ChatFormControlMarker(id: "calendar-editor-location"))
                            .accessibilityIdentifier("calendar-editor-location")
                    }

                    CalendarFormField(title: NSLocalizedString("目标日历", comment: "")) {
                        CalendarDestinationField(
                            selection: $model.calendarID,
                            calendars: model.calendars,
                            active: fieldsEnabled
                        )
                    }

                    CalendarFormField(title: NSLocalizedString("备注", comment: "")) {
                        TextField(
                            NSLocalizedString("添加备注", comment: ""),
                            text: $model.notes,
                            prompt: Text(NSLocalizedString("添加备注", comment: ""))
                                .foregroundStyle(ThemeColor.kTextSubtlest),
                            axis: .vertical
                        )
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .lineLimit(3...5)
                        .focused($notesFocused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
                        .settingsInputChrome(
                            scheme: scheme,
                            focused: notesFocused,
                            cornerRadius: ChatFormMetrics.controlCornerRadius
                        )
                        .accessibilityLabel(NSLocalizedString("备注", comment: ""))
                        .accessibilityIdentifier("calendar-editor-notes")
                    }

                    if let error = displayedError {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextNegative)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("calendar-editor-error")
                    }
                }
                .disabled(!fieldsEnabled)
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed ? 0 : 10)
            .animation(
                reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84).delay(0.02),
                value: revealed
            )

            Rectangle()
                .fill(ThemeColor.kBorder.color(for: scheme).opacity(0.65))
                .frame(height: 1)
                .padding(.horizontal, 20)

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                if model.saving {
                    ProgressView().controlSize(.small)
                }
                Button(NSLocalizedString("取消", comment: ""), action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.saving)
                    .compatibleGlassButtonStyle()
                    .accessibilityIdentifier("calendar-editor-cancel")
                Button(NSLocalizedString(model.saving ? "创建中…" : "创建", comment: ""), action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.isValid || model.saving || model.uncertain)
                    .compatibleGlassButtonStyle(prominent: true)
                    .accessibilityIdentifier("calendar-editor-create")
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 18)
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed ? 0 : 8)
            .animation(
                reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82).delay(0.04),
                value: revealed
            )
        }
        .font(.system(size: 14))
        .foregroundStyle(ThemeColor.kText)
        .frame(width: MessageCalendarEditor.windowSize.width, height: MessageCalendarEditor.windowSize.height)
        .environment(\.settingsInputStyle, .solid)
        .environment(\.settingsInputHeight, ChatFormMetrics.controlHeight)
        .environment(\.settingsInputCornerRadius, ChatFormMetrics.controlCornerRadius)
        .modifier(FormPickerOverlayPresentation(controller: formPickerOverlay, topInset: 12))
        .environment(\.formPickerOverlay, formPickerOverlay)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: MessageCalendarEditor.cornerRadius, style: .circular))
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                Text(NSLocalizedString("新建日程", comment: ""))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(.rect)
            .background(WindowDragArea())

            Button(action: cancel) {
                Image(mingCute: "xmark", size: 12.5)
                    .foregroundStyle(ThemeColor.kIcon)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(GlassCircleButtonStyle())
            .disabled(model.saving)
            .accessibilityLabel(NSLocalizedString("关闭", comment: ""))
            .accessibilityIdentifier("calendar-editor-close")
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }
}

private struct CalendarFormField<Content: View>: View {
    let title: String
    var required: Bool = false
    var trailingHint: String? = nil
    var error: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                if required {
                    Text(verbatim: "*")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .accessibilityLabel(NSLocalizedString("必填", comment: ""))
                }
                Spacer(minLength: 8)
                if let trailingHint, !trailingHint.isEmpty {
                    Text(trailingHint)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .lineLimit(1)
                }
            }
            content
            if let error, !error.isEmpty {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(ThemeColor.kTextNegative)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct CalendarEditorDateTimeRangeField: View {
    private static let rangeField = ChatForm.Field(
        id: "calendar-time-range",
        type: .datetimeRange,
        label: NSLocalizedString("时间", comment: ""),
        required: true,
        options: nil,
        allowCustom: nil,
        components: [.hour, .minute],
        defaultValue: nil
    )

    let accessibilityLabel: String
    let fieldID: String
    let pickerID: String
    @Binding var start: Date
    @Binding var end: Date
    let active: Bool

    @State private var anchorBox = ChatBubbleAnchorBox()
    @Environment(\.formPickerOverlay) private var pickerOverlay

    private static func timeComponents(_ date: Date) -> [Int] {
        let cal = Calendar.current
        return [cal.component(.hour, from: date), cal.component(.minute, from: date)]
    }

    private static func formattedRange(start: Date, end: Date) -> String {
        if end > start {
            return rangeField.dateTimeRangeString(
                startDate: start,
                startTime: timeComponents(start),
                endDate: end,
                endTime: timeComponents(end)
            )
        }
        let partial = rangeField.partialDateTimeRangeString(startDate: start, startTime: timeComponents(start))
        return rangeField.displayRangeValue(partial)
    }

    private var formattedValue: String { Self.formattedRange(start: start, end: end) }
    private var isPickerOpen: Bool { pickerOverlay?.isOpen(pickerID) == true }

    private func encodedRange(start: Date, end: Date) -> String {
        if end > start {
            return Self.rangeField.dateTimeRangeString(
                startDate: start,
                startTime: Self.timeComponents(start),
                endDate: end,
                endTime: Self.timeComponents(end)
            )
        }
        return Self.rangeField.partialDateTimeRangeString(
            startDate: start,
            startTime: Self.timeComponents(start)
        )
    }

    var body: some View {
        ChatFormPickerTrigger(
            text: formattedValue,
            isOpen: isPickerOpen,
            active: active,
            fieldLabel: accessibilityLabel,
            fieldMarkerID: fieldID,
            pickerID: pickerID,
            anchorBox: anchorBox,
            action: togglePicker
        ) {
            ChatFormClockGlyph(size: 15)
        }
        .onChange(of: active) { _, isActive in
            if !isActive, isPickerOpen { pickerOverlay?.dismiss(animated: false) }
        }
    }

    private func togglePicker() {
        guard let anchor = anchorBox.swiftUIFrameInWindow() else { return }
        let overlay = pickerOverlay
        let startBinding = $start
        let endBinding = $end
        let box = FormPickerValueBox(initial: encodedRange(start: start, end: end)) { newValue in
            if let parsed = Self.rangeField.dateTimeRangeComponents(newValue),
               let newStart = Self.rangeField.combinedInstant(date: parsed.startDate, time: parsed.startTime),
               let newEnd = Self.rangeField.combinedInstant(date: parsed.endDate, time: parsed.endTime) {
                startBinding.wrappedValue = newStart
                endBinding.wrappedValue = newEnd
                overlay?.notifyChanged()
            } else if let partial = Self.rangeField.partialDateTimeRangeStart(newValue),
                      let newStart = Self.rangeField.combinedInstant(date: partial.startDate, time: partial.startTime) {
                startBinding.wrappedValue = newStart
                endBinding.wrappedValue = newStart
                overlay?.notifyChanged()
            }
        }
        overlay?.toggle(
            id: pickerID,
            anchor: anchor,
            preferredSize: ChatFormDateTimeRangePopover.preferredSize(for: Self.rangeField),
            content: {
                AnyView(ChatFormDateTimeRangePopover(field: Self.rangeField, value: box.binding))
            }
        )
    }
}

private struct CalendarDestinationField: View {
    @Binding var selection: String
    let calendars: [MessageCalendarChoice]
    let active: Bool
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        CalendarDestinationPicker(selection: $selection, calendars: calendars)
            .frame(maxWidth: .infinity)
            .focused($focused)
            .disabled(!active)
            .settingsInputSurface(scheme: scheme, focused: focused)
            .background(ChatFormControlMarker(id: "calendar-editor-calendar"))
            .accessibilityIdentifier("calendar-editor-calendar")
    }
}

private struct CalendarDestinationPicker: NSViewRepresentable {
    @Binding var selection: String
    let calendars: [MessageCalendarChoice]
    @Environment(\.isEnabled) private var enabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let select = NSPopUpButton(frame: .zero, pullsDown: false)
        select.isBordered = false
        select.focusRingType = .none
        select.alignment = .left
        select.font = .systemFont(ofSize: 14)
        select.controlSize = .regular
        select.setContentHuggingPriority(.defaultLow, for: .horizontal)
        select.setAccessibilityLabel(NSLocalizedString("目标日历", comment: ""))
        select.target = context.coordinator
        select.action = #selector(Coordinator.changed(_:))
        return select
    }

    func updateNSView(_ select: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        select.isEnabled = enabled
        let titles = calendars.calendarOptions.map(\.1)
        if select.itemTitles != titles {
            select.removeAllItems()
            for title in titles { select.menu?.addItem(withTitle: title, action: nil, keyEquivalent: "") }
        }
        for (item, calendar) in zip(select.itemArray, calendars) { item.image = calendar.tagImage }
        if let index = calendars.firstIndex(where: { $0.id == selection }) { select.selectItem(at: index) }
    }

    @MainActor final class Coordinator: NSObject {
        var parent: CalendarDestinationPicker
        init(_ parent: CalendarDestinationPicker) { self.parent = parent }
        @objc func changed(_ select: NSPopUpButton) {
            let index = select.indexOfSelectedItem
            if parent.calendars.indices.contains(index) { parent.selection = parent.calendars[index].id }
        }
    }
}
