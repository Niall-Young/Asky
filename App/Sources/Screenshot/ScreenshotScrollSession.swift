import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
import ScreenCaptureKit
import ScreenshotCore
import SwiftUI
import Theme
import ToolService

enum ScreenshotScrollOutcome {
    case cancel
    case copyDefault(CGImage, label: String?)
    case save(CGImage, label: String?)
    case pin(CGImage, label: String?)
    case edit(CGImage, label: String?)
}

@MainActor
@Observable
final class ScreenshotScrollState {
    enum Phase: Equatable, CaseIterable {
        case starting
        case capturing
        case autoScrolling
        case scrollTooFast
        case reachedLimit

        var statusText: String {
            switch self {
            case .starting: L10n.text("准备捕获")
            case .capturing: L10n.text("向下滚动拼接")
            case .autoScrolling: L10n.text("自动滚动中")
            case .scrollTooFast: L10n.text("请放慢滚动")
            case .reachedLimit: L10n.text("已达最大高度")
            }
        }
    }

    var phase: Phase = .starting
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0
    var frameCount: Int = 0
    var previewImage: NSImage?
    var previewRevision: Int = 0
    var isAutoScrolling: Bool { phase == .autoScrolling }
    var statusText: String { phase.statusText }

    var dimensionText: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "" }
        return "\(pixelWidth) × \(pixelHeight)"
    }
}

/// Manages a live scrolling long-screenshot capture session for a chosen screen rectangle.
///
/// Renders:
/// 1. A click-through outer border framing the live scrollable region (so scroll events reach the target app).
/// 2. A floating Liquid Glass live preview panel showing the stitched long screenshot as it grows.
/// 3. A floating Liquid Glass control bar with status, auto-scroll, reset, edit, pin, save, cancel, and finish.
@MainActor
final class ScreenshotScrollSession {
    private let displayID: CGDirectDisplayID
    private let selectionInScreen: CGRect
    private let screenFrame: CGRect
    private let scaleFactor: CGFloat
    private let targetPID: pid_t?
    private let label: String?
    private let extraExcludedWindowIDs: Set<CGWindowID>
    private let onComplete: @MainActor (ScreenshotScrollOutcome) -> Void

    private let state = ScreenshotScrollState()
    private let stitcher = ScreenshotScrollStitcher()
    private let processingQueue = DispatchQueue(label: "app.kulahere.Asky.screenshot-scroll", qos: .userInitiated)

    private var borderPanel: ScreenshotScrollBorderPanel?
    private var toolbarPanel: SurfacePanel?
    private var previewPanel: SurfacePanel?
    private var stream: SCStream?
    private var streamBridge: ScrollStreamOutputBridge?
    private var startTask: Task<Void, Never>?
    private var autoScrollTask: Task<Void, Never>?
    private var warningResetTask: Task<Void, Never>?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var scrollingPID: pid_t?
    private var permissionTask: Task<Void, Never>?
    private var isDismissed = false
    private var isFinishing = false

    init(
        displayID: CGDirectDisplayID,
        selectionInScreen: CGRect,
        screenFrame: CGRect,
        scaleFactor: CGFloat,
        targetPID: pid_t?,
        label: String?,
        excludedWindowIDs: Set<CGWindowID>,
        onComplete: @escaping @MainActor (ScreenshotScrollOutcome) -> Void
    ) {
        self.displayID = displayID
        self.selectionInScreen = selectionInScreen
        self.screenFrame = screenFrame
        self.scaleFactor = scaleFactor
        self.targetPID = targetPID
        self.label = label
        self.extraExcludedWindowIDs = excludedWindowIDs
        self.onComplete = onComplete
    }

    isolated deinit {
        stopAutoScroll()
        tearDownUI()
    }

