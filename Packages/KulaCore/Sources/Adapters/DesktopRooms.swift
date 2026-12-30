import Contracts
import Foundation
import ToolService

extension DesktopWindows {
    func capturePlan(_ a: JSONValue) throws -> DesktopWrite {
        guard let save = config.saveWindowRoom else {
            throw ToolError(.unavailable, CoreLocalization.text("当前上下文不支持保存多窗口场景"))
        }
        let name = try Args.requiredString(a, "name")
        let keyword = try Args.string(a["keyword"], "keyword", required: false)
        let preview = ConfirmationPreview(target: name, changes: [CoreLocalization.text("采集当前可见窗口并保存为多窗口场景")])
        return DesktopWrite(definition, preview) {
            try bridge.check(domain)
            let captured: [WindowRoomCapturedWindow]
            do { captured = try await bridge.runtime.capture() }
            catch WindowSearchError.accessibility { throw axDenied() }
            let items = captured.filter { !$0.isFullScreen }.map { win in
                WindowRoomItem(bundleIdentifier: win.bundleIdentifier, applicationName: win.applicationName,
                               applicationPath: win.applicationPath.isEmpty ? nil : win.applicationPath,
                               windowTitleHint: win.windowTitle.isEmpty ? nil : win.windowTitle,
                               windowIndex: win.appRank, display: win.display, placement: .relative(win.normalizedRect))
            }
            guard !items.isEmpty else { throw ToolError(.targetNotFound, CoreLocalization.text("当前没有可采集的普通应用窗口")) }
            let room = WindowRoom(name: name, items: items, keyword: keyword)
            try Task.checkCancellation()
            try bridge.check(domain)
            try save(room)
            return desktopResult("captureRoom", "completed", ["id": .string(room.id.uuidString), "name": .string(name),
                "windowCount": .number(Double(items.count)), "apps": .array(room.uniqueApplicationNames.map(JSONValue.string))])
        }
    }

    private func room(_ a: JSONValue) throws -> WindowRoom {
        guard ["id", "roomRef", "name"].filter({ a[$0] != nil }).count == 1 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("请提供多窗口场景的 id 或名称"))
        }
        let rooms = config.windowRooms()
        if let id = (a["id"] ?? a["roomRef"])?.stringValue, let match = rooms.first(where: { $0.id == UUID(uuidString: id) }) {
            return match
        }
        if let name = a["name"]?.stringValue {
            let exact = rooms.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            let matches = exact.isEmpty ? WindowRoomMatcher.match(query: name, in: rooms).map(\.room) : exact
            if matches.count > 1 { throw ToolError(.ambiguousTarget, CoreLocalization.text("请提供多窗口场景的 id 或名称")) }
            if let match = matches.first { return match }
        }
        throw ToolError(.targetNotFound, CoreLocalization.text("未找到匹配的多窗口场景"))
    }

    func restorePlan(_ a: JSONValue) async throws -> DesktopWrite {
        let selected = try room(a)
        let kept = Set(selected.items.map(\.bundleIdentifier))
        // The Launcher orchestrator normally enumerates all current processes after placement.
        // For tools, freeze that set before approval and never hide newly started applications.
        let hide = selected.hideOtherWindows ? await bridge.runtime.running().filter {
            !$0.hidden && !kept.contains($0.bundleID) && !bridge.hidden($0.path)
        } : []
        var changes = selected.uniqueApplicationNames
        if !hide.isEmpty { changes.append(contentsOf: [CoreLocalization.text("隐藏应用")] + hide.map(\.label)) }
        return DesktopWrite(definition, .init(target: selected.name, changes: changes), fresh: selected.hideOtherWindows) {
            try bridge.check(domain)
            guard try room(a) == selected else { throw staleTarget() }
            for process in hide { _ = try await bridge.validate(process) }
            var layout = selected
            layout.hideOtherWindows = false
            let report: WindowRoomRestoreReport
            do { report = try await bridge.runtime.restore(layout, config.windowTilingOptions()) }
            catch WindowSearchError.accessibility { throw axDenied() }
            var hidden = 0
            for process in hide {
                try Task.checkCancellation()
                try bridge.check(domain)
                guard (try? await bridge.validate(process)) != nil else { continue }
                let result = try? await bridge.runtime.processAction("hide", process, nil)
                if result?.output["status"] == "completed" { hidden += 1 }
            }
            return Self.receipt(report, room: selected, hidden: hidden, missed: hide.count - hidden)
        }
    }

    static func receipt(_ report: WindowRoomRestoreReport, room: WindowRoom, hidden: Int, missed: Int) -> AdapterOutput {
        var groups: [String: [JSONValue]] = [:]
        var details: [JSONValue] = []
        for item in room.items {
            let result = report.results.first { $0.itemID == item.id }
            let outcome: (String, String, Bool) = switch result?.outcome {
            case .placed(let fallback): ("restored", "placed", fallback)
            case .launchedAndPlaced(let fallback): ("restored", "launchedAndPlaced", fallback)
            case .degradedNotResizable(let fallback): ("restored", "degradedNotResizable", fallback)
            case .skippedFullScreen: ("skipped", "fullScreen", false)
            case .skippedNotRunning: ("skipped", "notRunning", false)
            case .skippedNotMovable: ("skipped", "notMovable", false)
            case .skippedUnavailable: ("failed", "unavailable", false)
            case nil: ("failed", "missingResult", false)
            }
            let row: JSONValue = ["itemID": .string(item.id.uuidString), "application": .string(item.applicationName),
                "bundleID": .string(item.bundleIdentifier), "windowIndex": .number(Double(item.windowIndex)),
                "status": .string(outcome.0), "reason": .string(outcome.1), "fellBackToPrimary": .bool(outcome.2)]
            groups[outcome.0, default: []].append(row)
            details.append(row)
        }
        let status = groups["restored"] == nil ? "failed" :
            (groups.count > 1 || missed > 0 || report.degradedCount > 0 ? "partial" : "completed")
        return desktopResult("restoreRoom", status, [
            "id": .string(room.id.uuidString), "name": .string(room.name), "windowCount": .number(Double(room.items.count)),
            "restored": .array(groups["restored"] ?? []), "skipped": .array(groups["skipped"] ?? []),
            "failed": .array(groups["failed"] ?? []), "perTarget": .array(details),
            "hiddenOtherAppCount": .number(Double(hidden)), "unhiddenCount": .number(Double(missed)),
        ])
    }
}
