import AppKit
import Carbon.HIToolbox
import Contracts
import DirectActions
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
        let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        try commands(app, model)
        await create()
        await browse()
        try await preview(model)
        print("PASS: Calendar commands, Settings, backup, validation, create, conflicts, duplicate protection, cancellation, overview and search")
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

    static func create() async {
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
        precondition(form.calendars.calendarOptions.map { $0.1 } == ["Team · Office", "Team · Home"])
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
    }

    static func browse() async {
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
            await form.load(enabled: true) { request in
                precondition(request.tool == "calendar_search_events" && request.origin == .launcher)
                let args = request.arguments
                precondition(args["query"]?.stringValue == (command == .search ? "Review" : nil))
                precondition(args["includeNotes"] == true)
                let from = try! Date(args["start"]!.stringValue!, strategy: .iso8601)
                let until = try! Date(args["end"]!.stringValue!, strategy: .iso8601)
                precondition(Calendar.current.dateComponents([.day], from: from, to: until).day == (command == .search ? 365 : 7))
                return .init(requestID: request.requestID, status: .completed, output: [
                    ["title": "Review", "start": "2026-12-20T09:00:00+08:00", "end": "2026-12-20T10:00:00+08:00",
                     "calendar": "Team", "account": "Office", "location": "Lab", "notes": "Agenda"]
                ])
            }
            precondition(form.events.count == 1 && !form.loading && form.loadError == nil)
            let details = form.events[0].details
            precondition(["Review", "Team", "Office", "Lab", "Agenda"].allSatisfy { details.contains($0) })
        }
    }

    static func preview(_ model: LauncherModel) async throws {
        model.app.preferences.disabledSearchCommands.remove(CalendarCommand.create.rawValue)
        let form = LauncherCalendar(.overview)
        await form.load(enabled: true) { _ in
            .init(requestID: "preview", status: .completed, output: [
                ["id": "series", "title": "《城市之光》周末电影放映与映后交流（城西文化中心一号放映厅）",
                 "start": "2026-12-20T13:40:00+08:00", "end": "2026-12-20T16:11:00+08:00",
                 "calendar": "个人", "account": "iCloud", "location": "城西文化中心 4 楼",
                 "notes": "https://example.com/tickets/review?event=20261220\n放映结束后有导演交流会"],
                ["id": "series", "title": "冬至", "allDay": true,
                 "start": "2026-12-22T00:00:00+08:00", "end": "2026-12-23T00:00:00+08:00"]
            ])
        }
        let first = form.events[0], second = form.events[1]
        precondition(first.id != second.id && first.listTitle == first.title)
        precondition(first.metadata.compactMap(\.value) == [first.timeRange, "个人 · iCloud", first.location])
        precondition(second.metadata.compactMap(\.value) == [second.timeRange])
        precondition(second.listSubtitle?.contains(L10n.text("全天")) == true)
        let originalSelection = model.selection
        let size = NSSize(width: LauncherLayout.toolbarWidth, height: LauncherLayout.expandedHeight)
        for scheme in [ColorScheme.light, .dark] {
            let panel = LauncherPanel()
            panel.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            panel.setContentSize(size)
            let view = LauncherCalendarBrowser(model: model, form: form) { EmptyView() }
                .frame(width: size.width, height: size.height)
                .background(scheme == .light ? Color.white : Color(white: 0.13))
                .environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: view)
            panel.contentView = host
            for index in 0...1 {
                form.moveSelection(index == 0 ? -1 : 1)
                precondition(form.selection == index && model.selection == originalSelection)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(150))
                host.layoutSubtreeIfNeeded()
                precondition(!panel.isVisible && !NSApp.isActive && host.bounds.size == size)
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let url = URL(filePath: "build/calendar-browser-\(scheme)-\(index).png")
                try bitmap.representation(using: .png, properties: [:])?.write(to: url)
            }
        }
    }
}
