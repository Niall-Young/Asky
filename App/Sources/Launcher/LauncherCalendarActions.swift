import AppKit
import Carbon.HIToolbox
import Contracts
import ToolService

enum CalendarOperation: Equatable {
    case open, create, edit, copy, delete
}

extension LauncherModel {
    var calendarBrowser: LauncherCalendar? {
        guard case .calendar(let form) = activeForm, !form.isEditor else { return nil }
        return form
    }

    var openCalendarAction: LauncherAction {
        LauncherAction(title: "打开日历", icon: "calendar", actionIcon: .application(bundleID: "com.apple.iCal"),
                       shortcut: actionPreferences.shortcut(.execute).label, kind: .calendar(.open), table: .localizable)
    }

    func calendarActions(_ form: LauncherCalendar) -> [LauncherAction] {
        var actions: [LauncherAction] = []
        if app.isSearchCommandEnabled(CalendarCommand.create.rawValue) {
            actions.append(LauncherAction(title: "新建日程", icon: "plus", shortcut: "⌘ N",
                                          kind: .calendar(.create), table: .localizable))
        }
        guard app.isSearchCommandEnabled(form.command.rawValue), let event = form.selectedEvent else { return actions }
        if event.target != nil {
            actions.append(LauncherAction(title: "编辑日程", icon: "edit-3", shortcut: "⌘ E",
                                          kind: .calendar(.edit), table: .localizable))
        }
        actions.append(LauncherAction(title: "复制日程", icon: "copy", shortcut: "⌘ ↵",
                                      kind: .calendar(.copy), table: .localizable))
        if event.target != nil {
            actions.append(LauncherAction(title: "删除日程", icon: "trash", shortcut: nil,
                                          kind: .calendar(.delete), table: .localizable))
        }
        return actions
    }

    func performCalendarOperation(_ operation: CalendarOperation) {
        guard let form = calendarBrowser, !form.saving else { return }
        closeActionsMenu()
        form.filter.close()
        if operation == .open {
            if ToolService.performCardAction(.init(kind: .openCalendar, label: openCalendarAction.localizedTitle),
                                             memoryRoot: app.memory.root) {
                onHide()
            } else {
                showToast(L10n.format("无法打开应用“%@”", L10n.text("日历")), kind: .error)
            }
            return
        }
        if operation == .create {
            guard app.isSearchCommandEnabled(CalendarCommand.create.rawValue) else { return }
            activeForm = .calendar(LauncherCalendar(.create, direct: form.direct, parent: form))
            return
        }
        guard app.isSearchCommandEnabled(form.command.rawValue), let event = form.selectedEvent else { return }
        if operation == .copy {
            if ToolService.copyPluginText(event.details) { showToast(L10n.text("已复制"), kind: .success) }
            else { showToast(L10n.text("复制失败", table: .plugins), kind: .error) }
            return
        }
        guard event.target != nil else { return }
        if operation == .edit {
            activeForm = .calendar(LauncherCalendar(form.command, direct: form.direct, parent: form, editing: event))
            return
        }
        guard operation == .delete, !isConfirmingAction else { return }
        // ToolService presents its native destructive confirmation for this exact occurrence.
        isConfirmingAction = true
        Task { @MainActor in
            defer { isConfirmingAction = false }
            guard calendarBrowser === form,
                  let result = await form.delete(event, using: { await self.submitCalendar($0, for: form.command) }),
                  calendarBrowser === form else { return }
            switch result.status {
            case .completed: showToast(L10n.text("已删除"), kind: .success)
            case .cancelled: break
            case .pendingVerification:
                showToast(L10n.text("请在日历中核实操作结果"), kind: .error)
                form.refreshRevision &+= 1
            default:
                if result.error?.code != .userRejected {
                    showToast(result.error?.message ?? L10n.text("请在日历中核实操作结果"), kind: .error)
                }
            }
        }
    }
}

extension LauncherCalendar {
    func backspaceOnEmpty(in model: LauncherModel) -> Bool {
        guard !isEditor, query.isEmpty, !saving else { return false }
        if !selectedIDs.isEmpty {
            clearGroups()
            return true
        }
        model.closeForm()
        return true
    }

    func handle(_ event: NSEvent, model: LauncherModel) -> Bool {
        if event.type == .leftMouseDown, model.isActionsMenuPresented,
           !model.actionsMenuFrame.contains(event.locationInWindow) { model.closeActionsMenu() }
        guard event.type == .keyDown, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        func matches(_ key: LocalShortcutAction) -> Bool { model.actionPreferences.shortcut(key).matches(event) }
        if matches(.typeFilter) {
            if !event.isARepeat { toggleFilter(model) }
            return true
        }
        if matches(.launcherMore) {
            if !event.isARepeat { model.toggleActionsMenu() }
            return true
        }
        if filter.isPresented { return filter.handleKey(event, toggle: toggleGroup, clear: clearGroups) }
        if matches(.launcherEscape) || event.keyCode == kVK_Escape {
            if model.isActionsMenuPresented { model.closeActionsMenu() }
            else { model.closeForm() }
            return true
        }
        if matches(.launcherUp) || matches(.launcherDown) {
            let delta = matches(.launcherUp) ? -1 : 1
            if model.isActionsMenuPresented { model.move(delta) } else { moveSelection(delta) }
            return true
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if matches(.execute) {
            if !event.isARepeat {
                if model.isActionsMenuPresented { model.performHighlightedAction() }
                else { model.performCalendarOperation(.open) }
            }
            return true
        }
        if !model.isActionsMenuPresented, matches(.back), backspaceOnEmpty(in: model) { return true }
        guard !model.isActionsMenuPresented, modifiers == .command else { return false }
        let operation: CalendarOperation
        switch Int(event.keyCode) {
        case kVK_ANSI_N: operation = .create
        case kVK_ANSI_E: operation = .edit
        case kVK_Return, kVK_ANSI_KeypadEnter: operation = .copy
        default: return false
        }
        if !event.isARepeat { model.performCalendarOperation(operation) }
        return true
    }
}
