import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Live Accessibility + AppKit controller for capturing and restoring multi-window Rooms.
/// Reuses `AXDisplayGeometry`, `AXWindowHelper.suppressEnhancedUserInterface(on:)`, and `AXWindowHelper.writeFrame`.
@MainActor
final class WindowRoomController {
    static let shared = WindowRoomController()

    private struct LiveWindowHandle {
        let app: NSRunningApplication
        let ax: WindowAXHandle
    }

    @MainActor
    private final class SessionHandles {
        var byID: [String: LiveWindowHandle] = [:]
    }

    private init() {}

    func connectedScreens() -> [WindowRoomScreen] {
        let liveScreens = NSScreen.screens
        guard !liveScreens.isEmpty else { return [] }
        let geometry = AXDisplayGeometry(screens: liveScreens)
        let primaryIndex = liveScreens.firstIndex(where: { $0.frame.origin == .zero }) ?? 0
        return liveScreens.enumerated().map { index, screen in
            let screenID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? index
            let axFrame = geometry.flip(screen.frame)
            let axVisible = geometry.flip(screen.visibleFrame)
            return WindowRoomScreen(
                id: screenID,
                frame: axFrame,
                visibleFrame: axVisible,
                isPrimary: index == primaryIndex,
                localizedName: screen.localizedName
            )
        }
    }

    private struct CaptureApp: Sendable {
        let pid: pid_t
        let bundleID, name, path: String
    }

