import Adapters
import AppKit
import Contracts
import ImageIO
import LocalStore
import ScreenshotCore
import ToolService

extension ScreenshotCoordinator: DesktopCaptureHost {
    func denial(_ action: CaptureAction) -> OpenRouteOutcome? {
        let enabled = action.feature == .screenshot ? app.preferences.screenshotEnabled : app.preferences.colorPickerEnabled
        guard enabled else { return .featureDisabled(action.feature) }
        let command: String
        switch action {
        case .recent: return nil
        case .window, .area: command = ScreenshotCommand.area.rawValue
        case .fullScreen: command = ScreenshotCommand.fullScreen.rawValue
        case .scroll: command = ScreenshotCommand.scroll.rawValue
        case .ocr: command = ScreenshotCommand.ocr.rawValue
        case .pin: command = ScreenshotCommand.pin.rawValue
        case .askAI: command = ScreenshotCommand.askAI.rawValue
        case .pickColor: command = "colorPicker"
        case .colors, .copyColor, .deleteColor: command = "colorHistory"
        }
        return app.isSearchCommandEnabled(command) ? nil : .commandDisabled(command, settingsTab: action.feature.settingsTab)
    }

    var screenAuthorized: Bool { CGPreflightScreenCaptureAccess() }
    var externalPID: Int32? { resolveTargetExternalApp?(nil)?.processIdentifier }
    var currentDisplay: UInt32? {
        let pointer = NSEvent.mouseLocation
        let display = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
        return display.flatMap { ScreenshotCaptureEngine.displayID(for: $0) }
    }

    func windows() -> [CaptureWindow] {
        ScreenshotCaptureEngine.currentWindowCandidates(
            primaryMaxY: ScreenshotCaptureEngine.primaryScreenMaxY(from: NSScreen.screens),
            excludingPIDs: [getpid()], excludingWindowIDs: []
        ).compactMap { candidate in
            guard let app = NSRunningApplication(processIdentifier: candidate.ownerPID),
                  !app.isTerminated, let date = app.launchDate else { return nil }
            return CaptureWindow(id: candidate.windowID, pid: candidate.ownerPID, launched: date,
                                 title: candidate.title, application: candidate.ownerName)
        }
    }

    func captureScreen(_ target: CaptureScreen) async throws -> CaptureImage {
        guard !screenBusy else { throw CaptureStop(.busy) }
        let selection = AgentCaptureSelection()
        agentSelection = selection
        defer { agentSelection = nil }
        let cursor = app.preferences.screenshotIncludeCursor
        let excluded = screenshotInternalWindowIDs()
        let image: CGImage
        let scale: CGFloat
        do {
            switch target {
            case .window(let window):
                guard windows().contains(window) else { throw CaptureStop(.notFound) }
                image = try await ScreenshotCaptureEngine.captureWindow(
                    windowID: window.id, expectedPID: window.pid,
                    includeShadow: app.preferences.screenshotIncludeWindowShadow, includeCursor: cursor)
                guard windows().contains(window) else { throw CaptureStop(.notFound) }
                scale = NSScreen.main?.backingScaleFactor ?? 1
            case .fullScreen(let id):
                guard let screen = NSScreen.screens.first(where: { ScreenshotCaptureEngine.displayID(for: $0) == id })
                else { throw CaptureStop(.notFound) }
                let frame = try await ScreenshotCaptureEngine.captureDisplay(screen, includeCursor: cursor, excludingWindowIDs: excluded)
                (image, scale) = (frame.image, frame.scaleFactor)
            case .area, .scroll:
                let frames = try await ScreenshotCaptureEngine.captureAllDisplays(includeCursor: cursor, excludingWindowIDs: excluded)
                if let denied = denial(target == .scroll ? .scroll : .area) { throw CaptureStop(denied) }
                (image, scale) = try await selection.run(frames: frames, scrolling: target == .scroll,
                                                         prefs: app.preferences, excluded: excluded)
            }
        } catch ScreenshotCaptureError.permissionDenied { throw CaptureStop(.missingPermission(.screenRecording)) }
        catch ScreenshotCaptureError.windowNotFound { throw CaptureStop(.notFound) }
        try Task.checkCancellation()
        guard !selection.cancelled else { throw CaptureStop(.cancelled) }
        let bytes = try await captureWork { try ScreenshotImageEncoder.encode(image, format: .png, dpi: 72 * scale) }
        return CaptureImage(data: bytes, width: image.width, height: image.height, scale: scale)
    }

