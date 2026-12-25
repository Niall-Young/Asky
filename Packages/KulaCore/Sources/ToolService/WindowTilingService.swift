import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation

/// Live window-tiling coordinator shared across global shortcuts, Launcher commands,
/// and Window Search actions. Uses AppKit for Asky's own windows and Accessibility for other apps.
@MainActor
final class WindowTilingController {
    static let shared = WindowTilingController()

    private struct ExternalKey: Hashable {
        let pid: pid_t
        let element: AXUIElement

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && CFEqual(lhs.element, rhs.element)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(pid)
            hasher.combine(CFHash(element))
        }
    }

    private enum WindowKey: Hashable {
        case external(ExternalKey)
        case own(ObjectIdentifier)
    }

    @MainActor
    private enum Surface {
        case external(application: AXUIElement, window: AXUIElement)
        case own(NSWindow)

        var isFullScreen: Bool { fullScreenState == true }

        var fullScreenState: Bool? {
            switch self {
            case .external(_, let window): AXWindowHelper.fullScreenState(window)
            case .own(let window): window.styleMask.contains(.fullScreen)
            }
        }

        var canMove: Bool {
            switch self {
            case .external(_, let window): AXWindowHelper.isSettable(kAXPositionAttribute, on: window)
            case .own(let window): window.isMovable
            }
        }

        var canResize: Bool {
            switch self {
            case .external(_, let window): AXWindowHelper.isSettable(kAXSizeAttribute, on: window)
            case .own(let window): window.styleMask.contains(.resizable)
            }
        }

        func frame(in geometry: AXDisplayGeometry) -> CGRect? {
            switch self {
            case .external(_, let window): AXWindowHelper.frame(of: window)
            case .own(let window): geometry.flip(window.frame)
            }
        }

        func suppressEnhancedUserInterface() -> () -> Void {
            guard case .external(let application, _) = self else { return {} }
            return AXWindowHelper.suppressEnhancedUserInterface(on: application)
        }

        func write(
            _ placement: WindowTilingEngine.Placement,
            current: CGRect,
            canResize: Bool,
            destinationBounds: CGRect,
            geometry: AXDisplayGeometry
        ) -> CGRect? {
            switch self {
            case .external(_, let window):
                return AXWindowHelper.writeFrame(
                    placement.frame,
                    to: window,
                    current: current,
                    canResize: canResize,
                    destinationBounds: destinationBounds,
                    anchor: placement.anchor
                )
            case .own(let window):
                var target = canResize
                    ? placement.frame
                    : placement.anchor.place(current.size, in: placement.frame)
                if !canResize {
                    target = WindowTilingEngine.clamped(target, into: destinationBounds)
                }
                let roundedTarget = WindowTilingEngine.rounded(target)
                window.setFrame(geometry.flip(roundedTarget), display: true)
                var actual = geometry.flip(window.frame)
                if actual.width > roundedTarget.width + AXWindowHelper.clampTolerance
                    || actual.height > roundedTarget.height + AXWindowHelper.clampTolerance
                {
                    let slot = WindowTilingEngine.clamped(
                        placement.anchor.place(actual.size, in: placement.frame),
                        into: destinationBounds
                    )
                    window.setFrameOrigin(geometry.flip(WindowTilingEngine.rounded(slot)).origin)
                    actual = geometry.flip(window.frame)
                }
                return actual
            }
        }

        func requestFullScreen(_ wanted: Bool) -> AXWindowHelper.FullScreenRequest? {
            switch self {
            case .external(_, let window):
                return AXWindowHelper.requestFullScreen(wanted, on: window)
            case .own(let window):
                guard window.styleMask.contains(.resizable),
                      window.collectionBehavior.isDisjoint(with: [.fullScreenAuxiliary, .fullScreenNone]) else {
                    return nil
                }
                if window.styleMask.contains(.fullScreen) != wanted {
                    window.toggleFullScreen(nil)
                }
                return .sent
            }
        }

        func confirmFullScreen(_ request: AXWindowHelper.FullScreenRequest, wanted: Bool) async -> Bool {
            switch self {
            case .external(_, let window):
                return await AXWindowHelper.confirmFullScreen(request, on: window, wanted: wanted)
            case .own(let window):
                let deadline = ContinuousClock.now + AXWindowHelper.fullScreenTimeout
                while window.styleMask.contains(.fullScreen) != wanted, ContinuousClock.now < deadline {
                    do { try await Task.sleep(for: AXWindowHelper.fullScreenPollInterval) } catch { return false }
                }
                return window.styleMask.contains(.fullScreen) == wanted
            }
        }
    }

    private struct ResolvedTarget {
        let key: WindowKey
        let surface: Surface
    }

    private var memory = WindowActionMemory<WindowKey>(capacity: 64)
    private var fullScreenTransitions: [WindowKey: Task<Void, Never>] = [:]
    private var terminationObserver: NSObjectProtocol?

    private init() {
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: NSWorkspace.shared,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                self?.forgetProcess(pid)
            }
        }
    }

    private func forgetProcess(_ pid: pid_t) {
        memory.forget { key in
            if case .external(let ext) = key { return ext.pid == pid }
            return false
        }
        for (key, task) in fullScreenTransitions {
            if case .external(let ext) = key, ext.pid == pid {
                task.cancel()
                fullScreenTransitions.removeValue(forKey: key)
            }
        }
    }

    // MARK: - Public Entry Points

    func apply(
        _ command: WindowTilingCommandID,
        options: WindowTilingOptions,
        ownWindow: NSWindow?,
        externalPID: pid_t?
    ) async throws {
        let target: ResolvedTarget
        if let ownWindow, ownWindow.isVisible, ownWindow.isMovable {
            target = ResolvedTarget(key: .own(ObjectIdentifier(ownWindow)), surface: .own(ownWindow))
        } else {
            guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
            guard let pid = externalPID ?? ToolService.frontmostExternalApplicationPID(),
                  pid != getpid(),
                  let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated else {
                throw WindowSearchError.unavailable
            }
            let application = AXWindowHelper.application(for: pid)
            guard let window = AXWindowHelper.targetWindow(in: application) else {
                throw WindowSearchError.unavailable
            }
            AXUIElementSetMessagingTimeout(window, AXWindowHelper.messagingTimeout)
            target = ResolvedTarget(
                key: .external(ExternalKey(pid: pid, element: window)),
                surface: .external(application: application, window: window)
            )
        }
        try await execute(command, on: target, options: options)
    }

    func applyToFrontmost(_ command: WindowTilingCommandID, options: WindowTilingOptions) async throws {
        let ownWindow: NSWindow? = NSApp.isActive ? NSApp.keyWindow.flatMap { window in
            guard window.isVisible, window.canBecomeMain, window.isMovable, !(window is NSPanel) else { return nil }
            return window
        } : nil
        try await apply(command, options: options, ownWindow: ownWindow, externalPID: ToolService.frontmostExternalApplicationPID())
    }

    func apply(
        _ command: WindowTilingCommandID,
        options: WindowTilingOptions,
        forWindowID id: String,
        in snapshot: LauncherWindowSnapshot
    ) async throws {
        if let window = try snapshot.ownWindow(id) {
            try await snapshot.activate(id)
            guard window.isVisible, window.isMovable else { throw WindowSearchError.unavailable }
            let target = ResolvedTarget(key: .own(ObjectIdentifier(window)), surface: .own(window))
            return try await execute(command, on: target, options: options)
        }
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        try await snapshot.activate(id)
        let (app, window) = try snapshot.validatedTarget(id)
        let pid = app.processIdentifier
        let application = AXWindowHelper.application(for: pid)
        AXUIElementSetMessagingTimeout(window, AXWindowHelper.messagingTimeout)
        let target = ResolvedTarget(
            key: .external(ExternalKey(pid: pid, element: window)),
            surface: .external(application: application, window: window)
        )
        try await execute(command, on: target, options: options)
    }

    // MARK: - Execution Pipeline

    private struct DisplaySnapshot {
        let geometry: AXDisplayGeometry
        let screens: [WindowTilingEngine.Screen]
        let displayFrames: [CGRect]
    }

    private func captureDisplays() throws -> DisplaySnapshot {
        let liveScreens = NSScreen.screens
        guard !liveScreens.isEmpty else { throw WindowSearchError.unavailable }
        let geometry = AXDisplayGeometry(screens: liveScreens)
        var screens: [WindowTilingEngine.Screen] = []
        var displayFrames: [CGRect] = []
        for (index, screen) in liveScreens.enumerated() {
            let screenID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? index
            let axFrame = geometry.flip(screen.frame)
            let axVisible = geometry.flip(screen.visibleFrame)
            screens.append(WindowTilingEngine.Screen(id: screenID, frame: axFrame, visibleFrame: axVisible))
            displayFrames.append(axFrame)
        }
        return DisplaySnapshot(geometry: geometry, screens: screens, displayFrames: displayFrames)
    }

    private func excludedDisplayIDs(for hostScreenID: Int, in snapshot: DisplaySnapshot) -> Set<Int> {
        guard snapshot.screens.count > 1,
              let sourceIndex = snapshot.screens.firstIndex(where: { $0.id == hostScreenID }) else {
            return []
        }
        let occupiedIndices = AXWindowHelper.fullScreenOccupiedDisplays(
            displays: snapshot.displayFrames,
            geometry: snapshot.geometry,
            excluding: sourceIndex
        )
        return Set(occupiedIndices.compactMap { snapshot.screens.indices.contains($0) ? snapshot.screens[$0].id : nil })
    }

    private func execute(
        _ command: WindowTilingCommandID,
        on target: ResolvedTarget,
        options: WindowTilingOptions,
        now: Date = Date()
    ) async throws {
        // Cancel any superseded fullscreen exit/re-entry transition on this window.
        fullScreenTransitions[target.key]?.cancel()
        fullScreenTransitions.removeValue(forKey: target.key)

        let displays = try captureDisplays()
        let isFullScreen = target.surface.isFullScreen
        guard let currentFrame = target.surface.frame(in: displays.geometry),
              let hostScreen = WindowTilingEngine.screen(containing: currentFrame, in: displays.screens) else {
            throw WindowSearchError.unavailable
        }

        let catalogEntry = WindowTilingCatalog.command(command)

        // 1. Toggle Fullscreen
        if catalogEntry.kind == .fullscreen {
            let wanted = !isFullScreen
            let decision = memory.decide(
                key: target.key,
                command: nil,
                currentFrame: currentFrame,
                currentScreenID: hostScreen.id,
                cycleLength: 1,
                now: now,
                isFullScreen: isFullScreen
            )
            guard let request = target.surface.requestFullScreen(wanted) else {
                throw WindowSearchError.unavailable
            }
            if memory.record(for: target.key) == nil {
                memory.commit(
                    key: target.key,
                    command: nil,
                    tile: nil,
                    decision: decision,
                    appliedFrame: currentFrame,
                    screenID: hostScreen.id,
                    now: now,
                    appliedFullScreen: wanted
                )
            } else {
                memory.forgetCycle(key: target.key, isFullScreen: wanted)
            }
            _ = await target.surface.confirmFullScreen(request, wanted: wanted)
            HapticFeedback.perform(.medium)
            return
        }

        // 2. Decide cycle step & restore point
        let cycleLen = WindowTilingEngine.cycleLength(
            for: command,
            cycle: options.cycle,
            screenCount: displays.screens.count
        )
        let decision = memory.decide(
            key: target.key,
            command: command,
            currentFrame: currentFrame,
            currentScreenID: hostScreen.id,
            cycleLength: cycleLen,
            now: now,
            isFullScreen: isFullScreen
        )

        // 3. Restore to fullscreen if that's where the window started
        if catalogEntry.kind == .restore {
            guard decision.canRestore else { return }
            if decision.restoresFullScreen {
                if !isFullScreen {
                    guard let request = target.surface.requestFullScreen(true) else {
                        throw WindowSearchError.unavailable
                    }
                    _ = await target.surface.confirmFullScreen(request, wanted: true)
                }
                memory.forgetCycle(key: target.key, isFullScreen: true)
                return
            }
        }

        let needsDisplayExclusion = command == .nextDisplay || command == .previousDisplay
            || (options.cycle == .displays && catalogEntry.cyclesOnRepeat)
        let excludedIDs = needsDisplayExclusion ? excludedDisplayIDs(for: hostScreen.id, in: displays) : []

        // Pre-validate display moves before exiting native fullscreen
        let isDisplayMove = command == .nextDisplay || command == .previousDisplay
        if isDisplayMove {
            guard displays.screens.count > 1 else { throw WindowSearchError.unavailable }
            let previewInput = WindowTilingEngine.Input(
                command: command,
                windowFrame: currentFrame,
                screens: displays.screens,
                gap: CGFloat(options.gap),
                step: decision.step,
                cycle: options.cycle,
                originScreenID: decision.originScreenID,
                restoreFrame: decision.canRestore ? decision.restoreFrame : nil,
                lastTileCommand: decision.lastTileCommand,
                wrapsDisplays: options.wrapsDisplays,
                keepsProportions: options.keepsProportions,
                excludedDisplayIDs: excludedIDs
            )
            guard WindowTilingEngine.placement(for: previewInput) != nil else {
                throw excludedIDs.isEmpty ? WindowSearchError.unavailable : WindowSearchError.targetDisplayFullScreen
            }
        }

        // 4. Exit fullscreen first if needed (re-enter afterward only for display moves)
        if isFullScreen {
            guard let request = target.surface.requestFullScreen(false) else {
                throw WindowSearchError.fullScreenDisplayMove
            }
            let transitionTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if !Task.isCancelled {
                        self.fullScreenTransitions.removeValue(forKey: target.key)
                    }
                }
                guard await target.surface.confirmFullScreen(request, wanted: false) else { return }
                do { try await Task.sleep(for: AXWindowHelper.fullScreenSettleDelay) } catch { return }
                guard !Task.isCancelled else { return }
                _ = try? self.applyGeometry(
                    command: command,
                    target: target,
                    options: options,
                    decision: decision,
                    now: now,
                    endsFullScreen: isDisplayMove
                )
                if isDisplayMove {
                    _ = target.surface.requestFullScreen(true)
                }
            }
            fullScreenTransitions[target.key] = transitionTask
            return
        }

        // 5. Apply geometry directly
        try applyGeometry(
            command: command,
            target: target,
            options: options,
            decision: decision,
            now: now,
            endsFullScreen: false
        )
    }

    private func applyGeometry(
        command: WindowTilingCommandID,
        target: ResolvedTarget,
        options: WindowTilingOptions,
        decision: WindowActionMemory<WindowKey>.Decision,
        now: Date,
        endsFullScreen: Bool
    ) throws {
        let displays = try captureDisplays()
        guard let currentFrame = target.surface.frame(in: displays.geometry),
              let hostScreen = WindowTilingEngine.screen(containing: currentFrame, in: displays.screens) else {
            throw WindowSearchError.unavailable
        }

        let catalogEntry = WindowTilingCatalog.command(command)
        let needsDisplayExclusion = command == .nextDisplay || command == .previousDisplay
            || (options.cycle == .displays && catalogEntry.cyclesOnRepeat)
        let excludedIDs = needsDisplayExclusion ? excludedDisplayIDs(for: hostScreen.id, in: displays) : []

        let input = WindowTilingEngine.Input(
            command: command,
            windowFrame: currentFrame,
            screens: displays.screens,
            gap: CGFloat(options.gap),
            step: decision.step,
            cycle: options.cycle,
            originScreenID: decision.originScreenID,
            restoreFrame: decision.canRestore ? decision.restoreFrame : nil,
            lastTileCommand: decision.lastTileCommand,
            wrapsDisplays: options.wrapsDisplays,
            keepsProportions: options.keepsProportions,
            excludedDisplayIDs: excludedIDs
        )
        guard let placement = WindowTilingEngine.placement(for: input) else {
            if (command == .nextDisplay || command == .previousDisplay) && !excludedIDs.isEmpty {
                throw WindowSearchError.targetDisplayFullScreen
            }
            throw WindowSearchError.unavailable
        }

        guard target.surface.canMove else { throw WindowSearchError.unavailable }
        let wantsResize = placement.resizes && catalogEntry.resizes
        let canResize = wantsResize && target.surface.canResize
        // Never half-move a non-resizable window when a tile/resize command was requested (except display moves).
        if wantsResize && !target.surface.canResize && command != .nextDisplay && command != .previousDisplay {
            throw WindowSearchError.unavailable
        }

        let destinationScreen = displays.screens.first { $0.id == placement.screenID } ?? hostScreen
        let safeGap = WindowTilingEngine.sanitizedGap(CGFloat(options.gap), in: destinationScreen.visibleFrame)
        let destinationBounds = command == .restore
            ? destinationScreen.visibleFrame
            : WindowTilingEngine.canvas(destinationScreen.visibleFrame, gap: safeGap)

        let restoreEnhancedUI = canResize ? target.surface.suppressEnhancedUserInterface() : {}
        defer { restoreEnhancedUI() }

        guard let applied = target.surface.write(
            placement,
            current: currentFrame,
            canResize: canResize,
            destinationBounds: destinationBounds,
            geometry: displays.geometry
        ) else {
            throw WindowSearchError.unavailable
        }

        let landedScreenID = WindowTilingEngine.screen(containing: applied, in: displays.screens)?.id ?? placement.screenID
        memory.commit(
            key: target.key,
            command: command,
            tile: placement.tile,
            decision: decision,
            appliedFrame: applied,
            screenID: landedScreenID,
            now: now,
            appliedFullScreen: endsFullScreen
        )
        HapticFeedback.perform(command == .restore ? .weak : .medium)
    }
}

extension ToolService {
    @MainActor
    public static func applyWindowTilingCommand(
        _ command: WindowTilingCommandID,
        options: WindowTilingOptions,
        ownWindow: NSWindow?,
        externalPID: pid_t?
    ) async throws {
        try await WindowTilingController.shared.apply(
            command,
            options: options,
            ownWindow: ownWindow,
            externalPID: externalPID
        )
    }

    @MainActor
    public static func applyWindowTilingCommandToFrontmost(
        _ command: WindowTilingCommandID,
        options: WindowTilingOptions
    ) async throws {
        try await WindowTilingController.shared.applyToFrontmost(command, options: options)
    }

    @MainActor
    public static func applyWindowTilingCommand(
        _ command: WindowTilingCommandID,
        options: WindowTilingOptions,
        forWindowID id: String,
        in snapshot: LauncherWindowSnapshot
    ) async throws {
        try await WindowTilingController.shared.apply(
            command,
            options: options,
            forWindowID: id,
            in: snapshot
        )
    }
}
