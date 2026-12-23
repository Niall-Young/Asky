import AppKit
import CoreGraphics
import Foundation
import ScreenshotCore
import SwiftUI
import ToolService

/// Central coordinator for Screenshot capture, Quick Access preview tray, Pin windows,
/// OCR extraction, and bidirectional AI chat integration (including Codex-style "链接 {App}").
@MainActor
final class ScreenshotCoordinator {
    private let app: AppModel
    private let agentWindow: AgentWindowController
    private let hideLauncher: () -> Void
    private var activeOverlay: ScreenshotSelectionOverlaySession?
    private var activeScrollSession: ScreenshotScrollSession?
    private weak var overlayEditor: ScreenshotEditorWindow?
    private var pendingCommandTask: Task<Void, Never>?
    private var pendingLaunchCommand: ScreenshotCommand?
    private var overlayLaunchGeneration: UInt64 = 0
    private var previewTray: ScreenshotPreviewTrayController!
    private var editors: [UUID: ScreenshotEditorWindow] = [:]
    private var pinManager: ScreenshotPinManager!
    private let checkScreenRecordingPermission: (@MainActor () async -> Bool)?
    private let captureDisplays: (@MainActor (Bool, Set<CGWindowID>) async throws -> [CapturedDisplayFrame])?
    private let makeOverlayPanel: @MainActor (CGRect) -> ScreenshotOverlayPanel

    private let tempStagingDirectory: URL

    init(
        app: AppModel,
        agentWindow: AgentWindowController,
        checkScreenRecordingPermission: (@MainActor () async -> Bool)? = nil,
        captureDisplays: (@MainActor (Bool, Set<CGWindowID>) async throws -> [CapturedDisplayFrame])? = nil,
        makeOverlayPanel: @escaping @MainActor (CGRect) -> ScreenshotOverlayPanel = ScreenshotOverlayPanel.init(contentRect:),
        hideLauncher: @escaping () -> Void
    ) {
        self.app = app
        self.agentWindow = agentWindow
        self.checkScreenRecordingPermission = checkScreenRecordingPermission
        self.captureDisplays = captureDisplays
        self.makeOverlayPanel = makeOverlayPanel
        self.hideLauncher = hideLauncher
        self.tempStagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AskyScreenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempStagingDirectory, withIntermediateDirectories: true)

        self.pinManager = ScreenshotPinManager(callbacks: ScreenshotPinCallbacks(
            onEdit: { [weak self] image, label, artwork, mode, originScreenRect, finish in
                self?.edit(image, label: label, artwork: artwork, initialPanel: mode,
                           originScreenRect: originScreenRect,
                           returnSource: .pin(wasBeautified: artwork?.beautify.isEnabled == true),
                           onPinEditorClose: finish)
            },
            onCopy: { [weak self] image in self?.copyImageToPasteboard(image, showHUD: true) },
            onSave: { [weak self] image, label in _ = self?.saveImageToDisk(image, label: label, showHUD: true) },
            onAskAI: { [weak self] image, label in self?.sendToAIChat(image: image, label: label) }
        ))

