import AppKit
import Contracts
import Scheduler
import SwiftUI
import Theme

@main @MainActor
enum CalendarEditorRegression {
    static func main() {
        let start = Date().addingTimeInterval(86400)
        let draft = MessageCalendarDraft(title: "产品评审", start: start, location: "3 号会议室")
        let choices = [MessageCalendarChoice(id: "personal", name: "个人", account: "iCloud", isDefault: true),
                       MessageCalendarChoice(id: "work", name: "工作", account: "iCloud")]
        let model = MessageCalendarEditorModel(draft, calendars: choices, source: "带上新版原型")
        precondition(model.isValid && model.end == start.addingTimeInterval(3600))
        precondition(!model.isStartInPast && !model.isEndBeforeStart)
        precondition(model.formattedDuration != nil)

        model.title = " "
        precondition(!model.isValid)
        model.title = "产品评审"

        model.end = start.addingTimeInterval(-60)
        precondition(!model.isValid && model.isEndBeforeStart && model.formattedDuration == nil)
        model.end = start.addingTimeInterval(5400) // 1.5 hours
        precondition(model.isValid && !model.isEndBeforeStart)

        // Updating start preserves the current 1.5-hour duration.
        let shiftedStart = start.addingTimeInterval(7200)
        model.updateStart(shiftedStart)
        precondition(model.start == shiftedStart)
        precondition(abs(model.end.timeIntervalSince(model.start) - 5400) < 0.5)

        // Updating start date preserves time-of-day and duration.
        let calendar = Calendar(identifier: .gregorian)
        let nextWeek = calendar.date(byAdding: .day, value: 5, to: shiftedStart)!
        model.updateStartDate(nextWeek, calendar: calendar)
        precondition(calendar.isDate(model.start, inSameDayAs: nextWeek))
        precondition(calendar.component(.hour, from: model.start) == calendar.component(.hour, from: shiftedStart))
        precondition(calendar.component(.minute, from: model.start) == calendar.component(.minute, from: shiftedStart))
        precondition(abs(model.end.timeIntervalSince(model.start) - 5400) < 0.5)

        // Updating start time updates hour/minute and preserves duration.
        model.updateStartTime(hour: 15, minute: 30, calendar: calendar)
        precondition(calendar.component(.hour, from: model.start) == 15)
        precondition(calendar.component(.minute, from: model.start) == 30)
        precondition(abs(model.end.timeIntervalSince(model.start) - 5400) < 0.5)

        // Updating end time independently changes duration without moving start.
        model.updateEndTime(hour: 18, minute: 0, calendar: calendar)
        precondition(calendar.component(.hour, from: model.end) == 18)
        precondition(calendar.component(.minute, from: model.end) == 0)
        precondition(abs(model.end.timeIntervalSince(model.start) - 9000) < 0.5)

        // Past start detection.
        let pastStart = Date().addingTimeInterval(-3600)
        model.start = pastStart
        precondition(model.isStartInPast && !model.isValid)
        model.start = start
        model.end = start.addingTimeInterval(3600)

        model.calendarID = "missing"
        precondition(!model.isValid)
        model.calendarID = "work"
        precondition(model.isValid && model.draft.arguments["calendar"]?.stringValue == "work")
        precondition(model.draft.arguments["notes"]?.stringValue == "带上新版原型")

        let pickedDay = calendar.date(byAdding: .day, value: 3, to: start)!
        let picked = CalendarMonthPicker.selecting(pickedDay, preservingTimeFrom: start, calendar: calendar)!
        precondition(calendar.isDate(picked, inSameDayAs: pickedDay))
        precondition(calendar.component(.hour, from: picked) == calendar.component(.hour, from: start))
        precondition(calendar.component(.minute, from: picked) == calendar.component(.minute, from: start))
        precondition(MessageCalendarChoice.writableChoices([
            ["id": "read-only", "name": "生日", "writable": false],
            ["id": "work", "name": "工作", "writable": true]
        ]).map(\.id) == ["work"])

        validateDayCellStyles()
        print("Calendar editor model validation passed")

        if let dirIndex = CommandLine.arguments.firstIndex(of: "--snapshot-dir"),
           CommandLine.arguments.indices.contains(dirIndex + 1) {
            let outputDir = URL(fileURLWithPath: CommandLine.arguments[dirIndex + 1], isDirectory: true)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            app.finishLaunching()
            Task { @MainActor in
                do {
                    try await captureSnapshots(to: outputDir, draft: draft, choices: choices)
                    print("Calendar editor snapshots saved to \(outputDir.path)")
                    exit(0)
                } catch {
                    fputs("Snapshot error: \(error)\n", stderr)
                    exit(1)
                }
            }
            app.run()
        }

        guard CommandLine.arguments.contains("--preview") else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.finishLaunching()
        Task { @MainActor in
            var attempts = 0
            _ = await MessageCalendarEditor.present(draft, calendars: choices, source: "带上新版原型") { _ in
                attempts += 1
                if CommandLine.arguments.contains("--preview-error"), attempts == 1 {
                    return .failure("preview", .conflict, "该时间与已有日程冲突，请调整后重试")
                }
                return ExecutionResult(requestID: "preview", status: .completed)
            }
            print("Preview finished; no calendar writes")
            exit(0)
        }
        app.run()
    }