    var windowIDs: Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        for panel in [borderPanel as NSWindow?, toolbarPanel, previewPanel].compactMap({ $0 }) where panel.windowNumber > 0 {
            ids.insert(CGWindowID(panel.windowNumber))
        }
        return ids
    }

    func start() {
        guard !isDismissed else { return }
        presentBorderPanel()
        presentPreviewPanel()
        presentToolbarPanel()
        installKeyMonitors()

        startTask = Task { @MainActor [weak self] in
            await self?.startCaptureStream()
        }
    }

    func dismiss() {
        guard !isDismissed else { return }
        isDismissed = true
        stopAutoScroll()
        startTask?.cancel()
        startTask = nil
        warningResetTask?.cancel()
        warningResetTask = nil
        let activeStream = stream
        stream = nil
        streamBridge = nil
        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
        tearDownUI()
    }

    private func tearDownUI() {
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        globalKeyMonitor = nil
        for token in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        workspaceObservers.removeAll()
        ScreenshotTooltipPresenter.shared.hide()
        borderPanel?.orderOut(nil)
        borderPanel?.close()
        borderPanel = nil
        toolbarPanel?.orderOut(nil)
        toolbarPanel?.close()
        toolbarPanel = nil
        previewPanel?.orderOut(nil)
        previewPanel?.close()
        previewPanel = nil
    }

    // MARK: - Floating Chrome Layout

    private func presentBorderPanel() {
        let padding: CGFloat = 10
        let panelRect = selectionInScreen.insetBy(dx: -padding, dy: -padding)
        let panel = ScreenshotScrollBorderPanel(contentRect: panelRect, selectionInset: padding)
        panel.orderFrontRegardless()
        borderPanel = panel
    }

    private func presentToolbarPanel() {
        let content = ScreenshotScrollToolbarView(
            state: state,
            onToggleAutoScroll: { [weak self] in self?.toggleAutoScroll() },
            onReset: { [weak self] in self?.resetCapture() },
            onEdit: { [weak self] in self?.finish(.edit) },
            onPin: { [weak self] in self?.finish(.pin) },
            onSave: { [weak self] in self?.finish(.save) },
            onCancel: { [weak self] in self?.cancel() },
            onFinish: { [weak self] in self?.finish(.copy) }
        )
        .windowSurfaceBackground(in: Capsule())

        let panel = SurfacePanel()
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.locksKeyAppearance = true

        let probe = NSHostingView(rootView: content)
        probe.layoutSubtreeIfNeeded()
        let fitting = probe.fittingSize
        let size = CGSize(width: max(360, ceil(fitting.width) + 12), height: max(46, ceil(fitting.height)))
        let origin = ScreenshotCropGeometry.toolbarOrigin(
            for: selectionInScreen,
            toolbarSize: size,
            within: screenFrame
        )
        panel.setSurface(content, size: size, cornerRadius: size.height / 2, circular: true, glass: true)
        panel.setFrameOrigin(origin)
        panel.orderFrontRegardless()
        toolbarPanel = panel
    }

    private func presentPreviewPanel() {
        let panelWidth: CGFloat = 184
        let panelHeight = min(max(240, selectionInScreen.height), min(460, screenFrame.height - 96))
        let gap: CGFloat = 14
        let margin: CGFloat = 12

        let rightX = selectionInScreen.maxX + gap
        let leftX = selectionInScreen.minX - gap - panelWidth
        let originX: CGFloat
        if rightX + panelWidth <= screenFrame.maxX - margin {
            originX = rightX
        } else if leftX >= screenFrame.minX + margin {
            originX = leftX
        } else {
            // Our own preview panel window ID is excluded from ScreenCaptureKit, so even near edges it stays invisible to capture.
            originX = max(screenFrame.minX + margin, screenFrame.maxX - panelWidth - margin)
        }
        let desiredY = selectionInScreen.maxY - panelHeight
        let originY = min(max(screenFrame.minY + margin + 56, desiredY), screenFrame.maxY - panelHeight - margin)

        let content = ScreenshotScrollPreviewView(state: state)
            .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: 14, style: .continuous))

        let panel = SurfacePanel()
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.locksKeyAppearance = true
        panel.setSurface(
            content,
            size: CGSize(width: panelWidth, height: panelHeight),
            cornerRadius: 14,
            circular: false,
            glass: true
        )
        panel.setFrameOrigin(CGPoint(x: originX, y: originY))
        panel.orderFrontRegardless()
        previewPanel = panel
    }

    // MARK: - ScreenCaptureKit Stream

    private func makeStreamConfiguration() -> SCStreamConfiguration {
        let localX = max(0, selectionInScreen.minX - screenFrame.minX)
        let localY = max(0, screenFrame.maxY - selectionInScreen.maxY)
        let clampedW = min(selectionInScreen.width, max(1, screenFrame.width - localX))
        let clampedH = min(selectionInScreen.height, max(1, screenFrame.height - localY))

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: localX, y: localY, width: clampedW, height: clampedH)
        config.width = max(1, Int((clampedW * scaleFactor).rounded()))
        config.height = max(1, Int((clampedH * scaleFactor).rounded()))
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.capturesAudio = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 20)
        config.queueDepth = 3
        return config
    }

    private func startCaptureStream() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard !isDismissed, !Task.isCancelled else { return }
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                WindowRoomHUD.shared.show(L10n.text("未检测到可用显示器"), kind: .error)
                cancel()
                return
            }

            var excludedIDs = extraExcludedWindowIDs
            excludedIDs.formUnion(windowIDs)
            let excludedWindows = content.windows.filter { excludedIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
            let config = makeStreamConfiguration()

            let fallbackColorSpace = NSScreen.screens
                .first(where: { ScreenshotCaptureEngine.displayID(for: $0) == displayID })?
                .colorSpace?.cgColorSpace
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB()

            // Seed frame 0 immediately so even a single screen without scrolling is ready.
            let initialImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard !isDismissed, !Task.isCancelled else { return }

            let initialOutcome: (ScreenshotScrollFrameOutcome, CGImage?) = await withCheckedContinuation { continuation in
                processingQueue.async { [stitcher] in
                    let outcome = stitcher.append(image: initialImage)
                    let preview = stitcher.makePreviewImage(maxWidth: 320, maxHeight: 2400)
                    continuation.resume(returning: (outcome, preview))
                }
            }
            guard !isDismissed, !Task.isCancelled else { return }
            applyOutcome(initialOutcome.0, previewCGImage: initialOutcome.1)
            if state.phase == .starting {
                state.phase = .capturing
            }

            let bridge = ScrollStreamOutputBridge(
                stitcher: stitcher,
                fallbackColorSpace: fallbackColorSpace,
                onFrameOutcome: { [weak self] outcome, preview in
                    Task { @MainActor [weak self] in
                        self?.applyOutcome(outcome, previewCGImage: preview)
                    }
                },
                onStreamError: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isDismissed, !self.isFinishing else { return }
                        WindowRoomHUD.shared.show(L10n.text("滚动截长图捕获已中断"), kind: .warning)
                    }
                }
            )
            let scStream = SCStream(filter: filter, configuration: config, delegate: bridge)
            try scStream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: processingQueue)
            try await scStream.startCapture()
            guard !isDismissed, !Task.isCancelled else {
                try? await scStream.stopCapture()
                return
            }
            streamBridge = bridge
            stream = scStream
        } catch {
            guard !isDismissed, !Task.isCancelled else { return }
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
            cancel()
        }
    }

    private func applyOutcome(_ outcome: ScreenshotScrollFrameOutcome, previewCGImage: CGImage?) {
        guard !isDismissed else { return }
        switch outcome {
        case .initial(let size):
            state.pixelWidth = Int(size.width)
            state.pixelHeight = Int(size.height)
            state.frameCount = 1
            if let previewCGImage {
                updatePreview(previewCGImage)
            }
        case .stitched(_, let size):
            state.pixelWidth = Int(size.width)
            state.pixelHeight = Int(size.height)
            state.frameCount += 1
            if state.phase == .scrollTooFast {
                state.phase = autoScrollTask != nil ? .autoScrolling : .capturing
            }
            if let previewCGImage {
                updatePreview(previewCGImage)
            }
        case .scrollTooFast:
            if state.phase != .reachedLimit {
                state.phase = .scrollTooFast
                warningResetTask?.cancel()
                warningResetTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1.8))
                    guard let self, !Task.isCancelled, self.state.phase == .scrollTooFast else { return }
                    self.state.phase = self.autoScrollTask != nil ? .autoScrolling : .capturing
                }
            }
        case .reachedHeightLimit(let size):
            state.pixelWidth = Int(size.width)
            state.pixelHeight = Int(size.height)
            state.phase = .reachedLimit
            stopAutoScroll()
            if let previewCGImage {
                updatePreview(previewCGImage)
            }
        case .unchanged, .dimensionMismatch:
            break
        }
    }

    private func updatePreview(_ cgImage: CGImage) {
        let size = NSSize(width: CGFloat(cgImage.width) / 2.0, height: CGFloat(cgImage.height) / 2.0)
        state.previewImage = NSImage(cgImage: cgImage, size: size)
        state.previewRevision &+= 1
    }

    // MARK: - Auto-Scroll

    private func toggleAutoScroll() {
        if autoScrollTask != nil || permissionTask != nil {
            stopAutoScroll()
            return
        }
        guard state.phase != .reachedLimit else { return }

        permissionTask = Task { @MainActor [weak self] in
            let access = await SystemPermissions.state(.accessibility)
            guard let self, !Task.isCancelled else { return }
            self.permissionTask = nil
            guard !self.isDismissed, !self.isFinishing, self.state.phase != .reachedLimit else { return }
            guard access == .authorized else {
                let colorScheme: ColorScheme = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
                PermissionAuthorizationWindow.shared.show(.accessibility, colorScheme: colorScheme)
                return
            }
            self.beginAutoScrollLoop()
        }
    }

    private func beginAutoScrollLoop() {
        stopAutoScroll()
        state.phase = .autoScrolling

        let primaryMaxY = ScreenshotCaptureEngine.primaryScreenMaxY(from: NSScreen.screens)
        let centerAppKit = CGPoint(x: selectionInScreen.midX, y: selectionInScreen.midY)
        let centerCG = CGPoint(x: centerAppKit.x, y: primaryMaxY - centerAppKit.y)
        guard let resolvedPID = targetPID ?? resolveScrollTargetPID(at: centerAppKit, primaryMaxY: primaryMaxY) else {
            stopAutoScroll()
            return
        }
        scrollingPID = resolvedPID

        autoScrollTask = Task { @MainActor [weak self] in
            var stagnantTicks = 0
            var lastHeight = self?.state.pixelHeight ?? 0

            while !Task.isCancelled {
                guard let self, !self.isDismissed, self.state.phase != .reachedLimit else { break }
                guard self.resolveScrollTargetPID(at: centerAppKit, primaryMaxY: primaryMaxY) == resolvedPID else {
                    self.stopAutoScroll()
                    break
                }
                self.postScrollTick(atCGPoint: centerCG, targetPID: resolvedPID)
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, !self.isDismissed else { break }

                if self.state.pixelHeight > lastHeight {
                    lastHeight = self.state.pixelHeight
                    stagnantTicks = 0
                } else {
                    stagnantTicks += 1
                    if stagnantTicks >= 16 {
                        // Reached the end of the scrollable container.
                        self.handleAutoScrollReachedBottom()
                        break
                    }
                }
            }
        }
    }

    func handleAutoScrollReachedBottom() {
        stopAutoScroll()
    }

    private func stopAutoScroll() {
        permissionTask?.cancel()
        permissionTask = nil
        scrollingPID = nil
        autoScrollTask?.cancel()
        autoScrollTask = nil
        if state.phase == .autoScrolling {
            state.phase = .capturing
        }
    }

    private func resolveScrollTargetPID(at appKitPoint: CGPoint, primaryMaxY: CGFloat) -> pid_t? {
        var excluded = extraExcludedWindowIDs
        excluded.formUnion(windowIDs)
        let candidates = ScreenshotCaptureEngine.currentWindowCandidates(
            primaryMaxY: primaryMaxY,
            excludingPIDs: [], excludingWindowIDs: excluded, includeFloatingOverlays: true
        )
        return candidates.first(where: { $0.frame.contains(appKitPoint) })?.ownerPID
    }

    private func postScrollTick(atCGPoint cgPoint: CGPoint, targetPID: pid_t) {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: -54,
            wheel2: 0,
            wheel3: 0
        ) else { return }
        event.location = cgPoint

        event.postToPid(targetPID)
    }

    // MARK: - Reset, Cancel & Finish

    private func resetCapture() {
        stopAutoScroll()
        state.phase = .capturing
        state.pixelWidth = 0
        state.pixelHeight = 0
        state.frameCount = 0
        state.previewImage = nil
        state.previewRevision &+= 1

        processingQueue.async { [stitcher] in
            stitcher.reset()
        }

        // Capture a fresh frame 0 right away so the user immediately sees the new starting view.
        Task { @MainActor [weak self] in
            guard let self, !self.isDismissed else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !self.isDismissed,
                      let scDisplay = content.displays.first(where: { $0.displayID == self.displayID }) else { return }
                var excluded = self.extraExcludedWindowIDs
                excluded.formUnion(self.windowIDs)
                let filter = SCContentFilter(
                    display: scDisplay,
                    excludingWindows: content.windows.filter { excluded.contains($0.windowID) }
                )
                let fresh = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: self.makeStreamConfiguration()
                )
                guard !self.isDismissed else { return }
                let seeded: (ScreenshotScrollFrameOutcome, CGImage?) = await withCheckedContinuation { continuation in
                    self.processingQueue.async { [stitcher = self.stitcher] in
                        let outcome = stitcher.append(image: fresh)
                        let preview = stitcher.makePreviewImage(maxWidth: 320, maxHeight: 2400)
                        continuation.resume(returning: (outcome, preview))
                    }
                }
                guard !self.isDismissed else { return }
                self.applyOutcome(seeded.0, previewCGImage: seeded.1)
            } catch {
                // Next stream frame will seed frame 0 automatically.
            }
        }
    }

    private func cancel() {
        guard !isDismissed, !isFinishing else { return }
        dismiss()
        onComplete(.cancel)
    }

    private enum FinishAction {
        case copy, save, pin, edit
    }

    private func finish(_ action: FinishAction) {
        guard !isDismissed, !isFinishing else { return }
        isFinishing = true
        stopAutoScroll()
        streamBridge?.stopAcceptingFrames()

        let activeStream = stream
        stream = nil
        streamBridge = nil

        Task { @MainActor [weak self] in
            if let activeStream {
                try? await activeStream.stopCapture()
            }
            guard let self else { return }
            let stitched: CGImage? = await withCheckedContinuation { continuation in
                self.processingQueue.async { [stitcher = self.stitcher] in
                    continuation.resume(returning: stitcher.takeStitchedImage())
                }
            }
            let savedLabel = self.label
            let completion = self.onComplete
            self.dismiss()

            guard let stitched else {
                WindowRoomHUD.shared.show(L10n.text("未能生成长图，请重试"), kind: .warning)
                completion(.cancel)
                return
            }

            switch action {
            case .copy: completion(.copyDefault(stitched, label: savedLabel))
            case .save: completion(.save(stitched, label: savedLabel))
            case .pin: completion(.pin(stitched, label: savedLabel))
            case .edit: completion(.edit(stitched, label: savedLabel))
            }
        }
    }

    // MARK: - Keyboard Monitors

    private func installKeyMonitors() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            _ = self?.handleKeyDown(event)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSWorkspace.didActivateApplicationNotification, let pid,
                       pid == ProcessInfo.processInfo.processIdentifier || pid == (self.scrollingPID ?? self.targetPID) {
                        return
                    }
                    self.stopAutoScroll()
                }
            }
            workspaceObservers.append(token)
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let keyCode = Int(event.keyCode)
        if keyCode == 53 {
            cancel()
            return true
        }
        if keyCode == 36 || keyCode == 76 {
            finish(.copy)
            return true
        }
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "s" {
            finish(.save)
            return true
        }
        return false
    }
}

