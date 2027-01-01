import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
import LocalStore
import Scheduler
import SwiftUI
import ToolService

/// Runs without visible windows, real calendar access, global hotkey registration or pasteboard writes.
@main @MainActor
private enum CalendarLauncherRegression {
    static let work: JSONValue = ["id": "work", "name": "Team", "account": "Office", "writable": true]
    static let home: JSONValue = ["id": "home", "name": "Team", "account": "Home", "writable": true]
    static let readOnly: JSONValue = ["id": "ro", "name": "Other", "writable": false, "isDefault": true]
    static let preferred: JSONValue = ["id": "primary", "name": "Main", "writable": true, "isDefault": true]

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        precondition(app.keychain.isIsolated)
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        try commands(app, model)
        await create(app)
        await browse()
        await multiDay()
        await paging()
        await actions(model)
        try await preview(model)
        precondition(Keychain.systemOperationCount == 0 && !NSApp.isActive)
        print("PASS: Calendar commands, Settings, backup, validation, create, conflicts, duplicate protection, cancellation, overview, search, calendar filters, actions and schedule previews")
    }

    static func commands(_ app: AppModel, _ model: LauncherModel) throws {
        let ids = ["calendar", "calendar-create", "calendar-search"]
        precondition(PanelCommand.calendarCommands.map(\.id) == ids)
        precondition(SettingsSidebarGroup.features.tabs.contains(.calendar))
        precondition(SettingsPageCommands.allTabs.contains(.calendar))
        precondition(SettingsTab.calendar.iconAsset == SettingsTab.calendar.sidebarIconAsset)
        precondition(SettingsSearchIndex.search("calendar", app: app).contains { $0.id == "ext-calendar" })
        let legacy = try JSONDecoder().decode(SettingsPreferences.self, from: Data("{}".utf8))
        precondition(legacy.searchCommandHotKeys == nil && legacy.disabledSearchCommands.isDisjoint(with: ids))
        let keywords = AppModel.searchCommands.map { $0.2 } + KeywordCommand.builtIn.map(\.keyword) + [app.settings.terminalCommandKeyword]
        for (id, keyword) in zip(ids, ["cal", "caln", "cals"]) {
            precondition(keywords.filter { $0.lowercased() == keyword }.count == 1)
            let row = model.matchSearchCommands(for: keyword, pinyinQuery: nil).first!
            precondition(row.target.identifier == id && model.keyword(for: row) == keyword)
            precondition(model.commandLink(for: row)?.id == id && app.isStandaloneSearchCommand(id))
            app.editCommand(id)
            precondition(app.settingsRouter.selectedTab == .calendar && app.settingsRouter.highlightTargetID == "command-\(id)")
            model.executeSearchCommand(row)
            guard case .calendar(let form) = model.activeForm else { fatalError("missing form") }
            precondition(form.command.rawValue == id && !form.saving)
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(kVK_Escape))!
            precondition(model.activeForm?.handle(escape, model: model) == true && model.activeForm == nil)
        }
        for (query, id) in [("今日日程", ids[0]), ("schedule", ids[0]), ("rili", ids[0]),
                            ("创建日程", ids[1]), ("Create Event", ids[1]), ("xinjianricheng", ids[1]),
                            ("搜索日程", ids[2]), ("find event", ids[2]), ("sousuoricheng", ids[2])] {
            precondition(model.matchSearchCommands(for: query, pinyinQuery: nil).contains { $0.target.identifier == id }, query)
        }
        _ = app.commandCoordinator.saveLauncherKeyword("myagenda", for: ids[2])
        precondition(model.matchSearchCommands(for: "myagenda", pinyinQuery: nil).first?.target.identifier == ids[2])
        precondition(model.enterCategoryCommand("myagenda Team"))
        guard case .calendar(let search) = model.activeForm else { fatalError("missing search") }
        precondition(search.query == "Team")
        model.closeForm()
        precondition(model.activeForm == nil)
        app.preferences.disabledSearchCommands.insert(ids[1])
        precondition(!app.isSearchCommandEnabled(ids[1]) && app.isSearchCommandEnabled(ids[0]))
        app.calendarEnabled = false
        precondition(!app.settings.enabledSources.contains(.calendar))
        precondition(PanelCommand.calendarCommands.allSatisfy { !$0.isAvailable(in: app) })
        precondition(!model.defaultBuiltInSearchCommands().contains { ids.contains($0.target.identifier) })
        var backup = ConfigurationBackupService.makeBackup(from: app)
        let shortcut = LauncherActionShortcut(code: UInt32(kVK_ANSI_J), modifiers: UInt32(cmdKey | optionKey), label: "⌥⌘ J")
        let panel = PanelCommand.calendarCommands[2]
        panel.writeHotKey(shortcut, into: &backup.preferences)
        let decoded = try ConfigurationBackupCodec.decodeAndValidate(ConfigurationBackupCodec.encode(backup))
        precondition(!decoded.appSettings.enabledSources.contains(.calendar))
        precondition(decoded.preferences.commandKeywords[ids[2]] == "myagenda")
        precondition(decoded.preferences.disabledSearchCommands.contains(ids[1]))
        precondition(panel.hotKey(in: decoded.preferences) == shortcut)
        app.settings.enabledSources.insert(.calendar)
        precondition(app.calendarEnabled && panel.isAvailable(in: app))
    }

    static func unexpected(_ request: ActionRequest) async -> ExecutionResult {
        fatalError("Unexpected tool call: \(request.tool)")
    }

    static func create(_ app: AppModel) async {
        let now = Date()
        let form = LauncherCalendar(.create, now: now)
        precondition(form.notes.isEmpty && form.start > now && form.end.timeIntervalSince(form.start) == 3600)
        form.end = form.start.addingTimeInterval(5400)
        form.updateStart(now)
        precondition(form.end.timeIntervalSince(form.start) == 5400)
        await form.load(enabled: false, using: unexpected)
        precondition(!form.canSubmit && form.loadError == LauncherCalendar.disabledMessage)
        await form.load(enabled: true) { _ in .failure("list", .permissionDenied, "denied") }
        precondition(!form.canSubmit && form.loadError == LauncherCalendar.permissionMessage)
        await form.load(enabled: true) { _ in .init(requestID: "list", status: .completed, output: [readOnly]) }
        precondition(!form.canSubmit && form.loadError != nil)
        await form.load(enabled: true) { request in
            precondition(request.tool == "calendar_list_calendars" && request.origin == .launcher)
            return .init(requestID: "list", status: .completed, output: [readOnly, work, home])
        }
        precondition(form.calendars.calendarOptions.map { $0.1 } == ["Team (Office)", "Team (Home)"])
        precondition(form.calendarID.isEmpty && !form.canSubmit)
        await form.load(enabled: true) { _ in .init(requestID: "list", status: .completed, output: [work, preferred]) }
        precondition(form.calendarID == "primary")
        precondition(form.calendars.calendarOptions.map { $0.1 } == ["Team", "Main"])
        precondition(form.calendars.allSatisfy { $0.tagImage == nil })
        await form.load(enabled: true) { _ in .init(requestID: "list", status: .completed, output: [readOnly, work]) }
        precondition(form.calendarID == "work" && form.canSubmit)
        form.title = "  "
        _ = await form.save(enabled: true, now: now, using: unexpected)
        precondition(form.inlineError == L10n.text("请填写日程标题"))
        form.title = " Review "
        _ = await form.save(enabled: true, now: now, using: unexpected)
        precondition(form.inlineError == L10n.text("须晚于当前时间"))
        form.updateStart(now.addingTimeInterval(-60))
        _ = await form.save(enabled: true, now: now, using: unexpected)
        form.updateStart(now.addingTimeInterval(3600))
        for offset in [0.0, -60.0] {
            form.end = form.start.addingTimeInterval(offset)
            _ = await form.save(enabled: true, now: now, using: unexpected)
            precondition(form.inlineError == L10n.text("须晚于开始时间"))
        }
        form.end = form.start.addingTimeInterval(3600)
        form.location = "Lab"
        form.notes = "First\nSecond"
        let conflict = await form.save(enabled: true) { request in
            precondition(form.saving && !form.canSubmit)
            _ = await form.save(enabled: true, using: unexpected)
            precondition(request.origin == .launcher && request.intent == .explicitRequest && request.tool == "calendar_create_event")
            let args = request.arguments
            precondition(args["calendar"] == "work" && args["title"] == "Review" && args["location"] == "Lab")
            precondition(args["notes"] == "First\nSecond" && args["allowConflict"] == nil)
            precondition(args["start"]?.stringValue == form.start.ISO8601Format() && args["end"]?.stringValue == form.end.ISO8601Format())
            return .failure(request.requestID, .conflict, "Clash with lunch")
        }
        precondition(!conflict && form.error == "Clash with lunch" && form.canSubmit)
        precondition(form.title == " Review " && form.location == "Lab" && form.notes == "First\nSecond" && form.calendarID == "work")
        _ = await form.save(enabled: true) { _ in .failure("create", .adapterFailure, "Offline") }
        precondition(form.error == "Offline" && form.canSubmit)
        _ = await form.save(enabled: true) { _ in .init(requestID: "create", status: .pendingVerification) }
        precondition(form.uncertain && !form.canSubmit && form.error == L10n.text("创建结果待核实，请勿重复创建。"))
        _ = await form.save(enabled: true, using: unexpected)
        let other = LauncherCalendar(.create, text: "Review")
        await other.load(enabled: true) { _ in .init(requestID: "list", status: .completed, output: [home]) }
        _ = await other.save(enabled: false, using: unexpected)
        precondition(!other.canSubmit)
        await other.load(enabled: true) { _ in .init(requestID: "list", status: .completed, output: [home]) }
        let saved = await other.save(enabled: true) { request in
            precondition(request.arguments["notes"] == nil && request.arguments["location"] == nil)
            return .init(requestID: request.requestID, status: .completed)
        }
        precondition(saved)

        // Prefilled reminder draft reuses LauncherCalendar with custom idempotent submission,
        // skips redundant calendar listing, and stays enabled even when the search command is disabled.
        let draftStart = now.addingTimeInterval(7200)
        let draft = MessageCalendarDraft(title: "产品评审", start: draftStart, end: nil, location: "302 会议室", calendar: "work", notes: nil)
        let choices = [MessageCalendarChoice(id: "personal", name: "个人", account: "iCloud", isDefault: true),
                       MessageCalendarChoice(id: "work", name: "工作", account: "iCloud")]
        var submittedDraft: MessageCalendarDraft?
        var completedCount = 0
        var shouldFailOnce = true
        let reminderForm = LauncherCalendar(
            draft: draft,
            calendars: choices,
            source: "带上新版原型",
            submission: .init(
                sourceID: "msg-42",
                submit: { edited in
                    submittedDraft = edited
                    if shouldFailOnce {
                        shouldFailOnce = false
                        return .failure("msg-42", .conflict, "与现有日程冲突")
                    }
                    return .init(requestID: "msg-42", status: .completed)
                },
                onComplete: { _ in completedCount += 1 }
            ),
            now: now
        )
        precondition(reminderForm.title == "产品评审" && reminderForm.location == "302 会议室")
        precondition(reminderForm.notes == "带上新版原型" && reminderForm.calendarID == "work")
        precondition(reminderForm.end == draft.proposedEnd && reminderForm.canSubmit && reminderForm.direct)
        precondition(reminderForm.draftSourceID == "msg-42")
        app.preferences.disabledSearchCommands.insert(CalendarCommand.create.rawValue)
        precondition(!app.isSearchCommandEnabled(CalendarCommand.create.rawValue))
        precondition(reminderForm.isEnabled(in: app))
        app.calendarEnabled = false
        precondition(!reminderForm.isEnabled(in: app))
        app.calendarEnabled = true
        app.preferences.disabledSearchCommands.remove(CalendarCommand.create.rawValue)
        await reminderForm.load(enabled: true, using: unexpected)
        precondition(reminderForm.calendars.count == 2 && reminderForm.calendarID == "work")
        let firstAttempt = await reminderForm.save(enabled: true, now: now, using: unexpected)
        precondition(!firstAttempt && reminderForm.error == "与现有日程冲突" && completedCount == 0)
        reminderForm.title = "产品原型终审"
        let secondAttempt = await reminderForm.save(enabled: true, now: now, using: unexpected)
        precondition(secondAttempt && completedCount == 1 && submittedDraft?.title == "产品原型终审")
    }

    static func browse() async {
        let now = try! Date("2026-12-20T10:00:00+08:00", strategy: .iso8601)
        let today = Calendar.current.startOfDay(for: now)
        for command in [CalendarCommand.overview, .search] {
            let form = LauncherCalendar(command, text: command == .search ? " Review " : "")
            await form.load(enabled: false, using: unexpected)
            precondition(form.loadError == LauncherCalendar.disabledMessage && form.events.isEmpty)
            for code in [ToolErrorCode.permissionDenied, .sourceDisabled] {
                await form.load(enabled: true) { _ in .failure("search", code, "failed") }
                precondition(form.loadError != nil && form.events.isEmpty && !form.loading)
            }
            await form.load(enabled: true) { _ in .init(requestID: "empty", status: .completed, output: []) }
            precondition(form.loadError == nil && form.events.isEmpty)
            await form.load(enabled: true, now: now) { request in
                precondition(request.tool == "calendar_search_events" && request.origin == .launcher)
                let args = request.arguments
                precondition(args["query"]?.stringValue == (command == .search ? "Review" : nil))
                precondition(args["includeNotes"] == true)
                let from = try! Date(args["start"]!.stringValue!, strategy: .iso8601)
                let until = try! Date(args["end"]!.stringValue!, strategy: .iso8601)
                precondition(from == today && Calendar.current.dateComponents([.day], from: from, to: until).day == 30)
                precondition(args["includeOngoing"] == true)
                return .init(requestID: request.requestID, status: .completed, output: [
                    ["title": "Yesterday", "start": .string(today.addingTimeInterval(-3600).ISO8601Format()),
                     "end": .string(today.ISO8601Format())],
                    ["title": "Overnight", "start": .string(today.addingTimeInterval(-1800).ISO8601Format()),
                     "end": .string(today.addingTimeInterval(1800).ISO8601Format())],
                    ["title": "Review", "start": .string(today.addingTimeInterval(3600).ISO8601Format()),
                     "end": .string(today.addingTimeInterval(7200).ISO8601Format()),
                     "calendar": "Team", "account": "Office", "location": "Lab", "notes": "Agenda"]
                ])
            }
            precondition(form.events.map(\.title) == ["Overnight", "Review"] && !form.loading && form.loadError == nil)
            form.moveSelection(-1)
            precondition(!form.hasPage(.earlier) && form.pageRequest == nil && form.selection == 0)
            let review = form.events[1]
            precondition(!review.hasEnded(at: review.start) && !review.hasEnded(at: review.end.addingTimeInterval(-1)))
            precondition(review.hasEnded(at: review.end) && review.hasEnded(at: review.end.addingTimeInterval(1)))
            let details = review.details
            precondition(["Review", "Team", "Office", "Lab", "Agenda"].allSatisfy { details.contains($0) })
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today)!
            await form.load(enabled: true, now: tomorrow) { request in
                precondition(request.arguments["start"] == .string(tomorrow.ISO8601Format()))
                return .init(requestID: "rollover", status: .completed, output: [])
            }
            precondition(form.events.isEmpty && !form.hasPage(.earlier))
        }
    }

    static func multiDay() async {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func day(_ index: Int) -> Date { calendar.date(byAdding: .day, value: index, to: today)! }
        let form = LauncherCalendar(.overview)
        let rows: JSONValue = [
            ["id": "single", "title": "元旦", "allDay": true, "recurring": true,
             "start": .string(day(1).ISO8601Format()), "end": .string(day(2).ISO8601Format())],
            ["id": "break", "title": "元旦（休）", "allDay": true, "writable": true,
             "start": .string(day(1).ISO8601Format()), "end": .string(day(4).ISO8601Format())],
            ["id": "meeting", "start": .string(day(2).addingTimeInterval(600).ISO8601Format()),
             "end": .string(day(3).ISO8601Format())]
        ]
        await form.load(enabled: true, now: today) { _ in .init(requestID: "days", status: .completed, output: rows) }
        precondition(form.schedule.map(\.span) == [.single, .start, .middle, .single, .end])
        precondition(form.schedule.map(\.day) == [day(1), day(1), day(2), day(2), day(3)])
        precondition(Set(form.schedule.map(\.id)).count == 5 && form.selectedEvent?.recurring == true)
        form.moveSelection(2)
        let selected = form.selectedEvent!
        precondition(selected.eventID == "break" && selected.start == day(1) && selected.end == day(4))
        precondition(CalendarScheduleRow.rows(for: [selected], from: day(2), until: day(4)).map(\.span) == [.middle, .end])
        _ = await form.delete(selected) { request in
            precondition(request.arguments["id"] == "break")
            return .init(requestID: request.requestID, status: .completed)
        }
        precondition(form.schedule.count == 2 && form.selectedEvent?.eventID == "meeting")

        // An occurrence spanning a page boundary continues even if no new events start there.
        let long = LauncherCalendar(.overview)
        await long.load(enabled: true, now: today) { _ in
            .init(requestID: "long", status: .completed, output: [
                ["id": "trip", "allDay": true, "start": .string(day(0).ISO8601Format()),
                 "end": .string(day(31).ISO8601Format())]
            ])
        }
        precondition(long.schedule.count == 30 && long.schedule.last?.span == .middle)
        long.selection = 29
        long.moveSelection(1)
        await long.loadPage(long.pageRequest!) { _ in .init(requestID: "more", status: .completed, output: []) }
        precondition(long.schedule.count == 31 && long.selectedRow?.span == .end && long.selectedRow?.day == day(30))

        precondition(MingCute.hasSymbol("repeat") && MingCute.image("repeat").isTemplate)
        for scheme in [ColorScheme.light, .dark] {
            for span in [CalendarScheduleRow.Span.single, .start, .middle, .end] {
                let view = HStack(spacing: LauncherLayout.rowIconSpacing) {
                    CalendarDayMarker(span: span, color: .purple)
                    Rectangle().fill(Color.black).frame(width: 1, height: 12)
                }.padding(.horizontal, DSLauncherSizing.contentRailInset)
                    .environment(\.displayScale, 2).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
                func alpha(_ x: Int) -> CGFloat { image.colorAt(x: x, y: 22)!.alphaComponent }
                precondition(image.pixelsHigh == 44 && image.pixelsWide == 134)
                precondition(alpha(36) > 0.9 && alpha(79) > 0.9 && (0.1...0.25).contains(alpha(58)))
                precondition((alpha(29) > 0.2) == (span == .middle || span == .end))
                precondition((alpha(86) > 0.2) == (span == .middle || span == .start))
                precondition(alpha(95) == 0 && alpha(96) > 0.9, "Time rail must remain at 48 pt, got \(alpha(95)) / \(alpha(96))")
            }
        }
        print("PASS: four calendar spans, exclusive end, selection, deletion and 48 pt time rail in both appearances")
    }

    static func paging() async {
        let form = LauncherCalendar(.overview, text: " Review ")
        let today = Calendar.current.startOfDay(for: Date())
        let time = today.ISO8601Format()
        func event(_ index: Int) -> JSONValue {
            let date = today.addingTimeInterval(Double(index) * 60)
            return ["id": "series", "calendarID": "work", "title": "Review", "recurring": true,
                    "cursor": .string("event-\(index)"), "occurrence": .string(date.ISO8601Format()),
                    "start": .string(date.ISO8601Format()), "end": .string(date.addingTimeInterval(3600).ISO8601Format())]
        }
        await form.loadGroups(enabled: true) { _ in .init(requestID: "groups", status: .completed, output: [work]) }
        form.toggleGroup("work")
        var end: JSONValue?
        await form.load(enabled: true, now: today) { request in
            precondition(request.arguments["start"] == .string(time) && request.arguments["limit"] == 100)
            precondition(request.arguments["includeOngoing"] == true)
            end = request.arguments["end"]
            return .init(requestID: "first", status: .completed, output: .array((0..<100).map(event)))
        }
        form.selection = 99
        for page in 1...6 {
            form.moveSelection(1)
            let request = form.pageRequest!
            form.requestPage(.earlier)
            precondition(request == form.pageRequest)
            await form.loadPage(request) { action in
                let args = action.arguments
                precondition(args["calendarIDs"] == ["work"] && args["query"] == "Review")
                precondition(args["end"] == end && args["descending"] == false)
                precondition(args["cursor"] == .string("event-\(page * 100 - 1)"))
                let rows = (page * 100..<(page + 1) * 100).map(event)
                return .init(requestID: "next", status: .completed, output: .array(rows))
            }
            precondition(form.selectedEvent?.cursor == "event-\(page * 100)")
            precondition(form.events.count <= CalendarWindow.capacity && form.pageRequest == nil)
            form.selection = form.events.count - 1
        }
        precondition(form.events.first?.cursor == "event-100")
        let selected = form.selectedEvent?.id
        form.selection = 0
        form.moveSelection(-1)
        await form.loadPage(form.pageRequest!) { action in
            precondition(action.arguments["descending"] == true && action.arguments["cursor"] == "event-100")
            precondition(action.arguments["start"] == .string(time) && action.arguments["includeOngoing"] == true)
            return .init(requestID: "previous", status: .completed, output: [event(100), event(99), event(98)])
        }
        precondition(form.events.first?.cursor == "event-98" && form.events.count == CalendarWindow.capacity)
        precondition(Set(form.events.compactMap(\.cursor)).count == form.events.count)
        precondition(form.selectedEvent?.id != selected && form.selectedEvent?.cursor == "event-99")
        precondition(!form.hasPage(.earlier))
        let retained = form.selectedEvent?.id
        var windows: [JSONValue] = []
        form.requestPage(.later)
        await form.loadPage(form.pageRequest!) { action in
            if let last = windows.last { precondition(last["end"] == action.arguments["start"]) }
            windows.append(action.arguments)
            return .init(requestID: "gap", status: .completed, output: [])
        }
        precondition(windows.count == 3 && form.paused == [.later] && form.selectedEvent?.id == retained)
        form.requestPage(.later)
        var failed: JSONValue?
        await form.loadPage(form.pageRequest!) { action in
            failed = action.arguments
            return .failure("failed", .adapterFailure, "retry")
        }
        precondition(form.pageErrors[.later] != nil && form.selectedEvent?.id == retained)
        form.requestPage(.later)
        await form.loadPage(form.pageRequest!) { action in
            precondition(action.arguments == failed)
            form.query = "another search"
            return .init(requestID: "stale", status: .completed, output: [event(-10)])
        }
        precondition(form.events.isEmpty && form.loading && form.pageRequest == nil && form.pageErrors.isEmpty)
        await form.load(enabled: true) { _ in .init(requestID: "empty", status: .completed, output: []) }
        form.requestPage(.earlier)
        precondition(form.pageRequest == nil && !form.hasPage(.earlier))
        form.requestPage(.later)
        await form.loadPage(form.pageRequest!) { _ in
            form.clearGroups()
            return .init(requestID: "stale", status: .completed, output: [event(12)])
        }
        precondition(form.events.isEmpty && form.loading && form.pageRequest == nil)
    }

    static func actions(_ model: LauncherModel) async {
        model.app.preferences.disabledSearchCommands.remove(CalendarCommand.create.rawValue)
        let form = LauncherCalendar(.search, text: "Review")
        model.activeForm = .calendar(form)
        func press(_ key: Int, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(key))!
            precondition(model.activeForm?.handle(event, model: model) == true)
        }
        await form.loadGroups(enabled: true) { request in
            precondition(request.tool == "calendar_list_calendars")
            return .init(requestID: request.requestID, status: .completed, output: [work, home, readOnly])
        }
        press(kVK_ANSI_P, .command)
        precondition(form.filter.isPresented && form.filter.matches.count == 4)
        form.filter.query = "Office"
        precondition(form.filter.matches == [.tag("work")])
        press(kVK_Return)
        precondition(form.filterTitle == "Team (Office)")
        form.filter.query = "Other"
        press(kVK_Return)
        press(kVK_Escape)
        precondition(!form.filter.isPresented && form.selectedIDs == ["ro", "work"])
        let occurrence = "2026-12-22T09:00:00+08:00"
        await form.load(enabled: true, now: try! Date(occurrence, strategy: .iso8601)) { request in
            precondition(request.arguments["calendarIDs"] == ["ro", "work"] && request.arguments["query"] == "Review")
            return .init(requestID: request.requestID, status: .completed, output: [
                ["id": "series", "title": "Review", "start": "2026-12-22T10:00:00+08:00",
                 "end": "2026-12-22T11:00:00+08:00", "occurrence": .string(occurrence), "recurring": true,
                 "calendarID": "work", "writable": true, "location": "Lab", "notes": "Agenda"],
                ["id": "ro", "title": "Review", "start": "2026-12-23T00:00:00+08:00",
                 "end": "2026-12-24T00:00:00+08:00", "allDay": true, "calendarID": "ro", "writable": false]
            ])
        }
        let target = form.events[0]
        precondition(model.primaryLauncherAction?.title == "打开日历")
        precondition(model.secondaryActions.map(\.title) == ["新建日程", "编辑日程", "复制日程", "删除日程"])
        precondition(model.secondaryActions.last?.isNegative == true)
        press(kVK_ANSI_K, .command)
        precondition(model.isActionsMenuPresented)
        press(kVK_DownArrow)
        precondition(model.actionSelection == 1 && form.selection == 0)
        model.actionSearchQuery = L10n.text("编辑日程")
        precondition(model.filteredSecondaryActions.count == 1)
        press(kVK_Return)
        guard case .calendar(let editor) = model.activeForm else { fatalError() }
        precondition(editor.original?.id == target.id && !editor.canSubmit && editor.notes == "Agenda")
        editor.location = ""
        editor.notes = "Revised"
        let saved = await editor.save(enabled: true) { request in
            precondition(request.tool == "calendar_update_event" && request.origin == .launcher)
            precondition(request.arguments == ["id": "series", "occurrence": .string(occurrence),
                                               "location": "", "notes": "Revised"])
            return .init(requestID: request.requestID, status: .completed)
        }
        precondition(saved)
        press(kVK_Escape)
        precondition(model.calendarBrowser === form && form.query == "Review")
        press(kVK_DownArrow)
        precondition(model.secondaryActions.map(\.title) == ["新建日程", "复制日程"])
        let stale = await form.delete(target, using: unexpected)
        precondition(stale == nil)
        press(kVK_UpArrow)
        for status in [ExecutionStatus.rejected, .completed] {
            _ = await form.delete(target) { request in
                precondition(request.tool == "calendar_delete_event" && request.origin == .launcher)
                precondition(request.arguments == ["id": "series", "occurrence": .string(occurrence)])
                return .init(requestID: request.requestID, status: status)
            }
            precondition(form.events.count == (status == .completed ? 1 : 2))
        }
        let day = Calendar.current.startOfDay(for: Date())
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let holiday = LauncherCalendarEvent(["id": "holiday", "title": "All day", "writable": true, "allDay": true,
                                             "start": .string(day.ISO8601Format()), "end": .string(tomorrow.ISO8601Format())])!
        let allDay = LauncherCalendar(.search, editing: holiday)
        precondition(allDay.dayField.dateRangeComponents(allDay.dayRange)?.end == day)
        allDay.dayRange = allDay.dayField.partialDateRangeString(start: day)
        precondition(!allDay.canSubmit)
        allDay.dayRange = allDay.dayField.dateRangeString(start: day, end: tomorrow)
        precondition(allDay.canSubmit && allDay.end == Calendar.current.date(byAdding: .day, value: 2, to: day))
        form.clearGroups()
        precondition(form.selectedIDs.isEmpty && form.selectedEvent == nil)
        press(kVK_ANSI_N, .command)
        guard case .calendar(let create) = model.activeForm else { fatalError() }
        precondition(create.command == .create && create.parent === form)
        model.closeForm()
        form.query = "Review"
        precondition(!form.backspaceOnEmpty(in: model) && model.calendarBrowser === form)
        form.query = ""
        form.toggleGroup("work")
        precondition(form.selectedIDs == ["work"])
        press(kVK_Delete)
        precondition(form.selectedIDs.isEmpty && model.calendarBrowser === form)
        press(kVK_Delete)
        precondition(model.activeForm == nil)
    }

    static func preview(_ model: LauncherModel) async throws {
        let form = LauncherCalendar(.overview)
        model.activeForm = .calendar(form)
        let now = Date()
        let today = Calendar.current.startOfDay(for: now)
        let start = now.addingTimeInterval(55 * 60)
        let holiday = Calendar.current.date(byAdding: .day, value: 2, to: Calendar.current.startOfDay(for: now))!
        await form.loadGroups(enabled: true) { _ in
            .init(requestID: "groups", status: .completed, output: [
                ["id": "home", "name": "个人", "account": "iCloud", "colorRGB": [0.08, 0.57, 0.78], "writable": true],
                ["id": "days", "name": "节假日", "colorRGB": [0.78, 0.19, 0.82], "writable": false],
                ["id": "work", "name": "工作", "colorRGB": [0.12, 0.68, 0.42], "writable": true]
            ])
        }
        await form.load(enabled: true) { _ in
            .init(requestID: "preview", status: .completed, output: [
                ["id": "past", "title": "项目例会", "calendarID": "home", "calendar": "个人",
                 "start": .string(today.ISO8601Format()), "end": .string(now.ISO8601Format())],
                ["id": "movie", "title": "《城市之光》周末电影放映与映后交流（城西文化中心一号放映厅）",
                 "start": .string(start.ISO8601Format()), "end": .string(start.addingTimeInterval(9060).ISO8601Format()),
                 "calendarID": "home", "writable": true, "calendar": "个人", "account": "iCloud", "location": "城西文化中心 4 楼"],
                ["id": "holiday", "title": "冬至", "allDay": true, "calendar": "节假日", "calendarID": "days",
                 "start": .string(holiday.ISO8601Format()), "end": .string(holiday.addingTimeInterval(86400).ISO8601Format())],
                ["id": "series", "title": "设计周会", "calendarID": "work", "recurring": true,
                 "start": .string(holiday.addingTimeInterval(36000).ISO8601Format()),
                 "end": .string(holiday.addingTimeInterval(39600).ISO8601Format())]
            ])
        }
        precondition(form.nextEvent(at: now)?.eventID == "movie" && form.nextEvent(at: start)?.eventID == "holiday")
        precondition(form.nextEvent(at: holiday.addingTimeInterval(40000)) == nil)
        let size = NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        for scheme in [ColorScheme.light, .dark] {
            let panel = LauncherPanel()
            panel.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            panel.setContentSize(size)
            let browser = LauncherCalendarBrowser(model: model, form: form) { EmptyView() }
            let view = LauncherView(model: model, presentation: presentation).withActions(browser)
                .frame(width: size.width, height: size.height)
                .background(scheme == .light ? Color.white : Color(white: 0.13))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            panel.contentView = host
            for state in ["schedule", "filter", "actions"] {
                if state == "filter" { form.toggleFilter(model) }
                if state == "actions" { precondition(model.toggleActionsMenu()) }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(400))
                host.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive && host.bounds.size == size)
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let url = URL(filePath: "build/calendar-\(state)-\(scheme).png")
                try bitmap.representation(using: .png, properties: [:])?.write(to: url)
            }
            model.closeActionsMenu()
        }
    }
}