    private static func validateDayCellStyles() {
        let originalBrand = BrandTheme.shared.color
        defer { BrandTheme.shared.color = originalBrand }

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            for brand in BrandColor.allCases {
                BrandTheme.shared.color = brand
                let selected = CalendarMonthPicker.dayCellStyle(
                    selected: true,
                    isRangeEndpoint: false,
                    isToday: false,
                    currentMonth: true,
                    disabled: false,
                    hovered: false,
                    monochrome: true,
                    scheme: scheme,
                    brandColor: BrandTheme.shared.color
                )
                precondition(selected.circleFill == brand.color(for: scheme), "Selected day circle must use brand fill for \(brand) in \(scheme)")
                precondition(selected.foreground == brand.foreground(for: scheme), "Selected day text must use brand foreground for \(brand) in \(scheme)")
                precondition(selected.border == nil, "Selected day must not draw a border")

                let selectedToday = CalendarMonthPicker.dayCellStyle(
                    selected: true,
                    isRangeEndpoint: false,
                    isToday: true,
                    currentMonth: true,
                    disabled: false,
                    hovered: false,
                    monochrome: true,
                    scheme: scheme,
                    brandColor: BrandTheme.shared.color
                )
                precondition(selectedToday == selected, "Selected today must use selected brand fill with no today border")
            }

            let yellowSelected = CalendarMonthPicker.dayCellStyle(
                selected: true, isRangeEndpoint: false, isToday: false, currentMonth: true,
                disabled: false, hovered: false, monochrome: true, scheme: scheme, brandColor: .yellow
            )
            let purpleSelected = CalendarMonthPicker.dayCellStyle(
                selected: true, isRangeEndpoint: false, isToday: false, currentMonth: true,
                disabled: false, hovered: false, monochrome: true, scheme: scheme, brandColor: .purple
            )
            precondition(yellowSelected.circleFill != purpleSelected.circleFill, "Brand color switch must update selected fill")
            precondition(yellowSelected.foreground != purpleSelected.foreground, "Yellow brand color must use contrasting dark foreground")

            let unselectedToday = CalendarMonthPicker.dayCellStyle(
                selected: false, isRangeEndpoint: false, isToday: true, currentMonth: true,
                disabled: false, hovered: false, monochrome: true, scheme: scheme, brandColor: .purple
            )
            precondition(unselectedToday.border == ThemeColor("borderPrimary").color(for: scheme), "Unselected today must keep borderPrimary stroke")
            precondition(unselectedToday.circleFill == .clear, "Unselected today must have clear fill")
            precondition(unselectedToday.foreground == ThemeColor.kText.color(for: scheme), "Unselected today must keep primary text color")

            let rangeEndpointToday = CalendarMonthPicker.dayCellStyle(
                selected: false, isRangeEndpoint: true, isToday: true, currentMonth: true,
                disabled: false, hovered: false, monochrome: true, scheme: scheme, brandColor: .purple
            )
            precondition(rangeEndpointToday.border == nil, "Range endpoint today must not draw today border")
            precondition(rangeEndpointToday.circleFill != .clear, "Range endpoint must keep endpoint fill")

            let hoveredDay = CalendarMonthPicker.dayCellStyle(
                selected: false, isRangeEndpoint: false, isToday: false, currentMonth: true,
                disabled: false, hovered: true, monochrome: true, scheme: scheme, brandColor: .purple
            )
            precondition(hoveredDay.circleFill == ThemeColor.kInteractionHover.color(for: scheme), "Hovered day must keep kInteractionHover fill")
            precondition(hoveredDay.border == nil, "Hovered day must not draw border")

            let disabledDay = CalendarMonthPicker.dayCellStyle(
                selected: true, isRangeEndpoint: false, isToday: false, currentMonth: true,
                disabled: true, hovered: true, monochrome: true, scheme: scheme, brandColor: .purple
            )
            precondition(disabledDay.circleFill == .clear, "Disabled day must have clear fill")
            precondition(disabledDay.foreground == ThemeColor("textDisabled").color(for: scheme), "Disabled day must keep textDisabled foreground")
            precondition(disabledDay.border == nil, "Disabled day must not draw border")
        }
    }

    private static func captureSnapshots(to directory: URL, draft: MessageCalendarDraft, choices: [MessageCalendarChoice]) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApp.activate(ignoringOtherApps: true)

        func makeWindow(model: MessageCalendarEditorModel, appearance: NSAppearance.Name) -> CalendarEditorWindow {
            let view = MessageCalendarEditorView(model: model, cancel: {}, create: {})
            let host = NSHostingView(rootView: view
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea())
            host.sizingOptions = []
            host.frame = NSRect(origin: .zero, size: MessageCalendarEditor.windowSize)
            let panel = CalendarEditorWindow(
                contentRect: host.frame,
                styleMask: [.borderless, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            panel.appearance = NSAppearance(named: appearance)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .floating
            panel.contentView = WindowSurface.glassContentView(host, cornerRadius: MessageCalendarEditor.cornerRadius)
            if let surface = panel.contentView {
                WindowSurface.updateCorners(of: surface, radius: MessageCalendarEditor.cornerRadius, circular: true)
            }
            panel.center()
            NSApp.activate(ignoringOtherApps: true)
            panel.orderFrontRegardless()
            panel.makeKeyAndOrderFront(nil)
            return panel
        }

        func writeWindowPNG(_ window: NSWindow, to url: URL) throws {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-l", "\(window.windowNumber)", url.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "CalendarEditorRegression", code: Int(process.terminationStatus))
            }
        }

        func findMarker(_ id: String, in view: NSView) -> NSView? {
            if view.identifier?.rawValue == id { return view }
            for sub in view.subviews {
                if let match = findMarker(id, in: sub) { return match }
            }
            return nil
        }

        func clickCenter(of marker: NSView, in window: NSWindow) {
            let centerInWindow = marker.convert(NSPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )!
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: centerInWindow,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime + 0.02,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 2,
                clickCount: 1,
                pressure: 0
            )!
            window.sendEvent(down)
            window.sendEvent(up)
        }

        // 1. Light & Dark ready snapshots
        for (name, appearance) in [("calendar-light.png", NSAppearance.Name.aqua),
                                   ("calendar-dark.png", NSAppearance.Name.darkAqua)] {
            let model = MessageCalendarEditorModel(draft, calendars: choices, source: "上次会议约定要带上新版原型，记得提前准备")
            let panel = makeWindow(model: model, appearance: appearance)
            try await Task.sleep(for: .milliseconds(350))
            try writeWindowPNG(panel, to: directory.appendingPathComponent(name))
            panel.orderOut(nil)
            panel.close()
        }

        // 2. Dark error + validation hint snapshot
        do {
            let model = MessageCalendarEditorModel(draft, calendars: choices, source: "上次会议约定要带上新版原型")
            model.end = model.start.addingTimeInterval(-600)
            model.error = "该时间与已有日程冲突，请调整后重试"
            let panel = makeWindow(model: model, appearance: .darkAqua)
            try await Task.sleep(for: .milliseconds(350))
            try writeWindowPNG(panel, to: directory.appendingPathComponent("calendar-error-dark.png"))
            panel.orderOut(nil)
            panel.close()
        }

        // 3. Light saving state snapshot
        do {
            let model = MessageCalendarEditorModel(draft, calendars: choices, source: "上次会议约定要带上新版原型")
            model.saving = true
            let panel = makeWindow(model: model, appearance: .aqua)
            try await Task.sleep(for: .milliseconds(350))
            try writeWindowPNG(panel, to: directory.appendingPathComponent("calendar-saving-light.png"))
            panel.orderOut(nil)
            panel.close()
        }

        func clickPoint(_ point: NSPoint, in window: NSWindow) {
            let down = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            )!
            let active = FormPickerOverlayController.active
            let handled = active?.handleLocalEvent(down)
            precondition(
                handled == true,
                "Clicking outside the picker overlay must dismiss it and consume the click (active=\(active != nil), isPresented=\(active?.isPresented ?? false), panelWindowMatch=\(active?.panelView?.window === window), panelFrame=\(String(describing: active?.panelView.map { $0.convert($0.bounds, to: nil) })), point=\(point), isKey=\(window.isKeyWindow))"
            )
        }

        // 4. Interactive DateTimeRange floating glass overlay (verify in-window overlay, no NSPopover, and click-outside dismissal)
        for (schemeName, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            let model = MessageCalendarEditorModel(draft, calendars: choices, source: "带上新版原型")
            let panel = makeWindow(model: model, appearance: appearance)
            try await Task.sleep(for: .milliseconds(300))

            let content = panel.contentView!
            guard let rangePickerMarker = findMarker("calendar-editor-time-range-picker", in: content) else {
                throw NSError(domain: "CalendarEditorRegression", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing time range picker marker"])
            }

            clickCenter(of: rangePickerMarker, in: panel)
            try await Task.sleep(for: .milliseconds(380))
            let hasPopoverWindow = NSApp.windows.contains {
                $0 !== panel && $0.isVisible && String(describing: type(of: $0)).contains("Popover")
            }
            precondition(!hasPopoverWindow, "Time range picker must render as an in-window morphing glass overlay, not NSPopover")
            precondition(findMarker("form-picker-overlay", in: content) != nil, "Time range overlay did not open")
            precondition(findMarker("chat-form-range-start", in: content) != nil, "Range start tab missing")
            precondition(findMarker("chat-form-range-end", in: content) != nil, "Range end tab missing")
            try writeWindowPNG(panel, to: directory.appendingPathComponent("calendar-range-popover-\(schemeName).png"))

            // Click outside the floating overlay (top-left header area) to confirm and dismiss.
            clickPoint(NSPoint(x: 40, y: MessageCalendarEditor.windowSize.height - 28), in: panel)
            try await Task.sleep(for: .milliseconds(360))
            precondition(findMarker("form-picker-overlay", in: content) == nil, "Clicking outside must dismiss time range overlay")

            panel.orderOut(nil)
            panel.close()
        }
    }
}