        self.previewTray = ScreenshotPreviewTrayController(callbacks: ScreenshotPreviewCallbacks(
            onEdit: { [weak self] item, beautify in
                self?.edit(item.cgImage, label: item.label, artwork: item.artwork, initialPanel: beautify ? .beautify : .none)
            },
            onCopy: { [weak self] item in self?.copyImageToPasteboard(item.cgImage, showHUD: true) },
            onSave: { [weak self] item in _ = self?.saveImageToDisk(item.cgImage, label: item.label, showHUD: true) },
            onPin: { [weak self] item in self?.pinManager.pin(image: item.cgImage, label: item.label, artwork: item.artwork) },
            onOCR: { [weak self] item in
                self?.edit(item.cgImage, label: item.label, artwork: item.artwork, initialPanel: .ocr)
            },
            onAskAI: { [weak self] item in self?.sendToAIChat(image: item.cgImage, label: item.label) },
            onDismiss: { _ in }
        ))
        app.onScreenshotPreviewPositionChange = { [weak self] position in
            self?.previewTray.updatePosition(position)
        }
    }

    isolated deinit {
        dismissSelection()
    }

    private func saveBeautifySettings(_ settings: ScreenshotBeautifySettings) {
        let style = settings.preferredStyle
        if style != app.preferences.screenshotBeautifySettings {
            app.preferences.screenshotBeautifySettings = style
        }
    }

    private func edit(_ image: CGImage, label: String?, artwork: ScreenshotArtwork?, initialPanel: ScreenshotEditorPanelMode,
                      originScreenRect: CGRect? = nil,
                      returnSource: ScreenshotEditorReturnSource = .standalone,
                      onPinEditorClose: (@MainActor (ScreenshotEditorWindow.CloseReason) -> Void)? = nil,
                      onReturnToSelection: (@MainActor (ScreenshotArtwork) -> Void)? = nil) {
        // Editing an existing decorated preview restores its inspector. Explicit OCR always wins.
        let panel = initialPanel == .none && artwork?.beautify.isEnabled == true ? .beautify : initialPanel
        let source = onReturnToSelection != nil ? .selection : returnSource
        let editor = ScreenshotEditorWindow(
            image: image, artwork: artwork, initialPanel: panel, entryPanel: initialPanel,
            returnSource: source,
            defaultBeautifySettings: app.preferences.screenshotBeautifySettings,
            onBeautifySettingsChange: { [weak self] in self?.saveBeautifySettings($0) },
            originScreenRect: originScreenRect, onReturnToSelection: onReturnToSelection
        ) { [weak self] action, output, source in
            guard let self else { return }
            switch action {
            case .copy:
                self.copyImageToPasteboard(output, showHUD: true)
                self.presentPreviewTrayIfEnabled(image: output, existingURL: nil, label: label, isSaved: false, artwork: source)
            case .save:
                if let url = self.saveImageToDisk(output, label: label, showHUD: true) {
                    self.presentPreviewTrayIfEnabled(image: output, existingURL: url, label: label, isSaved: true, artwork: source)
                }
            case .pin:
                self.pinManager.pin(image: output, initialScreenRect: source.beautify.isActive ? nil : originScreenRect,
                                    label: label, artwork: source)
            case .askAI: self.sendToAIChat(image: output, label: label)
            }
        } onClose: { [weak self] id, reason in
            onPinEditorClose?(reason)
            guard let self else { return }
            self.editors.removeValue(forKey: id)
            guard self.overlayEditor?.id == id else { return }
            self.overlayEditor = nil
            if reason != .returnToSelection {
                self.activeOverlay?.dismiss()
                self.activeOverlay = nil
            }
        }
        if onReturnToSelection != nil { overlayEditor = editor }
        editors[editor.id] = editor
        WindowPresentation.shared.show(editor)
    }

    // MARK: - Command Dispatch

    func execute(_ command: ScreenshotCommand, afterHidingLauncher: Bool) {
        guard app.preferences.screenshotEnabled,
              app.isSearchCommandEnabled(command.rawValue) else { return }

        if command == .pin, let pastedImage = readImageFromPasteboard() {
            cancelPendingLaunch()
            pinManager.pin(image: pastedImage, label: nil)
            WindowRoomHUD.shared.show(L10n.text("已贴图置顶"), kind: .success)
            return
        }

        if pendingCommandTask != nil, pendingLaunchCommand == command {
            return
        }

        cancelPendingLaunch()
        let generation = overlayLaunchGeneration
        pendingLaunchCommand = command
        pendingCommandTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.overlayLaunchGeneration == generation {
                    self.pendingCommandTask = nil
                    self.pendingLaunchCommand = nil
                }
            }
            if afterHidingLauncher {
                try? await Task.sleep(for: .milliseconds(160))
            }
            guard !Task.isCancelled, self.overlayLaunchGeneration == generation else { return }
            guard await self.ensureScreenRecordingPermission() else { return }
            guard !Task.isCancelled, self.overlayLaunchGeneration == generation else { return }

            switch command {
            case .area:
                await self.startSelectionOverlay(mode: .standard, generation: generation)
            case .ocr:
                await self.startSelectionOverlay(mode: .ocrOnly, generation: generation)
            case .pin:
                await self.startSelectionOverlay(mode: .pinOnly, generation: generation)
            case .fullScreen:
                await self.captureCurrentFullScreen(generation: generation)
            case .scroll:
                await self.startSelectionOverlay(mode: .scrollOnly, generation: generation)
            }
        }
    }

    /// Codex-style "链接 {App 名称}" in AI chat composer `+` menu:
    /// silently captures the frontmost window of `application` and inserts it directly into the chat composer.
    func linkExternalAppWindow(_ application: NSRunningApplication) {
        guard app.preferences.screenshotEnabled else { return }
        let pid = application.processIdentifier
        let appName = application.localizedName ?? L10n.text("应用窗口")

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.ensureScreenRecordingPermission() else { return }
            do {
                let snapshot = try await ScreenshotCaptureEngine.captureFrontmostWindow(
                    forPID: pid,
                    fallbackAppName: appName,
                    includeShadow: false
                )
                let stagedURL = try self.writeStagingFile(
                    image: snapshot.image,
                    format: .png,
                    label: snapshot.appName
                )
                self.agentWindow.model.attach(fileURL: stagedURL)
                WindowRoomHUD.shared.show(L10n.format("已链接 %@", snapshot.appName), kind: .success)
            } catch {
                WindowRoomHUD.shared.show(error.localizedDescription, kind: .warning)
            }
        }
    }

    func dismissTransientUI() {
        dismissSelection()
        previewTray.dismissAll()
    }

    private func cancelPendingLaunch() {
        overlayLaunchGeneration &+= 1
        pendingCommandTask?.cancel()
        pendingCommandTask = nil
        pendingLaunchCommand = nil
    }

    private func dismissActiveOverlay() {
        let editor = overlayEditor
        overlayEditor = nil
        editor?.close()
        let scroll = activeScrollSession
        activeScrollSession = nil
        scroll?.dismiss()
        let overlay = activeOverlay
        activeOverlay = nil
        overlay?.dismiss()
    }

    private func dismissSelection() {
        cancelPendingLaunch()
        dismissActiveOverlay()
    }

    // MARK: - Selection Overlay & Full Screen

    private func screenshotInternalWindowIDs(extra: Set<CGWindowID> = []) -> Set<CGWindowID> {
        var ids = extra
        if let overlay = activeOverlay {
            ids.formUnion(overlay.windowIDs)
        }
        if let scroll = activeScrollSession {
            ids.formUnion(scroll.windowIDs)
        }
        ids.formUnion(previewTray.windowIDs)
        if let tooltipID = ScreenshotTooltipPresenter.shared.windowID {
            ids.insert(tooltipID)
        }
        let hudNumber = WindowRoomHUD.shared.toastWindow.windowNumber
        if hudNumber > 0 {
            ids.insert(CGWindowID(hudNumber))
        }
        return ids
    }

    private func startSelectionOverlay(mode: ScreenshotOverlayMode, generation: UInt64) async {
        let previousOverlayIDs = activeOverlay?.windowIDs ?? []
        dismissActiveOverlay()
        let excludedWindowIDs = screenshotInternalWindowIDs(extra: previousOverlayIDs)

        do {
            let frames: [CapturedDisplayFrame]
            if let captureDisplays {
                frames = try await captureDisplays(app.preferences.screenshotIncludeCursor, excludedWindowIDs)
            } else {
                frames = try await ScreenshotCaptureEngine.captureAllDisplays(
                    includeCursor: app.preferences.screenshotIncludeCursor,
                    excludingWindowIDs: excludedWindowIDs
                )
            }
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return }
            // Never overwrite a live overlay without dismissing it first.
            dismissActiveOverlay()
            weak var createdSession: ScreenshotSelectionOverlaySession?
            let session = ScreenshotSelectionOverlaySession(
                frames: frames,
                mode: mode,
                colorFormat: app.preferences.screenColorFormat,
                includeWindowShadow: app.preferences.screenshotIncludeWindowShadow,
                includeCursor: app.preferences.screenshotIncludeCursor,
                defaultBeautifySettings: app.preferences.screenshotBeautifySettings,
                makePanel: makeOverlayPanel,
                onBeautifySettingsChange: { [weak self] in self?.saveBeautifySettings($0) },
                onEnterEditor: { [weak self] panel, rect, label, artwork in
                    self?.edit(artwork.image, label: label, artwork: artwork, initialPanel: panel,
                               originScreenRect: rect, onReturnToSelection: { [weak self] updated in
                        self?.activeOverlay?.resumeFromEditor(with: updated)
                    })
                }
            ) { [weak self] outcome in
                guard let self else { return }
                if self.activeOverlay === createdSession {
                    self.activeOverlay = nil
                }
                self.handleOverlayOutcome(outcome)
            }
            createdSession = session
            activeOverlay = session
            session.present()
        } catch {
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return }
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
        }
    }

    private func captureCurrentFullScreen(generation: UInt64) async {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? NSScreen.screens.first else {
            WindowRoomHUD.shared.show(L10n.text("未检测到可用显示器"), kind: .error)
            return
        }
        let excludedWindowIDs = screenshotInternalWindowIDs()
        do {
            let frame = try await ScreenshotCaptureEngine.captureDisplay(
                screen,
                includeCursor: app.preferences.screenshotIncludeCursor,
                excludingWindowIDs: excludedWindowIDs
            )
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return }
            handleConfirmedScreenshot(frame.image, label: L10n.text("全屏"))
        } catch {
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return }
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
        }
    }

    private func handleOverlayOutcome(_ outcome: ScreenshotOverlayOutcome) {
        switch outcome {
        case .cancel:
            break
        case .copyDefault(let image, let label, let artwork):
            handleConfirmedScreenshot(image, label: label, artwork: artwork)
        case .save(let image, let label, let artwork):
            if let savedURL = saveImageToDisk(image, label: label, showHUD: true) {
                presentPreviewTrayIfEnabled(image: image, existingURL: savedURL, label: label, isSaved: true, artwork: artwork)
            }
        case .pin(let image, let screenRect, let label, let artwork):
            pinManager.pin(image: image, initialScreenRect: screenRect, label: label, artwork: artwork)
        case .ocr(let image, let rect, let label):
            edit(image, label: label, artwork: nil, initialPanel: .ocr, originScreenRect: rect)
        case .askAI(let image, let label):
            sendToAIChat(image: image, label: label)
        case .scroll(let displayID, let screenRect, let screenFrame, let scaleFactor, let targetPID, let label):
            startScrollSession(
                displayID: displayID,
                selectionInScreen: screenRect,
                screenFrame: screenFrame,
                scaleFactor: scaleFactor,
                targetPID: targetPID,
                label: label
            )
        case .copyColor(let sampled):
            let color = ScreenColor(red: sampled.red, green: sampled.green, blue: sampled.blue)
            let formatted = color.formatted(app.preferences.screenColorFormat)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(formatted, forType: .string)
            try? app.colorHistory.record(color)
            WindowRoomHUD.shared.show("\(L10n.text("已复制")) \(formatted)", kind: .success)
        }
    }

    private func startScrollSession(
        displayID: CGDirectDisplayID,
        selectionInScreen: CGRect,
        screenFrame: CGRect,
        scaleFactor: CGFloat,
        targetPID: pid_t?,
        label: String?
    ) {
        activeScrollSession?.dismiss()
        activeScrollSession = nil

        let excludedIDs = screenshotInternalWindowIDs()
        weak var created: ScreenshotScrollSession?
        let session = ScreenshotScrollSession(
            displayID: displayID,
            selectionInScreen: selectionInScreen,
            screenFrame: screenFrame,
            scaleFactor: scaleFactor,
            targetPID: targetPID,
            label: label,
            excludedWindowIDs: excludedIDs
        ) { [weak self] outcome in
            guard let self else { return }
            if self.activeScrollSession === created {
                self.activeScrollSession = nil
            }
            self.handleScrollOutcome(outcome)
        }
        created = session
        activeScrollSession = session
        session.start()
    }

    private func handleScrollOutcome(_ outcome: ScreenshotScrollOutcome) {
        switch outcome {
        case .cancel:
            break
        case .copyDefault(let image, let label):
            handleConfirmedScreenshot(image, label: label, artwork: nil)
        case .save(let image, let label):
            if let savedURL = saveImageToDisk(image, label: label, showHUD: true) {
                presentPreviewTrayIfEnabled(image: image, existingURL: savedURL, label: label, isSaved: true, artwork: nil)
            }
        case .pin(let image, let label):
            pinManager.pin(image: image, label: label, artwork: nil)
        case .edit(let image, let label):
            edit(image, label: label, artwork: nil, initialPanel: .none)
        }
    }

    private func handleConfirmedScreenshot(_ image: CGImage, label: String?, artwork: ScreenshotArtwork? = nil) {
        var savedURL: URL?
        switch app.preferences.screenshotDefaultAction {
        case .copyOnly:
            copyImageToPasteboard(image, showHUD: true)
        case .saveOnly:
            savedURL = saveImageToDisk(image, label: label, showHUD: true)
        case .copyAndSave:
            copyImageToPasteboard(image, showHUD: false)
            savedURL = saveImageToDisk(image, label: label, showHUD: false)
            WindowRoomHUD.shared.show(L10n.text("已复制并保存截图"), kind: .success)
        }
        presentPreviewTrayIfEnabled(image: image, existingURL: savedURL, label: label, isSaved: savedURL != nil, artwork: artwork)
    }

    private func presentPreviewTrayIfEnabled(image: CGImage, existingURL: URL?, label: String?, isSaved: Bool, artwork: ScreenshotArtwork?) {
        let position = app.preferences.screenshotPreviewPosition
        guard position.isEnabled else { return }
        let dragURL: URL
        if let existingURL {
            dragURL = existingURL
        } else if let staged = try? writeStagingFile(image: image, format: app.preferences.screenshotExportFormat, label: label) {
            dragURL = staged
        } else {
            return
        }

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let nsImage = NSImage(
            cgImage: image,
            size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        )
        let item = ScreenshotPreviewItem(
            cgImage: image,
            artwork: artwork,
            nsImage: nsImage,
            fileURL: dragURL,
            label: label,
            pixelWidth: image.width,
            pixelHeight: image.height,
            isSavedToDestination: isSaved
        )
        previewTray.show(item: item, position: position, autoDismissSeconds: app.preferences.screenshotPreviewAutoDismissSeconds)
    }

    // MARK: - Copy, Save, Ask AI

    private func copyImageToPasteboard(_ image: CGImage, showHUD: Bool) {
        guard let pngData = try? ScreenshotImageEncoder.encode(image, format: .png) else {
            if showHUD { WindowRoomHUD.shared.show(L10n.text("复制截图失败"), kind: .error) }
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        if let tiff = nsImage.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pasteboard.writeObjects([item])
        if showHUD {
            WindowRoomHUD.shared.show(L10n.text("已复制截图"), kind: .success)
        }
    }

    @discardableResult
    private func saveImageToDisk(_ image: CGImage, label: String?, showHUD: Bool) -> URL? {
        let format = app.preferences.screenshotExportFormat
        let directory = app.preferences.resolvedScreenshotSaveDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try ScreenshotImageEncoder.encode(image, format: format)
            let filename = ScreenshotFilenameBuilder.makeFilename(prefix: "Asky", label: label, format: format)
            let destination = ScreenshotFilenameBuilder.uniqueURL(in: directory, filename: filename)
            try data.write(to: destination, options: .atomic)
            if showHUD {
                WindowRoomHUD.shared.show(L10n.format("已保存 %@", destination.lastPathComponent), kind: .success)
            }
            return destination
        } catch {
            if showHUD {
                WindowRoomHUD.shared.show(L10n.text("保存截图失败"), kind: .error)
            }
            return nil
        }
    }

    private func sendToAIChat(image: CGImage, label: String?) {
        hideLauncher()
        let supportsImages = app.modelConfiguration?.capabilities.image != .unavailable

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let stagedURL = try? self.writeStagingFile(image: image, format: .png, label: label ?? "screenshot") else {
                WindowRoomHUD.shared.show(L10n.text("无法将截图传入对话"), kind: .error)
                return
            }

            if !supportsImages {
                // Current model does not support vision: fall back gracefully to OCR text extraction.
                let recognized = await self.recognizeText(at: stagedURL)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                self.agentWindow.showPrefilling(prompt: recognized, startNewConversation: false)
                WindowRoomHUD.shared.show(L10n.text("当前模型暂不支持识图，已自动提取文字填入对话"), kind: .warning)
                return
            }

            self.agentWindow.show()
            self.agentWindow.model.attach(fileURL: stagedURL)
        }
    }

    // MARK: - Helpers

    private func ensureScreenRecordingPermission() async -> Bool {
        if let checkScreenRecordingPermission {
            return await checkScreenRecordingPermission()
        }
        let state = await SystemPermissions.state(.screenRecording)
        if state == .authorized { return true }
        let colorScheme: ColorScheme = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        PermissionAuthorizationWindow.shared.show(.screenRecording, colorScheme: colorScheme)
        return false
    }

    private func writeStagingFile(image: CGImage, format: ScreenshotExportFormat, label: String?) throws -> URL {
        try FileManager.default.createDirectory(at: tempStagingDirectory, withIntermediateDirectories: true)
        let data = try ScreenshotImageEncoder.encode(image, format: format)
        let filename = ScreenshotFilenameBuilder.makeFilename(prefix: "Asky", label: label, format: format)
        let url = ScreenshotFilenameBuilder.uniqueURL(in: tempStagingDirectory, filename: filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func readImageFromPasteboard() -> CGImage? {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage
        }
        return nil
    }

    private func recognizeText(at url: URL) async -> String? {
        await OCRHelperClient.recognizeSingle(at: url)
    }
}
