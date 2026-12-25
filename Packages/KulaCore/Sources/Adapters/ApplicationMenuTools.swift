import AppKit
import Contracts
import Foundation
import ToolService

private func mapMenuSearchError(_ error: Error) -> Error {
    if let toolError = error as? ToolError { return toolError }
    guard let menuError = error as? ApplicationMenuSearchError else {
        return ToolError(.adapterFailure, error.localizedDescription)
    }
    switch menuError {
    case .accessibility:
        return ToolError(.permissionDenied, CoreLocalization.text("需要辅助功能权限"))
    case .unavailable:
        return ToolError(.targetNotFound, CoreLocalization.text("目标应用未运行"))
    case .actionFailed:
        return ToolError(.adapterFailure, CoreLocalization.text("无法执行此系统动作"))
    case .forbiddenTarget(let target):
        return ToolError(.permissionDenied, CoreLocalization.format("%@：%@", CoreLocalization.text("macOS 拒绝了此操作"), target))
    }
}

private func parseTargetProcessID(_ arguments: JSONValue) throws -> pid_t? {
    guard let raw = arguments["pid"], raw != .null else { return nil }
    guard let num = raw.numberValue, num.isFinite, num > 0, num <= Double(Int32.max) else {
        throw ToolError(.invalidArguments, CoreLocalization.format("参数 %@ 类型无效", "pid"))
    }
    return pid_t(num)
}

/// Pure matching helper for resolving a menu item by full path, breadcrumb+title, or exact title.
enum ApplicationMenuPathMatcher {
    static func match(_ query: String, in entries: [ApplicationMenuSnapshot.Entry]) throws -> ApplicationMenuSnapshot.Entry {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.format("缺少参数 %@", "menuPath"))
        }
        let normalizedQuery = normalizePath(trimmed)

        let fullMatches = entries.filter { normalizePath($0.fullPath) == normalizedQuery }
        if fullMatches.count == 1 { return fullMatches[0] }

        let titleMatches = entries.filter { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }
        if titleMatches.count == 1 { return titleMatches[0] }
        if titleMatches.count > 1 {
            let options = titleMatches.prefix(5).map(\.fullPath).joined(separator: " / ")
            throw ToolError(.ambiguousTarget, CoreLocalization.format("%@：%@", trimmed, options))
        }

        let ranked = ApplicationMenuSnapshot.results(from: entries, query: trimmed)
        if let top = ranked.first, let entry = entries.first(where: { $0.id == top.target.identifier }) {
            if ranked.count == 1 || (ranked.count > 1 && ranked[0].score - ranked[1].score >= 20) {
                return entry
            }
            let options = ranked.prefix(5).compactMap { result in
                entries.first(where: { $0.id == result.target.identifier })?.fullPath
            }.joined(separator: " / ")
            throw ToolError(.ambiguousTarget, CoreLocalization.format("%@：%@", trimmed, options))
        }
        throw ToolError(.targetNotFound, CoreLocalization.format("%@：%@", CoreLocalization.text("无法执行此系统动作"), trimmed))
    }

    private static func normalizePath(_ raw: String) -> String {
        raw.replacingOccurrences(of: "->", with: "›")
            .replacingOccurrences(of: ">", with: "›")
            .replacingOccurrences(of: "/", with: "›")
            .split(separator: "›")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .joined(separator: " › ")
    }
}

/// Silently enumerates the menu bar tree of a background running application via Accessibility on GCD
/// without activating or bringing the target application to the foreground.
public struct ApplicationMenuSearchTool: ToolAdapter {
    public init() {}

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "app_menu_search",
            summary: "静默检索指定后台应用的菜单栏命令树（不激活目标窗口，自动拦截系统设置、密码管理器等高危目标）",
            inputSchema: Args.schema([
                "bundleID": ["type": "string", "description": "目标应用的 Bundle Identifier，例如 com.apple.Safari"],
                "appName": ["type": "string", "description": "目标应用的名称，例如 Safari 或 Finder"],
                "pid": ["type": "integer", "description": "目标应用的进程 PID"],
                "query": ["type": "string", "description": "可选菜单关键词（支持中英文、拼音与层级路径）；留空返回菜单列表"],
                "limit": Args.intProp,
            ], required: []),
            source: .windowManagement,
            effect: .read,
            confirmation: .never,
            externallyExposable: true
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let bundleID = try Args.string(a["bundleID"], "bundleID", required: false)
        let appName = try Args.string(a["appName"], "appName", required: false)
        let pid = try parseTargetProcessID(a)
        let query = (try Args.string(a["query"], "query", required: false)) ?? ""
        let limit = Args.int(a["limit"], default: 40, max: 200)

