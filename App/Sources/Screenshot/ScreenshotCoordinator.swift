import AppKit
import CoreGraphics
import Contracts
import Foundation
import ScreenshotCore
import SwiftUI
import ToolService

/// Structured metadata captured for an external app window linked into AI chat ("链接 {App}"),
/// pairing source application identity with the asynchronous bounded Accessibility semantic tree.
struct LinkedWindowMetadata: Sendable, Equatable {
    let ownerPID: pid_t
    let bundleIdentifier: String?
    let appName: String
    let windowTitle: String
    let stagedFileName: String
    let capturedAt: Date
    var accessibilitySnapshot: WindowAccessibilitySnapshot?
}

/// Central coordinator for Screenshot capture, Quick Access preview tray, Pin windows,
/// OCR extraction, and bidirectional AI chat integration (including Codex-style "链接 {App}").
@MainActor
final class ScreenshotCoordinator {
    static let didCaptureLinkedWindowMetadataNotification = Notification.Name("AskyDidCaptureLinkedWindowMetadata")
    static let linkedWindowMetadataUserInfoKey = "metadata"

    let app: AppModel
    let agentWindow: AgentWindowController
    private let clipboard: ClipboardMonitor
    private let pinPasteboard: NSPasteboard
    private let hideLauncher: () -> Void
    var agentSelection: AgentCaptureSelection?
    var screenBusy: Bool {
        pendingCommandTask != nil || activeOverlay != nil || activeScrollSession != nil || agentSelection != nil
    }

    private var activeOverlay: ScreenshotSelectionOverlaySession?
    private var activeScrollSession: ScreenshotScrollSession?
    private weak var overlayEditor: ScreenshotEditorWindow?
    private var pendingCommandTask: Task<OpenRouteOutcome, Never>?
    private var pendingLaunchCommand: ScreenshotCommand?
    private var overlayLaunchGeneration: UInt64 = 0
    private var previewTray: ScreenshotPreviewTrayController!
    private var editors: [UUID: ScreenshotEditorWindow] = [:]
    private(set) var pinManager: ScreenshotPinManager!
    private let checkScreenRecordingPermission: (@MainActor () async -> Bool)?
    private let captureDisplays: (@MainActor (Bool, Set<CGWindowID>) async throws -> [CapturedDisplayFrame])?
    let resolveTargetExternalApp: (@MainActor (pid_t?) -> NSRunningApplication?)?
    private let captureFrontmostWindow: (@MainActor (pid_t, String?) async throws -> CapturedWindowSnapshot)?
    private let presentAgentWindow: (@MainActor () -> Void)?
    private let makeOverlayPanel: @MainActor (CGRect) -> ScreenshotOverlayPanel

    private var previewGeneration: UInt64 = 0
    private var outputTask: Task<OpenRouteOutcome, Never>?

    /// Most recent linked-window metadata (updated first when screenshot lands, then enriched once
    /// background `WindowAccessibilitySnapshot` finishes).
    private(set) var latestLinkedWindowMetadata: LinkedWindowMetadata?
    private(set) var linkedWindowMetadataByFileName: [String: LinkedWindowMetadata] = [:]
    var onLinkedWindowMetadata: (@MainActor (LinkedWindowMetadata) -> Void)?