    var clipboardRevision: Int { ClipboardAccess.changeCount }

    func clipboardImage(revision: Int) async throws -> CaptureImage? {
        guard let gate = ClipboardAccess.gate(), !gate.concealed, gate.changeCount == revision else { throw CaptureStop(.notFound) }
        guard let data = ClipboardAccess.currentImageData(matching: revision) else { return nil }
        return try await captureWork { try checkedImage(data) }
    }

    func historyImage(itemRef: String) async throws -> CaptureImage? {
        let history = app.clipboardStore
        let directory = app.store.clipboardDirectory
        return try await captureWork {
            guard let item = history.item(id: itemRef), item.kind == .image, let path = item.filePath,
                  item.pinned || item.createdAt > Date().addingTimeInterval(-history.retentionInterval),
                  (1...64 * 1024 * 1024).contains(item.byteSize) else { return nil }
            let file = URL(filePath: path).resolvingSymlinksInPath()
            guard file.deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path,
                  file.lastPathComponent == item.id + ".img",
                  let attrs = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  attrs.isRegularFile == true, attrs.fileSize == item.byteSize,
                  let data = try? Data(contentsOf: file), ClipboardMonitor.hash(data) == item.contentHash,
                  history.item(id: itemRef)?.contentHash == item.contentHash else { return nil }
            return try checkedImage(data)
        }
    }

    func recognize(_ image: CaptureImage) async -> String? { await OCRHelperClient.recognizeImage(image.data) }

    /// History pins always resolve the selected original, even if the pasteboard has since changed.
    @discardableResult
    func pinClipboardImage(historyID: String? = nil) async -> OpenRouteOutcome {
        guard app.preferences.screenshotEnabled else { return .featureDisabled(.screenshot) }
        let data: Data?
        if let historyID {
            data = try? await historyImage(itemRef: historyID)?.data
        } else {
            data = await ClipboardAccess.pinImageData(from: pinPasteboard)
        }
        let image = try? await captureWork { () -> CGImage? in
            guard let data else { return nil }
            let checked = try checkedImage(data)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(checked.width, checked.height),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard !Task.isCancelled, app.preferences.screenshotEnabled,
              historyID != nil || app.isSearchCommandEnabled(ScreenshotCommand.pinFromClipboard.rawValue) else { return .cancelled }
        guard let image else {
            let message = historyID == nil ? L10n.text("剪贴板中没有可用的图片") : L10n.text("原始图片已不可用")
            WindowRoomHUD.shared.show(message, kind: .warning)
            return .notFound
        }
        guard let task = pinManager.pin(image: image) else { return .cancelled }
        let visible = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return visible ? .opened : .cancelled
    }

    func pin(_ image: CaptureImage) async -> Bool {
        guard let decoded = try? await captureWork({
            CGImageSourceCreateWithData(image.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }), !Task.isCancelled, denial(.pin) == nil,
              let task = pinManager.pin(image: decoded, scaleFactor: image.scale) else { return false }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func attach(_ image: CaptureImage, session: String) async -> Bool {
        let model = agentWindow.model
        let directory = app.store.attachmentsDirectory
        guard model.conversationID == session, app.modelConfiguration?.capabilities.image != .unavailable,
              let preview = try? await captureWork({ try ComposerAttachmentService.importImage(image.data, into: directory) })
        else { return false }
        guard denial(.askAI) == nil, model.attachCapture(preview, session: session) else {
            try? await captureWork { ComposerAttachmentService.removeDraft(preview.reference, from: directory) }
            return false
        }
        return true
    }

    var colorFormat: ScreenColorFormat { app.preferences.screenColorFormat }
    var colors: [CaptureColor] { app.colorHistory.entries.map { CaptureColor($0.color, date: $0.date) } }

    func sample() async throws -> ScreenColor? {
        guard !ToolService.isSamplingScreenColor, !screenBusy else { throw CaptureStop(.busy) }
        return await ToolService.sampleScreenColor()
    }

    func copy(_ text: String) -> Bool { ClipboardAccess.copyText(text) }
    func readCopiedText() -> String? { NSPasteboard.general.string(forType: .string) }
    func record(_ color: ScreenColor) throws { try app.colorHistory.record(color) }
    func delete(_ entry: CaptureColor) throws {
        guard let current = app.colorHistory.entries.first(where: { $0.color == entry.color && $0.date == entry.date })
        else { throw CaptureStop(.notFound) }
        try app.colorHistory.delete(current)
    }
}

private func checkedImage(_ data: Data) throws -> CaptureImage {
    guard data.count <= 64 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0, width <= 64_000_000 / height else { throw CocoaError(.fileReadCorruptFile) }
    return CaptureImage(data: data, width: width, height: height)
}

private func captureWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async { continuation.resume(with: Result { try work() }) }
    }
}

/// A selection completes only when pixels are available. Dismissal and cancellation share one continuation.
@MainActor final class AgentCaptureSelection {
    private var overlay: ScreenshotSelectionOverlaySession?
    private var scroll: ScreenshotScrollSession?
    private var pending: CheckedContinuation<(CGImage, CGFloat), Error>?
    private(set) var cancelled = false