// MARK: - Stream Output Bridge (runs on serial background queue)

private final class ScrollStreamOutputBridge: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let stitcher: ScreenshotScrollStitcher
    private let fallbackColorSpace: CGColorSpace
    private let onFrameOutcome: @Sendable (ScreenshotScrollFrameOutcome, CGImage?) -> Void
    private let onStreamError: @Sendable () -> Void
    private let acceptingLock = OSAllocatedUnfairLock(initialState: true)
    private var lastPreviewTimestamp: CFAbsoluteTime = 0

    init(
        stitcher: ScreenshotScrollStitcher,
        fallbackColorSpace: CGColorSpace,
        onFrameOutcome: @escaping @Sendable (ScreenshotScrollFrameOutcome, CGImage?) -> Void,
        onStreamError: @escaping @Sendable () -> Void
    ) {
        self.stitcher = stitcher
        self.fallbackColorSpace = fallbackColorSpace
        self.onFrameOutcome = onFrameOutcome
        self.onStreamError = onStreamError
    }

    func stopAcceptingFrames() {
        acceptingLock.withLock { $0 = false }
    }

    private var isAccepting: Bool {
        acceptingLock.withLock { $0 }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard isAccepting, type == .screen, sampleBuffer.isValid else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let rawStatus = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        var frameColorSpace = fallbackColorSpace
        if let attachment = CVBufferCopyAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey, nil),
           CFGetTypeID(attachment) == CGColorSpace.typeID {
            frameColorSpace = attachment as! CGColorSpace
        }

        let outcome = stitcher.appendBGRA(
            baseAddress: baseAddress,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            colorSpace: frameColorSpace
        )

        let now = CFAbsoluteTimeGetCurrent()
        var preview: CGImage?
        switch outcome {
        case .initial, .reachedHeightLimit:
            preview = stitcher.makePreviewImage(maxWidth: 320, maxHeight: 2400)
            lastPreviewTimestamp = now
        case .stitched:
            if now - lastPreviewTimestamp >= 0.08 {
                preview = stitcher.makePreviewImage(maxWidth: 320, maxHeight: 2400)
                lastPreviewTimestamp = now
            }
        case .unchanged, .scrollTooFast, .dimensionMismatch:
            break
        }

        if outcome != .unchanged {
            onFrameOutcome(outcome, preview)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        guard isAccepting else { return }
        onStreamError()
    }
}