    init(
        app: AppModel,
        agentWindow: AgentWindowController,
        clipboard: ClipboardMonitor? = nil,
        pinPasteboard: NSPasteboard = .general,
        checkScreenRecordingPermission: (@MainActor () async -> Bool)? = nil,
        captureDisplays: (@MainActor (Bool, Set<CGWindowID>) async throws -> [CapturedDisplayFrame])? = nil,
        resolveTargetExternalApp: (@MainActor (pid_t?) -> NSRunningApplication?)? = nil,
        captureFrontmostWindow: (@MainActor (pid_t, String?) async throws -> CapturedWindowSnapshot)? = nil,
        presentAgentWindow: (@MainActor () -> Void)? = nil,
        makeOverlayPanel: @escaping @MainActor (CGRect) -> ScreenshotOverlayPanel = ScreenshotOverlayPanel.init(contentRect:),
        makePinPanel: @escaping @MainActor (CGRect) -> ScreenshotPinPanel = ScreenshotPinPanel.init(contentRect:),
        hideLauncher: @escaping () -> Void
    ) {
        self.app = app
        self.agentWindow = agentWindow
        self.clipboard = clipboard ?? ClipboardMonitor(app: app)
        self.pinPasteboard = pinPasteboard
        self.checkScreenRecordingPermission = checkScreenRecordingPermission
        self.captureDisplays = captureDisplays
        self.resolveTargetExternalApp = resolveTargetExternalApp
        self.captureFrontmostWindow = captureFrontmostWindow
        self.presentAgentWindow = presentAgentWindow
        self.makeOverlayPanel = makeOverlayPanel
        self.hideLauncher = hideLauncher
        Task { await ScreenshotOutputStore.shared.purgeStaleFiles() }

        self.pinManager = ScreenshotPinManager(makePanel: makePinPanel) { [weak self] scale in
            ScreenshotPinCallbacks(
                onEdit: { [weak self] image, label, artwork, mode, originScreenRect, finish in
                    self?.edit(image, label: label, artwork: artwork, initialPanel: mode, scaleFactor: scale,
                               originScreenRect: originScreenRect,
                               returnSource: .pin(wasBeautified: artwork?.beautify.isEnabled == true),
                               onPinEditorClose: finish)
                },
                onCopy: { [weak self] image in
                    self?.output(image, label: nil, scaleFactor: scale, action: .copyOnly, preview: false)
                },
                onSave: { [weak self] image, label in
                    self?.output(image, label: label, scaleFactor: scale, action: .saveOnly, preview: false)
                },
                onAskAI: { [weak self] image, label in self?.sendToAIChat(image: image, label: label) }
            )
        }

        self.previewTray = ScreenshotPreviewTrayController(callbacks: ScreenshotPreviewCallbacks(
            onEdit: { [weak self] item, beautify in
                self?.edit(item.cgImage, label: item.label, artwork: item.artwork, initialPanel: beautify ? .beautify : .none,
                           scaleFactor: item.scaleFactor)
            },
            onCopy: { [weak self] item in
                self?.output(item.cgImage, label: item.label, scaleFactor: item.scaleFactor, action: .copyOnly, preview: false)
            },
            onSave: { [weak self] item in
                self?.output(item.cgImage, label: item.label, scaleFactor: item.scaleFactor, action: .saveOnly, preview: false)
            },
            onPin: { [weak self] item in
                self?.pinManager.pin(image: item.cgImage, label: item.label, artwork: item.artwork, scaleFactor: item.scaleFactor)
            },
            onOCR: { [weak self] item in
                self?.edit(item.cgImage, label: item.label, artwork: item.artwork, initialPanel: .ocr, scaleFactor: item.scaleFactor)
            },
            onAskAI: { [weak self] item in self?.sendToAIChat(image: item.cgImage, label: item.label) },
            onDismiss: { _ in }
        ))
        app.onScreenshotPreviewPositionChange = { [weak self] position in
            self?.previewTray.updatePosition(position)
        }
    }

    isolated deinit {
        dismissTransientUI()
    }

    private func saveBeautifySettings(_ settings: ScreenshotBeautifySettings) {
        let style = settings.preferredStyle
        if style != app.preferences.screenshotBeautifySettings {
            app.preferences.screenshotBeautifySettings = style
        }
    }