    func run(frames: [CapturedDisplayFrame], scrolling: Bool, prefs: SettingsPreferences,
             excluded: Set<CGWindowID>) async throws -> (CGImage, CGFloat) {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard !cancelled else { throw CaptureStop(.cancelled) }
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                let session = ScreenshotSelectionOverlaySession(
                    frames: frames, mode: scrolling ? .scrollOnly : .captureOnly, colorFormat: prefs.screenColorFormat,
                    includeWindowShadow: prefs.screenshotIncludeWindowShadow, includeCursor: prefs.screenshotIncludeCursor,
                    onEnterEditor: { _, _, _, _ in }
                ) { [weak self] outcome in
                    guard let self else { return }
                    switch outcome {
                    case .copyDefault(let image, _, _):
                        finish(.success((image, overlay?.selectionScaleFactor ?? 1)))
                    case .scroll(let display, let rect, let frame, let scale, let pid, let label):
                        overlay = nil
                        scroll = ScreenshotScrollSession(displayID: display, selectionInScreen: rect, screenFrame: frame,
                            scaleFactor: scale, targetPID: pid, label: label, excludedWindowIDs: excluded, captureOnly: true
                        ) { [weak self] result in
                            switch result {
                            case .copyDefault(let image, _): self?.finish(.success((image, scale)))
                            case .failed: self?.fail()
                            default: self?.cancel()
                            }
                        }
                        scroll?.start()
                    default: cancel()
                    }
                }
                overlay = session
                session.present()
                if overlay != nil && !ScreenshotSelectionOverlaySession.isOverlayVisible { fail() }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
    }

    func cancel() {
        cancelled = true
        finish(.failure(CaptureStop(.cancelled)))
    }

    private func fail() { finish(.failure(ScreenshotCaptureError.captureFailed)) }

    private func finish(_ result: Result<(CGImage, CGFloat), Error>) {
        let continuation = pending
        pending = nil
        overlay?.dismiss(restoreFocus: false)
        overlay = nil
        scroll?.dismiss()
        scroll = nil
        continuation?.resume(with: result)
    }
}
