import AppKit
import Contracts
import Foundation
import os

extension ToolService {
    private static func normalizedApplicationURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static let bundleCache = OSAllocatedUnfairLock<(path: String, id: String?, time: ContinuousClock.Instant)?>(initialState: nil)

    public static func applicationBundleIdentifier(at url: URL) -> String? {
        let path = url.path
        if let cached = bundleCache.withLock({ $0 }), cached.path == path,
           cached.time.duration(to: .now) < .seconds(2) { return cached.id }
        let id = readBundleIdentifier(at: url)
        bundleCache.withLock { $0 = (path, id, .now) }
        return id
    }

    private static func readBundleIdentifier(at url: URL) -> String? {
        let infoURL = url.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
           let bundleID = plist["CFBundleIdentifier"] as? String {
            let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return Bundle(url: url)?.bundleIdentifier
    }

    public static func isCurrentApplication(at url: URL) -> Bool {
        let target = normalizedApplicationURL(url)
        let current = normalizedApplicationURL(Bundle.main.bundleURL)
        if target.path == current.path { return true }
        if let targetID = applicationBundleIdentifier(at: url),
           let currentID = Bundle.main.bundleIdentifier,
           targetID == currentID {
            return true
        }
        return false
    }

    @MainActor
    private static func matchingRunningApplications(for url: URL) -> [NSRunningApplication] {
        if let id = applicationBundleIdentifier(at: url) {
            return NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
        }
        let targetPath = normalizedApplicationURL(url).path
        return NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.bundleURL?.path == targetPath
        }
    }

    @MainActor
    public static func isApplicationRunning(at url: URL) -> Bool {
        !matchingRunningApplications(for: url).isEmpty
    }

    @MainActor
    @discardableResult
    public static func hideLauncherApplication(at url: URL) -> Bool {
        guard !isCurrentApplication(at: url) else { return false }
        let apps = matchingRunningApplications(for: url)
        guard !apps.isEmpty else { return false }
        var hid = false
        for app in apps where app.hide() {
            hid = true
        }
        return hid || !apps.isEmpty
    }

    @MainActor
    @discardableResult
    public static func quitLauncherApplication(at url: URL) -> Bool {
        guard !isCurrentApplication(at: url) else { return false }
        let apps = matchingRunningApplications(for: url)
        guard !apps.isEmpty else { return false }
        for app in apps {
            _ = app.terminate()
        }
        return true
    }

    @MainActor
    @discardableResult
    public static func forceQuitLauncherApplication(at url: URL) -> Bool {
        guard !isCurrentApplication(at: url) else { return false }
        let apps = matchingRunningApplications(for: url)
        guard !apps.isEmpty else { return false }
        for app in apps {
            _ = app.forceTerminate()
        }
        return true
    }

    @MainActor
    public static func restartLauncherApplication(at url: URL) async throws {
        guard !isCurrentApplication(at: url) else { return }
        let apps = matchingRunningApplications(for: url)
        for app in apps {
            _ = app.terminate()
        }
        let deadline = ContinuousClock.now + .seconds(4)
        while !matchingRunningApplications(for: url).isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(60))
        }
        guard matchingRunningApplications(for: url).isEmpty else {
            throw NSError(
                domain: "LauncherApplication",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: CoreLocalization.text("应用未完成退出，已取消重启")]
            )
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    @MainActor
    @discardableResult
    public static func showApplicationPackageContents(at url: URL) -> Bool {
        let contentsURL = url.appendingPathComponent("Contents", isDirectory: true)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: contentsURL.path, isDirectory: &isDir), isDir.boolValue {
            return NSWorkspace.shared.open(contentsURL)
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }

    @MainActor
    public static func toggleOrLaunchApplication(at url: URL) async throws {
        let bundleID = applicationBundleIdentifier(at: url)
        let running = matchingRunningApplications(for: url)
        if bundleID != "com.apple.finder",
           let active = running.first(where: { $0.isActive && !$0.isHidden }) {
            _ = active.hide()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}
