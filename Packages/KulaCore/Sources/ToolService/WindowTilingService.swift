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
        case external(WindowAXHandle)
        case own(NSWindow)

        func isFullScreen() async -> Bool {
            switch self {
            case .external(let ax): await ax.read { AXWindowHelper.fullScreenState($0) == true }
            case .own(let window): window.styleMask.contains(.fullScreen)
            }
        }

        func capabilities() async -> (move: Bool, resize: Bool) {
            switch self {
            case .external(let ax):
                await ax.read { (AXWindowHelper.isSettable(kAXPositionAttribute, on: $0),
                                 AXWindowHelper.isSettable(kAXSizeAttribute, on: $0)) }
            case .own(let window): (window.isMovable, window.styleMask.contains(.resizable))
            }
        }

        func frame(in geometry: AXDisplayGeometry) async -> CGRect? {
            switch self {
            case .external(let ax): await ax.read { AXWindowHelper.frame(of: $0) }
            case .own(let window): geometry.flip(window.frame)
            }
        }

        /// Window, traffic light and fullscreen facts needed to carry the window to another Space.
        func spaceMoveTarget(pid: pid_t?, frame: CGRect, isFullScreen: Bool,
                             geometry: AXDisplayGeometry) async -> WindowSpaceController.MoveTarget? {
            switch self {
            case .external(let ax):
                guard let pid else { return nil }
                let (lights, windowID) = await ax.read { window -> (CGRect?, CGWindowID?) in
                    let lights = [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute]
                        .compactMap { AXWindowHelper.element(window, $0).flatMap(AXWindowHelper.frame(of:)) }
                        .reduce(nil) { $0?.union($1) ?? $1 }
                    return (lights, WindowSpaceController.windowID(of: window))
                }
                return .init(pid: pid, window: ax.window, windowID: windowID, frame: frame,
                             trafficLights: lights, isFullScreen: isFullScreen)
            case .own(let window):
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                let lights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
                    .compactMap { type -> CGRect? in
                        guard let button = window.standardWindowButton(type), !button.isHidden else { return nil }
                        return geometry.flip(window.convertToScreen(button.convert(button.bounds, to: nil)))
                    }
                    .reduce(nil) { $0?.union($1) ?? $1 }
                let windowID = window.windowNumber > 0 ? CGWindowID(window.windowNumber) : nil
                return .init(pid: getpid(), window: nil, windowID: windowID, frame: frame,
                             trafficLights: lights, isFullScreen: isFullScreen)
            }
        }

        func write(
            _ placement: WindowTilingEngine.Placement,
            current: CGRect,
            canResize: Bool,
            destinationBounds: CGRect,
            geometry: AXDisplayGeometry
        ) async -> CGRect? {
            switch self {
            case .external(let ax):
                return await ax.write(frame: placement.frame, current: current, canResize: canResize,
                    bounds: destinationBounds, anchor: placement.anchor, voiceOver: NSWorkspace.shared.isVoiceOverEnabled)
            case .own(let window):
                let slot = placement.frame
                let size = canResize ? CGSize(
                    width: min(window.maxSize.width, max(window.minSize.width, slot.width)),
                    height: min(window.maxSize.height, max(window.minSize.height, slot.height))
                ) : current.size
                let target = placement.anchor.fitted(size, in: slot, bounds: destinationBounds)
                window.setFrame(geometry.flip(target), display: true)
                var actual = geometry.flip(window.frame)
                if actual.size != target.size {
                    let fitted = placement.anchor.fitted(actual.size, in: slot, bounds: destinationBounds)
                    if fitted.origin != actual.origin {
                        window.setFrameOrigin(geometry.flip(fitted).origin)
                        actual = geometry.flip(window.frame)
                    }
                }
                return actual
            }
        }

        func requestFullScreen(_ wanted: Bool) async -> AXWindowHelper.FullScreenRequest? {
            switch self {
            case .external(let ax):
                return await ax.read { AXWindowHelper.requestFullScreen(wanted, on: $0) }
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
            case .external(let ax):
                return await AXWindowHelper.confirmFullScreen(request, on: ax, wanted: wanted)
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
        if let direction = command.spaceDirection, !command.movesWindowAcrossSpaces {
            return try await WindowSpaceController.switchSpace(direction)
        }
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
            let handle = await WindowAXHandle.run { () -> WindowAXHandle? in
                let application = AXWindowHelper.application(for: pid)
                guard let window = AXWindowHelper.targetWindow(in: application) else { return nil }
                return WindowAXHandle(application: application, window: window)
            }
            guard let handle, !app.isTerminated else { throw WindowSearchError.unavailable }
            target = ResolvedTarget(key: .external(ExternalKey(pid: pid, element: handle.window)),
                                    surface: .external(handle))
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
        if let direction = command.spaceDirection, !command.movesWindowAcrossSpaces {
            return try await WindowSpaceController.switchSpace(direction)
        }
        if let window = try snapshot.ownWindow(id) {
            try await snapshot.activate(id)
            guard window.isVisible, window.isMovable else { throw WindowSearchError.unavailable }
            let target = ResolvedTarget(key: .own(ObjectIdentifier(window)), surface: .own(window))
            return try await execute(command, on: target, options: options)
        }
        guard AXIsProcessTrusted() else { throw WindowSearchError.accessibility }
        try await snapshot.activate(id)
        let (app, window) = try await snapshot.validatedExternalTarget(id)
        let pid = app.processIdentifier
        let application = AXWindowHelper.application(for: pid)
        AXUIElementSetMessagingTimeout(window, AXWindowHelper.messagingTimeout)
        let target = ResolvedTarget(
            key: .external(ExternalKey(pid: pid, element: window)),
            surface: .external(WindowAXHandle(application: application, window: window))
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

    private func excludedDisplayIDs(for hostScreenID: Int, in snapshot: DisplaySnapshot) async -> Set<Int> {
        guard snapshot.screens.count > 1,
              let sourceIndex = snapshot.screens.firstIndex(where: { $0.id == hostScreenID }) else {
            return []
        }
        let occupiedIndices = await AXWindowHelper.fullScreenOccupiedDisplays(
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
        let isFullScreen = await target.surface.isFullScreen()
        guard let currentFrame = await target.surface.frame(in: displays.geometry),
              let hostScreen = WindowTilingEngine.screen(containing: currentFrame, in: displays.screens) else {
            throw WindowSearchError.unavailable
        }

        let catalogEntry = WindowTilingCatalog.command(command)

        // 0. Carry the window to an adjacent Space
        if catalogEntry.kind == .space, let direction = command.spaceDirection {
            var pid: pid_t?
            if case .external(let key) = target.key { pid = key.pid }
            guard let moveTarget = await target.surface.spaceMoveTarget(
                pid: pid, frame: currentFrame, isFullScreen: isFullScreen, geometry: displays.geometry
            ) else { throw WindowSearchError.unavailable }
            return try await WindowSpaceController.moveWindow(moveTarget, direction: direction,
                                                              createsSpaceAtEnd: options.createsSpaceAtEnd)
        }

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
            guard let request = await target.surface.requestFullScreen(wanted) else {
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
                    guard let request = await target.surface.requestFullScreen(true) else {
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
        let excludedIDs = needsDisplayExclusion ? await excludedDisplayIDs(for: hostScreen.id, in: displays) : []

        // Pre-validate display moves before exiting native fullscreen
        let isDisplayMove = command == .nextDisplay || command == .previousDisplay
        if isDisplayMove {
            guard displays.screens.count > 1 else { throw WindowSearchError.unavailable }
            let previewInput = WindowTilingEngine.Input(
                command: command,
                windowFrame: currentFrame,
                screens: displays.screens,
                gap: CGFloat(options.gap),
                screenGap: CGFloat(options.screenGap),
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
            guard let request = await target.surface.requestFullScreen(false) else {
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
                _ = try? await self.applyGeometry(
                    command: command,
                    target: target,
                    options: options,
                    decision: decision,
                    now: now,
                    endsFullScreen: isDisplayMove
                )
                if isDisplayMove {
                    _ = await target.surface.requestFullScreen(true)
                }
            }
            fullScreenTransitions[target.key] = transitionTask
            return
        }

        // 5. Apply geometry directly
        try await applyGeometry(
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
    ) async throws {
        let displays = try captureDisplays()
        guard let currentFrame = await target.surface.frame(in: displays.geometry),
              let hostScreen = WindowTilingEngine.screen(containing: currentFrame, in: displays.screens) else {
            throw WindowSearchError.unavailable
        }

        let catalogEntry = WindowTilingCatalog.command(command)
        let needsDisplayExclusion = command == .nextDisplay || command == .previousDisplay
            || (options.cycle == .displays && catalogEntry.cyclesOnRepeat)
        let excludedIDs = needsDisplayExclusion ? await excludedDisplayIDs(for: hostScreen.id, in: displays) : []

        let input = WindowTilingEngine.Input(
            command: command,
            windowFrame: currentFrame,
            screens: displays.screens,
            gap: CGFloat(options.gap),
            screenGap: CGFloat(options.screenGap),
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

        let capabilities = await target.surface.capabilities()
        try Task.checkCancellation()
        guard capabilities.move else { throw WindowSearchError.unavailable }
        let wantsResize = placement.resizes && catalogEntry.resizes
        let canResize = wantsResize && capabilities.resize
        // Never half-move a non-resizable window when a tile/resize command was requested (except display moves).
        if wantsResize && !capabilities.resize && command != .nextDisplay && command != .previousDisplay {
            throw WindowSearchError.unavailable
        }

        let destinationScreen = displays.screens.first { $0.id == placement.screenID } ?? hostScreen
        let safeGap = WindowTilingEngine.sanitizedGap(CGFloat(options.screenGap), in: destinationScreen.visibleFrame)
        let destinationBounds = command == .restore || placement.tile == .maximize
            ? destinationScreen.visibleFrame
            : WindowTilingEngine.canvas(destinationScreen.visibleFrame, gap: safeGap)

        guard let applied = await target.surface.write(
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

/// Retains the exact AX element hit on mouse down. Never resolve the front
/// window again, raise it or switch applications while handling a drag.
public struct WindowDragTarget: Sendable {
    fileprivate let handle: WindowAXHandle
    fileprivate let pid: pid_t
    public let initialFrame: CGRect
    public let preSnapFrame: CGRect?
    public let screens: [WindowTilingEngine.Screen]

    @MainActor
    public static func capture(at point: CGPoint) async -> Self? {
        guard AXIsProcessTrusted() else { return nil }
        let hit = await WindowAXHandle.run { () -> (WindowAXHandle, pid_t, CGRect)? in
            Self.resolveDragHit(at: point)
        }
        guard !Task.isCancelled, let (handle, pid, frame) = hit,
              let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy == .regular, !app.isTerminated else { return nil }
        return WindowTilingController.shared.dragTarget(handle, pid: pid, frame: frame)
    }

    /// The background-queue body of `capture(at:)`. `listing` and `hitTest` are injectable so the
    /// self-process defence can be exercised without Accessibility permission; production always
    /// reads the window server and issues the real system-wide hit-test.
    static func resolveDragHit(
        at point: CGPoint,
        listing: [[String: Any]]? = AXWindowHelper.onScreenWindowListing(),
        hitTest: (CGPoint) -> AXUIElement? = { AXWindowHelper.systemWideHitTest(at: $0) }
    ) -> (WindowAXHandle, pid_t, CGRect)? {
        // HIServices answers same-process requests in-process on this background queue, so an AX
        // hit-test over one of our own windows re-enters `NSApplication.accessibilityHitTest` and
        // any `@MainActor` SwiftUI body, tripping the Swift Concurrency isolation assertion
        // (SIGTRAP). Asky's own windows never take part in drag tiling: skip before any AX call.
        guard !AXWindowHelper.blocksBackgroundHitTest(at: point, listing: listing) else { return nil }
        guard let hit = hitTest(point) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(hit, &pid) == .success, pid > 0, pid != getpid() else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.1)
        guard let window = AXWindowHelper.element(hit, kAXWindowAttribute)
                ?? (AXWindowHelper.string(hit, kAXRoleAttribute) == kAXWindowRole ? hit : nil),
              AXUIElementSetMessagingTimeout(window, 0.1) == .success,
              let frame = snapshot(window), frame.contains(point), settable(window) else { return nil }
        // Sheets and popovers can point at their parent via AXWindow.
        if let top = AXWindowHelper.element(hit, kAXTopLevelUIElementAttribute), !CFEqual(top, window) {
            return nil
        }
        var owner: pid_t = 0
        guard AXUIElementGetPid(window, &owner) == .success, owner == pid else { return nil }
        let handle = WindowAXHandle(application: AXWindowHelper.application(for: pid, timeout: 0.1), window: window)
        return (handle, pid, frame)
    }

    // Read position and size in one round trip, so a resize cannot be
    // mistaken for a move between independent AX calls. Fail closed if the
    // target changes role or enters fullscreen while the pointer is held.
    private static func snapshot(_ window: AXUIElement) -> CGRect? {
        let names = [kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXSubroleAttribute,
                     kAXModalAttribute, kAXMinimizedAttribute, "AXFullScreen"]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(window, names as CFArray, [], &values) == .success,
              let fields = values as? [AnyObject], fields.count == names.count,
              fields[2] as? String == kAXWindowRole, fields[3] as? String == kAXStandardWindowSubrole,
              fields[4] as? Bool != true, fields[5] as? Bool != true, fields[6] as? Bool != true,
              CFGetTypeID(fields[0]) == AXValueGetTypeID(), CFGetTypeID(fields[1]) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(fields[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(fields[1] as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func settable(_ window: AXUIElement) -> Bool {
        AXWindowHelper.isSettable(kAXPositionAttribute, on: window)
            && AXWindowHelper.isSettable(kAXSizeAttribute, on: window)
    }

    public func frame() async -> CGRect? {
        await handle.read { Self.snapshot($0) }
    }

    @MainActor
    public func restore(_ frame: CGRect) async -> Bool {
        await WindowTilingController.shared.writeDrag(self, frame: frame, placement: nil,
                                                     expected: initialFrame.size, gap: 0)
    }

    @MainActor
    public func commit(_ placement: WindowTilingEngine.Placement, expected: CGSize, gap: CGFloat) async {
        _ = await WindowTilingController.shared.writeDrag(self, frame: placement.frame,
                                                         placement: placement, expected: expected, gap: gap)
    }

    fileprivate func validatedFrame(expected: CGSize) async -> CGRect? {
        await handle.read { window in
            guard Self.settable(window), let current = Self.snapshot(window),
                  abs(current.width - expected.width) <= 2, abs(current.height - expected.height) <= 2 else { return nil }
            return current
        }
    }
}

extension WindowTilingController {
    fileprivate func dragTarget(_ handle: WindowAXHandle, pid: pid_t, frame: CGRect) -> WindowDragTarget? {
        let key = WindowKey.external(ExternalKey(pid: pid, element: handle.window))
        guard fullScreenTransitions[key] == nil, let displays = try? captureDisplays() else { return nil }
        return WindowDragTarget(handle: handle, pid: pid, initialFrame: frame,
                                preSnapFrame: memory.preSnapFrame(key: key, matching: frame), screens: displays.screens)
    }

    fileprivate func writeDrag(_ target: WindowDragTarget, frame: CGRect, placement: WindowTilingEngine.Placement?,
                               expected: CGSize, gap: CGFloat) async -> Bool {
        let key = WindowKey.external(ExternalKey(pid: target.pid, element: target.handle.window))
        guard !Task.isCancelled, AXIsProcessTrusted(), let current = await target.validatedFrame(expected: expected),
              !Task.isCancelled, fullScreenTransitions[key] == nil,
              let displays = try? captureDisplays(), displays.screens == target.screens,
              let screen = displays.screens.first(where: { $0.id == placement?.screenID })
                ?? WindowTilingEngine.screen(containing: frame, in: displays.screens) else { return false }

        let bounds = placement?.tile == .maximize ? screen.visibleFrame : WindowTilingEngine.canvas(
            screen.visibleFrame, gap: WindowTilingEngine.sanitizedGap(gap, in: screen.visibleFrame))
        guard let actual = await target.handle.write(frame: frame, current: current, canResize: true, bounds: bounds,
            anchor: placement?.anchor ?? .topLeading, voiceOver: NSWorkspace.shared.isVoiceOverEnabled) else { return false }

        if let placement, let tile = placement.tile {
            let decision = WindowActionMemory<WindowKey>.Decision(
                step: 0, originScreenID: screen.id, restoreFrame: target.preSnapFrame ?? target.initialFrame,
                restoresFullScreen: false, canRestore: true, lastTileCommand: nil
            )
            memory.commit(key: key, command: tile, tile: tile, decision: decision,
                          appliedFrame: actual, screenID: screen.id, now: Date())
        } else {
            memory.forget(key: key)
        }
        return true
    }
}