    private func edit(_ image: CGImage, label: String?, artwork: ScreenshotArtwork?, initialPanel: ScreenshotEditorPanelMode,
                      scaleFactor: CGFloat, originScreenRect: CGRect? = nil,
                      returnSource: ScreenshotEditorReturnSource = .standalone,
                      onPinEditorClose: (@MainActor (ScreenshotEditorWindow.CloseReason) -> Void)? = nil,
                      onReturnToSelection: (@MainActor (ScreenshotArtwork) -> Void)? = nil) {
        guard image.width > 0, image.height > 0 else { return }
        // Editing an existing decorated preview restores its inspector. Explicit OCR always wins.
        let panel = initialPanel == .none && artwork?.beautify.isEnabled == true ? .beautify : initialPanel
        let source = onReturnToSelection != nil ? .selection : returnSource
        let editor = ScreenshotEditorWindow(
            image: image, artwork: artwork, initialPanel: panel, scaleFactor: scaleFactor, entryPanel: initialPanel,
            returnSource: source,
            defaultBeautifySettings: app.preferences.screenshotBeautifySettings,
            onBeautifySettingsChange: { [weak self] in self?.saveBeautifySettings($0) },
            originScreenRect: originScreenRect, onReturnToSelection: onReturnToSelection
        ) { [weak self] action, output, source in
            guard let self else { return }
            switch action {
            case .copy, .save:
                self.output(output, label: label, scaleFactor: scaleFactor,
                            action: action == .copy ? .copyOnly : .saveOnly, artwork: source)
            case .pin:
                self.pinManager.pin(image: output, initialScreenRect: source.beautify.isActive ? nil : originScreenRect,
                                    label: label, artwork: source.editableSource, scaleFactor: scaleFactor)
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

    func executeFromRoute(_ command: ScreenshotCommand) async -> OpenRouteOutcome {
        guard pendingCommandTask == nil, agentSelection == nil else { return .busy }
        if command == .pin, let image = readImageFromPasteboard() {
            let visible = await pinManager.pin(image: image.image, scaleFactor: image.scale)?.value
            return visible == true ? .opened : .cancelled
        }
        execute(command, afterHidingLauncher: false)
        guard let task = pendingCommandTask else { return .cancelled }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func execute(_ command: ScreenshotCommand, afterHidingLauncher: Bool, preferredExternalPID: pid_t? = nil) {
        guard agentSelection == nil, app.preferences.screenshotEnabled,
              app.isSearchCommandEnabled(command.rawValue) else { return }

        if command == .pin, let pastedImage = readImageFromPasteboard() {
            cancelPendingLaunch()
            pinManager.pin(image: pastedImage.image, label: nil, scaleFactor: pastedImage.scale)
            return
        }

        if pendingCommandTask != nil, pendingLaunchCommand == command {
            return
        }

        let pinRequest = command == .pinFromClipboard ? ClipboardPinImage(from: pinPasteboard) : nil
        let capturedTargetApp = command == .askAI ? resolveTargetExternalApp?(preferredExternalPID) : nil

        cancelPendingLaunch()
        let generation = overlayLaunchGeneration
        pendingLaunchCommand = command
        pendingCommandTask = Task { @MainActor [weak self] in
            guard let self else { return .cancelled }
            defer {
                if self.overlayLaunchGeneration == generation {
                    self.pendingCommandTask = nil
                    self.pendingLaunchCommand = nil
                }
            }
            if afterHidingLauncher && pinRequest == nil {
                try? await Task.sleep(for: .milliseconds(160))
            }
            guard !Task.isCancelled, self.overlayLaunchGeneration == generation else { return .cancelled }
            if command != .pinFromClipboard {
                guard await self.ensureScreenRecordingPermission() else { return .permissionDenied("screenRecording") }
            }
            guard !Task.isCancelled, self.overlayLaunchGeneration == generation else { return .cancelled }

            guard self.app.preferences.screenshotEnabled else { return .featureDisabled(.screenshot) }
            guard self.app.isSearchCommandEnabled(command.rawValue) else {
                return .commandDisabled(command.rawValue, settingsTab: "screenshot")
            }
            switch command {
            case .area:
                await self.startSelectionOverlay(mode: .standard, generation: generation)
            case .ocr:
                await self.startSelectionOverlay(mode: .ocrOnly, generation: generation)
            case .pinFromClipboard:
                guard let pinRequest else { return .cancelled }
                return await self.pinClipboardImage(pinRequest)
            case .pin:
                await self.startSelectionOverlay(mode: .pinOnly, generation: generation)
            case .fullScreen:
                return await self.captureCurrentFullScreen(generation: generation)
            case .scroll:
                await self.startSelectionOverlay(mode: .scrollOnly, generation: generation)
            case .askAI:
                let targetApp = capturedTargetApp ?? self.resolveTargetExternalApp?(preferredExternalPID)
                guard let targetApp else {
                    WindowRoomHUD.shared.show(ScreenshotCaptureError.windowNotFound.localizedDescription, kind: .warning)
                    return .notFound
                }
                return await self.captureAndAttachExternalWindow(targetApp, presentAgent: true, generation: generation)
            }
            guard !Task.isCancelled, self.overlayLaunchGeneration == generation else { return .cancelled }
            return self.activeOverlay != nil && ScreenshotSelectionOverlaySession.isOverlayVisible
                ? .opened : .failed(ScreenshotCaptureError.captureFailed.localizedDescription)
        }
    }

    /// Codex-style "链接 {App 名称}" in AI chat composer `+` menu:
    /// silently captures the frontmost window of `application` and inserts it directly into the chat composer
    /// while concurrently collecting a bounded background Accessibility semantic snapshot.
    func linkExternalAppWindow(_ application: NSRunningApplication) {
        guard app.preferences.screenshotEnabled else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard await self.ensureScreenRecordingPermission() else { return }
            await self.captureAndAttachExternalWindow(application, presentAgent: false, generation: nil)
        }
    }

    @discardableResult
    private func captureAndAttachExternalWindow(
        _ application: NSRunningApplication,
        presentAgent: Bool,
        generation: UInt64?
    ) async -> OpenRouteOutcome {
        let pid = application.processIdentifier
        let bundleIdentifier = application.bundleIdentifier
        let appName = application.localizedName ?? L10n.text("应用窗口")

        // Start bounded background AX capture immediately without blocking screenshot attachment.
        let axCaptureTask = Task.detached(priority: .utility) {
            await WindowAccessibilitySnapshot.capture(
                pid: pid,
                bundleIdentifier: bundleIdentifier,
                localizedName: appName
            )
        }

        do {
            let snapshot: CapturedWindowSnapshot
            if let captureFrontmostWindow {
                snapshot = try await captureFrontmostWindow(pid, appName)
            } else {
                snapshot = try await ScreenshotCaptureEngine.captureFrontmostWindow(
                    forPID: pid,
                    fallbackAppName: appName,
                    includeShadow: false
                )
            }
            if let generation, Task.isCancelled || self.overlayLaunchGeneration != generation {
                axCaptureTask.cancel()
                return .cancelled
            }
            guard snapshot.image.width > 0, snapshot.image.height > 0 else {
                throw ScreenshotCaptureError.captureFailed
            }
            let stagedURL = try await ScreenshotOutputStore.shared.stage(snapshot.image, label: snapshot.appName)
            let supportsImages = app.modelConfiguration?.capabilities.image != .unavailable
            if presentAgent && !supportsImages {
                axCaptureTask.cancel()
                let text = await ScreenshotOutputStore.shared.recognizeText(at: stagedURL)
                guard self.agentWindow.model.appendScreenshotOCRText(text) else {
                    WindowRoomHUD.shared.show(L10n.text("未识别到文字"), kind: .warning)
                    return .failed(L10n.text("未识别到文字"))
                }
                self.presentAgentWindowForCapture()
                WindowRoomHUD.shared.show(L10n.text("当前模型暂不支持识图，已自动提取文字填入对话"), kind: .warning)
                return self.agentWindow.isVisible ? .opened : .pending
            }

            let stagedFileName = stagedURL.lastPathComponent
            let initialMetadata = LinkedWindowMetadata(
                ownerPID: pid,
                bundleIdentifier: bundleIdentifier,
                appName: snapshot.appName,
                windowTitle: snapshot.windowTitle,
                stagedFileName: stagedFileName,
                capturedAt: Date(),
                accessibilitySnapshot: nil
            )
            self.publishLinkedWindowMetadata(initialMetadata)
            if presentAgent {
                self.presentAgentWindowForCapture()
            }
            self.agentWindow.model.attach(fileURL: stagedURL)
            await ScreenshotOutputStore.shared.remove(stagedURL)
            if let axSnapshot = await axCaptureTask.value {
                let resolvedTitle = snapshot.windowTitle.isEmpty ? axSnapshot.windowTitle : snapshot.windowTitle
                let enriched = LinkedWindowMetadata(
                    ownerPID: pid,
                    bundleIdentifier: axSnapshot.bundleIdentifier ?? bundleIdentifier,
                    appName: snapshot.appName,
                    windowTitle: resolvedTitle,
                    stagedFileName: stagedFileName,
                    capturedAt: initialMetadata.capturedAt,
                    accessibilitySnapshot: axSnapshot
                )
                self.publishLinkedWindowMetadata(enriched)
            }
            return !presentAgent || self.agentWindow.isVisible ? .completed : .pending
        } catch {
            axCaptureTask.cancel()
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .warning)
            return .failed(error.localizedDescription)
        }
    }

    private func presentAgentWindowForCapture() {
        hideLauncher()
        if let presentAgentWindow {
            presentAgentWindow()
        } else {
            agentWindow.show()
        }
    }

    private func publishLinkedWindowMetadata(_ metadata: LinkedWindowMetadata) {
        latestLinkedWindowMetadata = metadata
        linkedWindowMetadataByFileName[metadata.stagedFileName] = metadata
        if linkedWindowMetadataByFileName.count > 32,
           let oldestKey = linkedWindowMetadataByFileName.min(by: { $0.value.capturedAt < $1.value.capturedAt })?.key {
            linkedWindowMetadataByFileName.removeValue(forKey: oldestKey)
        }
        onLinkedWindowMetadata?(metadata)
        NotificationCenter.default.post(
            name: Self.didCaptureLinkedWindowMetadataNotification,
            object: self,
            userInfo: [Self.linkedWindowMetadataUserInfoKey: metadata]
        )
    }

    func dismissTransientUI() {
        dismissSelection()
        previewGeneration &+= 1
        previewTray.dismissAll()
        Task { await ScreenshotOutputStore.shared.purgeStaleFiles() }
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
        agentSelection?.cancel()
        cancelPendingLaunch()
        dismissActiveOverlay()
    }

    // MARK: - Selection Overlay & Full Screen

    func screenshotInternalWindowIDs(extra: Set<CGWindowID> = []) -> Set<CGWindowID> {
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
        WindowDiagnostics.shared.record("selection-start", extra: [("replacing", activeOverlay == nil ? "0" : "1")])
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
                               scaleFactor: createdSession?.selectionScaleFactor ?? 1, originScreenRect: rect,
                               onReturnToSelection: { [weak self] updated in
                        self?.activeOverlay?.resumeFromEditor(with: updated)
                    })
                }
            ) { [weak self] outcome in
                guard let self else { return }
                let scale = createdSession?.selectionScaleFactor ?? 1
                if self.activeOverlay === createdSession {
                    self.activeOverlay = nil
                }
                self.handleOverlayOutcome(outcome, scaleFactor: scale)
            }
            createdSession = session
            activeOverlay = session
            session.present()
        } catch {
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return }
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
        }
    }

    private func captureCurrentFullScreen(generation: UInt64) async -> OpenRouteOutcome {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? NSScreen.screens.first else {
            WindowRoomHUD.shared.show(L10n.text("未检测到可用显示器"), kind: .error)
            return .notFound
        }
        let excludedWindowIDs = screenshotInternalWindowIDs()
        do {
            let frame = try await ScreenshotCaptureEngine.captureDisplay(
                screen,
                includeCursor: app.preferences.screenshotIncludeCursor,
                excludingWindowIDs: excludedWindowIDs
            )
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return .cancelled }
            output(frame.image, label: L10n.text("全屏"), scaleFactor: frame.scaleFactor)
            return await outputTask?.value ?? .cancelled
        } catch {
            guard !Task.isCancelled, overlayLaunchGeneration == generation else { return .cancelled }
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
            return .failed(error.localizedDescription)
        }
    }

    func handleOverlayOutcome(_ outcome: ScreenshotOverlayOutcome, scaleFactor: CGFloat) {
        switch outcome {
        case .cancel:
            break
        case .copyDefault(let image, let label, let artwork):
            output(image, label: label, scaleFactor: scaleFactor, artwork: artwork)
        case .save(let image, let label, let artwork):
            output(image, label: label, scaleFactor: scaleFactor, action: .saveOnly, artwork: artwork)
        case .pin(let image, let screenRect, let label, let artwork):
            pinManager.pin(image: image, initialScreenRect: screenRect, label: label, artwork: artwork, scaleFactor: scaleFactor)
        case .ocr(let image, let rect, let label):
            edit(image, label: label, artwork: nil, initialPanel: .ocr, scaleFactor: scaleFactor, originScreenRect: rect)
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
            guard clipboard.copyScreenshotColor(formatted) else {
                WindowRoomHUD.shared.show(L10n.text("无法复制所选颜色，请重试。"), kind: .error)
                return
            }
            app.colorHistory.recordCopiedColor(color, formatted: formatted)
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
            self.handleScrollOutcome(outcome, scaleFactor: scaleFactor)
        }
        created = session
        activeScrollSession = session
        session.start()
    }

    private func handleScrollOutcome(_ outcome: ScreenshotScrollOutcome, scaleFactor: CGFloat) {
        switch outcome {
        case .cancel, .failed:
            break
        case .copyDefault(let image, let label):
            output(image, label: label, scaleFactor: scaleFactor)
        case .save(let image, let label):
            output(image, label: label, scaleFactor: scaleFactor, action: .saveOnly)
        case .pin(let image, let label):
            pinManager.pin(image: image, label: label, scaleFactor: scaleFactor)
        case .edit(let image, let label):
            edit(image, label: label, artwork: nil, initialPanel: .none, scaleFactor: scaleFactor)
        }
    }

    // Serialize confirmations so a slow capture cannot overwrite a newer clipboard result.
    func output(_ image: CGImage, label: String?, scaleFactor: CGFloat,
                action: ScreenshotDefaultAction? = nil, artwork: ScreenshotArtwork? = nil, preview: Bool = true) {
        guard image.width > 0, image.height > 0 else { return }
        let scale = scaleFactor.isFinite && scaleFactor > 0 ? scaleFactor : 1
        let action = action ?? app.preferences.screenshotDefaultAction
        let format = app.preferences.screenshotExportFormat
        let directory = action == .copyOnly ? nil : app.preferences.resolvedScreenshotSaveDirectory
        let needsPreview = preview && app.preferences.screenshotPreviewPosition.isEnabled
        let generation = previewGeneration
        outputTask = Task { [weak self, previous = outputTask] in
            _ = await previous?.value
            let result = await ScreenshotOutputStore.shared.prepare(
                image, label: label, dpi: Double(scale) * 72, copy: action != .saveOnly,
                format: format, directory: directory, preview: needsPreview
            )
            guard let self else { return .cancelled }
            let copied = result.pngData.map { self.copyImageToPasteboard($0) } ?? false
            if action != .saveOnly && !copied {
                WindowRoomHUD.shared.show(L10n.text("复制截图失败"), kind: .error)
            } else if action != .copyOnly && result.savedURL == nil {
                WindowRoomHUD.shared.show(L10n.text("保存截图失败"), kind: .error)
            }
            if let thumbnail = result.thumbnail, generation == self.previewGeneration {
                self.presentPreviewTrayIfEnabled(image: image, thumbnail: thumbnail, scaleFactor: scale,
                                                format: format, existingURL: result.savedURL, label: label,
                                                artwork: artwork?.editableSource)
            }
            if action != .saveOnly && !copied { return .failed(L10n.text("复制截图失败")) }
            if action != .copyOnly && result.savedURL == nil { return .failed(L10n.text("保存截图失败")) }
            return .completed
        }
    }

    func waitForPendingOutput() async {
        _ = await outputTask?.value
    }

    private func presentPreviewTrayIfEnabled(image: CGImage, thumbnail: CGImage, scaleFactor: CGFloat,
                                             format: ScreenshotExportFormat, existingURL: URL?,
                                             label: String?, artwork: ScreenshotArtwork?) {
        let position = app.preferences.screenshotPreviewPosition
        guard position.isEnabled else { return }
        let logicalSize = NSSize(width: CGFloat(image.width) / scaleFactor, height: CGFloat(image.height) / scaleFactor)
        let item = ScreenshotPreviewItem(
            cgImage: image, artwork: artwork, thumbnail: NSImage(cgImage: thumbnail, size: logicalSize),
            scaleFactor: scaleFactor, format: format, fileURL: existingURL, label: label,
            pixelWidth: image.width, pixelHeight: image.height, isSavedToDestination: existingURL != nil
        )
        previewTray.show(item: item, position: position, autoDismissSeconds: app.preferences.screenshotPreviewAutoDismissSeconds)
    }

    private func copyImageToPasteboard(_ pngData: Data) -> Bool {
        // ImageIO already embedded the capture DPI. Avoid a second, uncompressed TIFF.
        let item = NSPasteboardItem()
        guard item.setData(pngData, forType: .png) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    private func sendToAIChat(image: CGImage, label: String?) {
        hideLauncher()
        let supportsImages = app.modelConfiguration?.capabilities.image != .unavailable

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let stagedURL = try? await ScreenshotOutputStore.shared.stage(image, label: label ?? "screenshot") else {
                WindowRoomHUD.shared.show(L10n.text("无法将截图传入对话"), kind: .error)
                return
            }

            if !supportsImages {
                // Current model does not support vision: fall back gracefully to OCR text extraction.
                let text = await ScreenshotOutputStore.shared.recognizeText(at: stagedURL)
                guard self.agentWindow.model.appendScreenshotOCRText(text) else {
                    WindowRoomHUD.shared.show(L10n.text("未识别到文字"), kind: .warning)
                    return
                }
                self.agentWindow.show()
                WindowRoomHUD.shared.show(L10n.text("当前模型暂不支持识图，已自动提取文字填入对话"), kind: .warning)
                return
            }

            self.agentWindow.show()
            // attach(fileURL:) synchronously imports a private copy into the conversation.
            self.agentWindow.model.attach(fileURL: stagedURL)
            await ScreenshotOutputStore.shared.remove(stagedURL)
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
        guard WindowPresentation.prepareForPresentation() else { return false }
        PermissionAuthorizationWindow.shared.show(.screenRecording, colorScheme: colorScheme)
        return false
    }

    private func readImageFromPasteboard() -> (image: CGImage, scale: CGFloat)? {
        guard let image = NSImage(pasteboard: pinPasteboard),
              image.size.width > 0, image.size.height > 0,
              image.size.width.isFinite, image.size.height.isFinite,
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cgImage.width > 0, cgImage.height > 0 else { return nil }
        return (cgImage, CGFloat(cgImage.width) / image.size.width)
    }
}