        do {
            let app = try ToolService.resolveBackgroundApplication(
                bundleIdentifier: bundleID,
                appName: appName,
                processIdentifier: pid
            )
            let snapshot = try await ToolService.backgroundApplicationMenuSnapshot(for: app)
            let ranked = ApplicationMenuSnapshot.results(from: snapshot.entries, query: query).prefix(limit)
            let items: [JSONValue] = ranked.compactMap { result in
                guard let entry = snapshot.entry(for: result.target.identifier) else { return nil }
                var obj: [String: JSONValue] = [
                    "id": .string(entry.id),
                    "title": .string(entry.title),
                    "path": .array(entry.path.map(JSONValue.string)),
                    "breadcrumb": .string(entry.breadcrumb),
                    "fullPath": .string(entry.fullPath),
                ]
                if let shortcut = entry.shortcut { obj["shortcut"] = .string(shortcut) }
                return .object(obj)
            }
            return AdapterOutput(
                output: [
                    "application": .string(snapshot.applicationName),
                    "bundleID": .string(app.bundleIdentifier ?? ""),
                    "pid": .number(Double(snapshot.processIdentifier)),
                    "truncated": .bool(snapshot.isTruncated),
                    "items": .array(items),
                ],
                targets: [TargetRef(kind: "application", identifier: app.bundleIdentifier ?? "\(snapshot.processIdentifier)")]
            )
        } catch {
            throw mapMenuSearchError(error)
        }
    }
}

/// Silently triggers a menu bar item of a background running application via `kAXPressAction` on GCD
/// without activating or stealing focus. Always requires native confirmation before executing.
public struct ApplicationMenuClickTool: ToolAdapter {
    public init() {}

    public var definition: ToolDefinition {
        ToolDefinition(
            name: "app_menu_click",
            summary: "在后台静默触发指定应用的菜单项（不激活窗口，需用户确认，自动拦截高危系统与密码库目标）",
            inputSchema: Args.schema([
                "bundleID": ["type": "string", "description": "目标应用的 Bundle Identifier"],
                "appName": ["type": "string", "description": "目标应用的名称"],
                "pid": ["type": "integer", "description": "目标应用的进程 PID"],
                "menuPath": ["type": "string", "description": "要触发的菜单完整路径或标题（如 File › New Tab），建议先通过 app_menu_search 获取 fullPath"],
            ], required: ["menuPath"]),
            source: .windowManagement,
            effect: .write,
            writeKind: .handoff,
            confirmation: .always,
            externallyExposable: true
        )
    }

    private func resolveTarget(_ a: JSONValue) async throws -> (app: NSRunningApplication, snapshot: ApplicationMenuSnapshot, entry: ApplicationMenuSnapshot.Entry) {
        let bundleID = try Args.string(a["bundleID"], "bundleID", required: false)
        let appName = try Args.string(a["appName"], "appName", required: false)
        let pid = try parseTargetProcessID(a)
        let menuPath = try Args.requiredString(a, "menuPath")
        do {
            let app = try ToolService.resolveBackgroundApplication(
                bundleIdentifier: bundleID,
                appName: appName,
                processIdentifier: pid
            )
            let snapshot = try await ToolService.backgroundApplicationMenuSnapshot(for: app)
            let entry = try ApplicationMenuPathMatcher.match(menuPath, in: snapshot.entries)
            return (app, snapshot, entry)
        } catch {
            throw mapMenuSearchError(error)
        }
    }

    public func preview(_ a: JSONValue) async throws -> ConfirmationPreview {
        let resolved = try await resolveTarget(a)
        let appLabel = resolved.snapshot.applicationName.isEmpty
            ? (resolved.app.bundleIdentifier ?? "\(resolved.snapshot.processIdentifier)")
            : resolved.snapshot.applicationName
        return ConfirmationPreview(
            target: "\(appLabel) · \(resolved.entry.fullPath)",
            changes: [resolved.entry.fullPath]
        )
    }

    public func execute(_ a: JSONValue) async throws -> AdapterOutput {
        let resolved = try await resolveTarget(a)
        do {
            try await ToolService.performBackgroundApplicationMenuItem(resolved.entry.id, in: resolved.snapshot)
        } catch {
            throw mapMenuSearchError(error)
        }
        return AdapterOutput(
            output: [
                "triggered": true,
                "application": .string(resolved.snapshot.applicationName),
                "bundleID": .string(resolved.app.bundleIdentifier ?? ""),
                "pid": .number(Double(resolved.snapshot.processIdentifier)),
                "menuPath": .string(resolved.entry.fullPath),
                "title": .string(resolved.entry.title),
            ],
            targets: [TargetRef(kind: "application-menu-item", identifier: resolved.entry.fullPath)]
        )
    }
}