    func captureVisibleWindows() async throws -> [WindowRoomCapturedWindow] {
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        let screens = connectedScreens()
        guard !screens.isEmpty else { throw WindowSearchError.unavailable }
        let ownPID = getpid()
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> CaptureApp? in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != ownPID,
                  let id = app.bundleIdentifier, !id.isEmpty else { return nil }
            return CaptureApp(pid: app.processIdentifier, bundleID: id, name: app.localizedName ?? id,
                              path: app.bundleURL?.path ?? "")
        }
        let result = await WindowAXHandle.run { Self.capture(apps, screens: screens) }
        try Task.checkCancellation()
        return result
    }

    private nonisolated static func capture(_ apps: [CaptureApp], screens: [WindowRoomScreen]) -> [WindowRoomCapturedWindow] {
        let orderedTilingScreens = WindowTilingEngine.orderedScreens(screens.map(\.tilingScreen))
        let orderedIndexByScreenID = Dictionary(
            uniqueKeysWithValues: orderedTilingScreens.enumerated().map { ($0.element.id, $0.offset) }
        )

        let ranks = LauncherWindowZOrder.appRanks()
        var captured: [WindowRoomCapturedWindow] = []
        for app in apps {
            let pid = app.pid
            let bundleID = app.bundleID
            let appName = app.name
            let appPath = app.path
            let appRank = ranks[pid] ?? .max

            let axApp = AXWindowHelper.application(for: pid, timeout: AXWindowHelper.sweepTimeout)
            for window in AXWindowHelper.windows(in: axApp) {
                guard AXUIElementSetMessagingTimeout(window, AXWindowHelper.sweepTimeout) == .success else { continue }
                guard AXWindowHelper.string(window, kAXRoleAttribute) == (kAXWindowRole as String) else { continue }
                if AXWindowHelper.bool(window, kAXMinimizedAttribute) == true { continue }
                let title = AXWindowHelper.string(window, kAXTitleAttribute) ?? ""
                let subrole = AXWindowHelper.string(window, kAXSubroleAttribute)
                let hasCloseButton = AXWindowHelper.element(window, kAXCloseButtonAttribute) != nil
                guard LauncherWindowSnapshot.isSearchableWindow(
                    subrole: subrole,
                    title: title,
                    hasCloseButton: hasCloseButton
                ) else { continue }
                guard let frame = AXWindowHelper.frame(of: window),
                      frame.width >= 40, frame.height >= 40 else { continue }

                let hostTiling = WindowTilingEngine.screen(containing: frame, in: screens.map(\.tilingScreen))
                let hostScreen = hostTiling.flatMap { t in screens.first(where: { $0.id == t.id }) } ?? screens[0]
                let displayTarget: WindowRoomDisplayTarget = hostScreen.isPrimary
                    ? .primary
                    : .display(
                        id: hostScreen.id,
                        localizedName: hostScreen.localizedName,
                        orderedIndex: orderedIndexByScreenID[hostScreen.id] ?? 0
                    )
                let normalized = WindowRoomEngine.normalize(frame: frame, on: hostScreen)
                let isFullScreen = AXWindowHelper.fullScreenState(window) == true

                captured.append(WindowRoomCapturedWindow(
                    id: UUID().uuidString,
                    bundleIdentifier: bundleID,
                    applicationName: appName,
                    applicationPath: appPath,
                    windowTitle: title,
                    frame: frame,
                    display: displayTarget,
                    displayName: hostScreen.localizedName,
                    normalizedRect: normalized,
                    isFullScreen: isFullScreen,
                    appRank: appRank
                ))
            }
        }

        return captured.enumerated().sorted { lhs, rhs in
            if lhs.element.isFullScreen != rhs.element.isFullScreen {
                return !lhs.element.isFullScreen
            }
            if lhs.element.appRank != rhs.element.appRank {
                return lhs.element.appRank < rhs.element.appRank
            }
            if lhs.element.applicationName != rhs.element.applicationName {
                return lhs.element.applicationName.localizedCaseInsensitiveCompare(rhs.element.applicationName) == .orderedAscending
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    func restore(_ room: WindowRoom, options: WindowTilingOptions) async throws -> WindowRoomRestoreReport {
        let handles = SessionHandles()
        defer { handles.byID.removeAll() }

        let runtime = WindowRoomRuntime(
            isAccessibilityTrusted: { AXIsProcessTrusted() },
            connectedScreens: { [weak self] in
                self?.connectedScreens() ?? []
            },
            isAppRunning: { bundleID in
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .contains(where: { !$0.isTerminated })
            },
            launchApp: { [weak self] bundleID, fallbackPath in
                await self?.launchApplication(bundleIdentifier: bundleID, fallbackPath: fallbackPath) ?? false
            },
            windowsForApp: { [weak self] bundleID in
                await self?.discoverWindows(forBundleIdentifier: bundleID, into: handles) ?? []
            },
            prepareWindow: { [weak self] _, windowID in
                await self?.prepareWindow(windowID: windowID, in: handles)
            },
            writeWindowFrame: { [weak self] _, windowID, placement, currentFrame, canResize in
                await self?.writeFrame(windowID: windowID, in: handles, placement: placement, currentFrame: currentFrame, canResize: canResize) ?? false
            },
            hideOtherApps: { keptBundleIDs in
                let ownPID = getpid()
                var hidden = 0
                for app in NSWorkspace.shared.runningApplications {
                    guard app.activationPolicy == .regular,
                          !app.isTerminated,
                          app.processIdentifier != ownPID,
                          !app.isHidden else { continue }
                    let bundleID = app.bundleIdentifier ?? ""
                    guard !keptBundleIDs.contains(bundleID) else { continue }
                    if app.hide() {
                        hidden += 1
                    }
                }
                return hidden
            }
        )

        let orchestrator = WindowRoomOrchestrator(runtime: runtime)
        return try await orchestrator.restore(room, options: options)
    }

    // MARK: - Live Runtime Helpers

    private func launchApplication(bundleIdentifier: String, fallbackPath: String?) async -> Bool {
        let appURL: URL? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            ?? fallbackPath.flatMap { path -> URL? in
                guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
                return URL(fileURLWithPath: path)
            }
        guard let appURL else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            return true
        } catch {
            return false
        }
    }

    private func discoverWindows(forBundleIdentifier bundleIdentifier: String, into handles: SessionHandles) async -> [WindowRoomLiveWindow] {
        let ownPID = getpid()
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated && $0.processIdentifier != ownPID }
        var result: [WindowRoomLiveWindow] = []
        for app in apps {
            guard !Task.isCancelled else { break }
            let pid = app.processIdentifier
            let windows = await WindowAXHandle.run { Self.discover(pid: pid) }
            for (window, handle) in windows {
                handles.byID[window.windowID] = LiveWindowHandle(app: app, ax: handle)
                result.append(window)
            }
        }
        return result
    }

    private nonisolated static func discover(pid: pid_t) -> [(WindowRoomLiveWindow, WindowAXHandle)] {
        var discovered: [(WindowRoomLiveWindow, WindowAXHandle)] = []
        let axApp = AXWindowHelper.application(for: pid)
        for window in AXWindowHelper.windows(in: axApp) {
            guard AXUIElementSetMessagingTimeout(window, AXWindowHelper.messagingTimeout) == .success else { continue }
            guard AXWindowHelper.string(window, kAXRoleAttribute) == (kAXWindowRole as String) else { continue }
            let title = AXWindowHelper.string(window, kAXTitleAttribute) ?? ""
            let subrole = AXWindowHelper.string(window, kAXSubroleAttribute)
            let hasCloseButton = AXWindowHelper.element(window, kAXCloseButtonAttribute) != nil
            let isMinimized = AXWindowHelper.bool(window, kAXMinimizedAttribute) == true
            let canMinimize = AXWindowHelper.element(window, kAXMinimizeButtonAttribute) != nil
            guard LauncherWindowSnapshot.isSearchableWindow(
                subrole: subrole,
                title: title,
                hasCloseButton: hasCloseButton,
                isMinimized: isMinimized,
                canMinimize: canMinimize
            ) else { continue }
            guard let frame = AXWindowHelper.frame(of: window),
                  frame.width >= 40, frame.height >= 40 else { continue }

            let windowID = UUID().uuidString
            let handle = WindowAXHandle(application: axApp, window: window)
            let isFullScreen = AXWindowHelper.fullScreenState(window) == true
            let canMove = AXWindowHelper.isSettable(kAXPositionAttribute, on: window)
            let canResize = AXWindowHelper.isSettable(kAXSizeAttribute, on: window)

            discovered.append((WindowRoomLiveWindow(
                windowID: windowID,
                title: title,
                frame: frame,
                isFullScreen: isFullScreen,
                isMinimized: isMinimized,
                canMove: canMove,
                canResize: canResize
            ), handle))
        }
        return discovered
    }

    private func prepareWindow(windowID: String, in handles: SessionHandles) async {
        guard let handle = handles.byID[windowID], !handle.app.isTerminated else { return }
        if handle.app.isHidden { handle.app.unhide() }
        await handle.ax.read { window in
            if AXWindowHelper.bool(window, kAXMinimizedAttribute) == true {
                _ = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
        guard !Task.isCancelled, !handle.app.isTerminated else { return }
        _ = handle.app.activate(options: [])
        await handle.ax.read { window in
            _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
    }

    private func writeFrame(
        windowID: String,
        in handles: SessionHandles,
        placement: WindowRoomResolvedPlacement,
        currentFrame: CGRect,
        canResize: Bool
    ) async -> Bool {
        guard let handle = handles.byID[windowID], !handle.app.isTerminated else { return false }
        var current = await handle.ax.read { AXWindowHelper.frame(of: $0) } ?? currentFrame
        for attempt in 0...1 {
            guard !Task.isCancelled, !handle.app.isTerminated else { return false }
            _ = await handle.ax.write(frame: placement.frame, current: current, canResize: canResize,
                bounds: placement.destinationBounds, anchor: placement.anchor,
                voiceOver: NSWorkspace.shared.isVoiceOverEnabled)
            // Only a fresh read can distinguish an accepted frame from a fallback in writeFrame.
            if let actual = await handle.ax.read({ AXWindowHelper.frame(of: $0) }) {
                if placement.matches(actual, canResize: canResize) { return true }
                current = actual
            }
            if attempt == 0 {
                try? await Task.sleep(for: .milliseconds(100))
                if let settled = await handle.ax.read({ AXWindowHelper.frame(of: $0) }) {
                    if placement.matches(settled, canResize: canResize) { return true }
                    current = settled
                }
            }
        }
        return false
    }
}

public struct WindowRoomApplicationPick: Equatable, Sendable {
    public let bundleIdentifier: String
    public let name: String
    public let path: String

    public init(bundleIdentifier: String, name: String, path: String) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.path = path
    }
}

extension ToolService {
    @MainActor
    public static func connectedWindowRoomScreens() -> [WindowRoomScreen] {
        WindowRoomController.shared.connectedScreens()
    }

    @MainActor
    public static func captureWindowRoomCandidates() async throws -> [WindowRoomCapturedWindow] {
        try await WindowRoomController.shared.captureVisibleWindows()
    }

    @MainActor
    public static func restoreWindowRoom(
        _ room: WindowRoom,
        options: WindowTilingOptions
    ) async throws -> WindowRoomRestoreReport {
        try await WindowRoomController.shared.restore(room, options: options)
    }

    @MainActor
    public static func chooseApplicationForWindowRoom(
        title: String,
        prompt: String,
        in host: NSWindow? = nil
    ) async -> WindowRoomApplicationPick? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard await panel.presentSheetOrModal(for: host) == .OK, let url = panel.url else { return nil }
        let bundle = Bundle(url: url)
        guard let bundleID = bundle?.bundleIdentifier, !bundleID.isEmpty else { return nil }
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return WindowRoomApplicationPick(
            bundleIdentifier: bundleID,
            name: displayName,
            path: url.path
        )
    }

    @MainActor
    public static func applicationIcon(bundleIdentifier: String, fallbackPath: String?) -> NSImage? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return launcherIcon(filePath: url.path)
        }
        if let fallbackPath, !fallbackPath.isEmpty, FileManager.default.fileExists(atPath: fallbackPath) {
            return launcherIcon(filePath: fallbackPath)
        }
        return nil
    }
}