private extension ScreenshotArtwork {
    var editableSource: ScreenshotArtwork? {
        document.annotations.isEmpty && !beautify.isActive ? nil : self
    }
}

actor ScreenshotOutputStore {
    static let shared = ScreenshotOutputStore()
    private let tempStagingDirectory: URL
    // Directory enumeration can canonicalize /var to /private/var. Match by
    // filename inside this single staging directory, retaining the original URL.
    private var activeFiles: [String: URL] = [:]
    private var droppedFiles: [String: Task<Void, Never>] = [:]
    private let dropRetention: Duration

    init(directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("AskyScreenshots", isDirectory: true),
         dropRetention: Duration = .seconds(30)) {
        tempStagingDirectory = directory
        self.dropRetention = dropRetention
    }

    struct Result: Sendable {
        let pngData: Data?
        let savedURL: URL?
        let thumbnail: CGImage?
    }

    func prepare(_ image: CGImage, label: String?, dpi: Double, copy: Bool, format: ScreenshotExportFormat,
                 directory: URL?, preview: Bool) -> Result {
        let pngData = copy ? try? ScreenshotImageEncoder.encode(image, format: .png, dpi: dpi) : nil
        var savedURL: URL?
        if let directory {
            do {
                let data: Data
                if copy && format == .png {
                    guard let pngData else { throw ScreenshotImageEncoderError.finalizationFailed(.png) }
                    data = pngData
                } else {
                    data = try ScreenshotImageEncoder.encode(image, format: format, dpi: dpi)
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let filename = ScreenshotFilenameBuilder.makeFilename(label: label, format: format)
                let destination = ScreenshotFilenameBuilder.uniqueURL(in: directory, filename: filename)
                try data.write(to: destination, options: .atomic)
                savedURL = destination
            } catch {
                savedURL = nil
            }
        }
        return Result(pngData: pngData, savedURL: savedURL,
                      thumbnail: preview ? ScreenshotImageEncoder.thumbnail(image) : nil)
    }

    func stage(_ image: CGImage, label: String?, format: ScreenshotExportFormat = .png, dpi: Double = 144) throws -> URL {
        try Task.checkCancellation()
        let data = try ScreenshotImageEncoder.encode(image, format: format, dpi: dpi)
        try Task.checkCancellation()
        let fm = FileManager.default
        try fm.createDirectory(at: tempStagingDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let filename = ScreenshotFilenameBuilder.makeFilename(label: label, format: format)
        let url = ScreenshotFilenameBuilder.uniqueURL(in: tempStagingDirectory, filename: filename) { candidate in
            activeFiles[candidate.lastPathComponent] != nil || FileManager.default.fileExists(atPath: candidate.path)
        }
        guard fm.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            try? fm.removeItem(at: url)
            throw CocoaError(.fileWriteUnknown)
        }
        activeFiles[url.lastPathComponent] = url
        return url
    }

    func recognizeText(at url: URL) async -> String? {
        defer { remove(url) }
        return await OCRHelperClient.recognizeSingle(at: url)
    }

    func finishDrag(_ url: URL, succeeded: Bool) {
        guard succeeded else { remove(url); return }
        // URL drop receivers may only start reading after the source card closes.
        droppedFiles[url.lastPathComponent] = Task { [dropRetention] in
            do { try await Task.sleep(for: dropRetention) } catch { return }
            guard !Task.isCancelled else { return }
            remove(url)
        }
    }

    func remove(_ url: URL) {
        droppedFiles.removeValue(forKey: url.lastPathComponent)?.cancel()
        guard let url = activeFiles.removeValue(forKey: url.lastPathComponent) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func purgeStaleFiles() {
        for name in droppedFiles.keys {
            if let url = activeFiles[name] { remove(url) }
        }
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: tempStagingDirectory, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        for url in files where activeFiles[url.lastPathComponent] == nil && url.lastPathComponent.hasPrefix("Asky_") {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            try? fm.removeItem(at: url)
        }
    }
}