// MARK: - Click-through Capture Border Panel

private final class ScreenshotScrollBorderPanel: NSPanel {
    init(contentRect: CGRect, selectionInset: CGFloat) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = ScreenshotScrollBorderView(
            frame: CGRect(origin: .zero, size: contentRect.size),
            selectionInset: selectionInset
        )
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ScreenshotScrollBorderView: NSView {
    private let selectionInset: CGFloat

    init(frame: CGRect, selectionInset: CGFloat) {
        self.selectionInset = selectionInset
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let targetRect = bounds.insetBy(dx: selectionInset, dy: selectionInset)
        // Draw frame just outside the capture rect so the border never obscures edge pixels.
        let strokeRect = targetRect.insetBy(dx: -1.5, dy: -1.5)
        let accent = NSColor.controlAccentColor

        ctx.saveGState()
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(4)
        ctx.stroke(strokeRect)

        ctx.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(2)
        ctx.setLineDash(phase: 0, lengths: [8, 5])
        ctx.stroke(strokeRect)
        ctx.restoreGState()

        // Crisp solid corner brackets outside the capture boundary.
        let cornerLen: CGFloat = min(14, min(targetRect.width, targetRect.height) * 0.2)
        let cornerRect = targetRect.insetBy(dx: -2, dy: -2)
        ctx.saveGState()
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(2.5)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: cornerRect.minX, y: cornerRect.maxY - cornerLen), CGPoint(x: cornerRect.minX, y: cornerRect.maxY), CGPoint(x: cornerRect.minX + cornerLen, y: cornerRect.maxY)),
            (CGPoint(x: cornerRect.maxX - cornerLen, y: cornerRect.maxY), CGPoint(x: cornerRect.maxX, y: cornerRect.maxY), CGPoint(x: cornerRect.maxX, y: cornerRect.maxY - cornerLen)),
            (CGPoint(x: cornerRect.minX, y: cornerRect.minY + cornerLen), CGPoint(x: cornerRect.minX, y: cornerRect.minY), CGPoint(x: cornerRect.minX + cornerLen, y: cornerRect.minY)),
            (CGPoint(x: cornerRect.maxX - cornerLen, y: cornerRect.minY), CGPoint(x: cornerRect.maxX, y: cornerRect.minY), CGPoint(x: cornerRect.maxX, y: cornerRect.minY + cornerLen)),
        ]
        for (a, b, c) in corners {
            ctx.move(to: a)
            ctx.addLine(to: b)
            ctx.addLine(to: c)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Live Preview Panel View

private struct ScreenshotScrollPreviewView: View {
    let state: ScreenshotScrollState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(L10n.text("实时预览"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText)
                Spacer(minLength: 4)
                if !state.dimensionText.isEmpty {
                    Text(verbatim: state.dimensionText)
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(height: 1)

            ScrollViewReader { proxy in
                AskyScrollView {
                    VStack(spacing: 0) {
                        if let preview = state.previewImage {
                            Image(nsImage: preview)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(ThemeColor.kBorder, lineWidth: 0.75)
                                )
                        } else {
                            VStack(spacing: 6) {
                                Image(mingCute: "scroll-capture", size: 22)
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                Text(L10n.text("向下滚动以开始拼接"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(ThemeColor.kTextSubtle)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity, minHeight: 160)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("scroll-preview-bottom")
                    }
                    .padding(8)
                }
                .onChange(of: state.previewRevision) { _, _ in
                    proxy.scrollTo("scroll-preview-bottom", anchor: .bottom)
                }
            }
        }
        .actionArrowCursor()
    }
}

// MARK: - Floating Scroll Control Toolbar

private struct ScreenshotScrollToolbarView: View {
    let state: ScreenshotScrollState
    let onToggleAutoScroll: () -> Void
    let onReset: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onFinish: () -> Void

    private var isWarning: Bool {
        state.phase == .scrollTooFast || state.phase == .reachedLimit
    }

    var body: some View {
        HStack(spacing: 4) {
            ZStack(alignment: .leading) {
                ForEach(ScreenshotScrollState.Phase.allCases, id: \.self) { phase in
                    HStack(spacing: 6) {
                        Circle().frame(width: 7, height: 7)
                        Text(phase.statusText)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text(verbatim: "9999 × 99999")
                            .font(.system(size: 11, weight: .regular))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(isWarning ? AnyShapeStyle(ThemeColor.kWarning) : AnyShapeStyle(ThemeColor.kTextLink))
                        .frame(width: 7, height: 7)
                    Text(state.statusText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isWarning ? AnyShapeStyle(ThemeColor.kWarning) : AnyShapeStyle(ThemeColor.kText))
                        .lineLimit(1)
                    if !state.dimensionText.isEmpty {
                        Text(verbatim: state.dimensionText)
                            .font(.system(size: 11, weight: .regular))
                            .monospacedDigit()
                            .foregroundStyle(ThemeColor.kTextSubtle)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 4)

            ScrollToolbarDivider()

            ScrollToolbarButton(
                symbol: state.isAutoScrolling ? "stop.fill" : "arrow.down",
                iconSize: state.isAutoScrolling ? 14 : 17,
                tooltip: state.isAutoScrolling ? L10n.text("停止自动滚动") : L10n.text("自动滚动"),
                selected: state.isAutoScrolling,
                action: onToggleAutoScroll
            )
            ScrollToolbarButton(
                symbol: "arrow.counterclockwise",
                tooltip: L10n.text("重新开始"),
                action: onReset
            )

            ScrollToolbarDivider()

            ScrollToolbarButton(symbol: "line-squiggle", tooltip: L10n.text("标注与编辑"), action: onEdit)
            ScrollToolbarButton(symbol: "pin", tooltip: L10n.text("贴图置顶"), action: onPin)
            ScrollToolbarButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存到文件夹"), shortcut: "⌘S", action: onSave)
            ScrollToolbarButton(symbol: "xmark", tooltip: L10n.text("取消"), shortcut: "Esc", action: onCancel)
            ScrollToolbarButton(symbol: "checkmark", tooltip: L10n.text("完成并复制"), shortcut: "↵", isPrimary: true, action: onFinish)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .actionArrowCursor()
        .onHover { hovering in
            if hovering { NSCursor.arrow.set() }
        }
    }
}

private struct ScrollToolbarDivider: View {
    var body: some View {
        Rectangle()
            .fill(ThemeColor.kBorder)
            .frame(width: 1, height: 20)
            .padding(.horizontal, 3)
    }
}

private struct ScrollToolbarButton: View {
    let symbol: String
    var iconSize: CGFloat = 18
    let tooltip: String
    var shortcut: String? = nil
    var selected = false
    var isPrimary = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var showHover: Bool { hovered && enabled }

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: iconSize)
                .foregroundStyle(isPrimary ? AnyShapeStyle(SolidWindowPalette.actionForeground(scheme)) : AnyShapeStyle(ThemeColor.kText))
                .frame(minWidth: 28, idealWidth: 32, maxWidth: 32, minHeight: 32, maxHeight: 32)
                .background(
                    Capsule()
                        .fill(backgroundStyle)
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showHover)
                .contentShape(Capsule())
        }
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .screenshotTooltip(tooltip, shortcut: shortcut)
    }

    private var backgroundStyle: AnyShapeStyle {
        if isPrimary {
            let fill = SolidWindowPalette.actionFill(scheme)
            return AnyShapeStyle(showHover ? fill.opacity(0.90) : fill)
        }
        if selected { return AnyShapeStyle(ThemeColor.kBackgroundTagSelected) }
        return showHover ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear)
    }
}
