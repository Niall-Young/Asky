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
    private var previewTray: ScreenshotPreviewTrayController!
    private var pinManager: ScreenshotPinManager!

    private let tempStagingDirectory: URL

    init(
        app: AppModel,
        agentWindow: AgentWindowController,
        hideLauncher: @escaping () -> Void
    ) {
        self.app = app
        self.agentWindow = agentWindow
        self.hideLauncher = hideLauncher
        self.tempStagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AskyScreenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempStagingDirectory, withIntermediateDirectories: true)

        self.pinManager = ScreenshotPinManager(callbacks: ScreenshotPinCallbacks(
            onCopy: { [weak self] image in self?.copyImageToPasteboard(image, showHUD: true) },
            onSave: { [weak self] image, label in _ = self?.saveImageToDisk(image, label: label, showHUD: true) },
            onOCR: { [weak self] image in self?.runOCR(on: image) },
            onAskAI: { [weak self] image, label, preset in self?.sendToAIChat(image: image, label: label, preset: preset) }
        ))

        self.previewTray = ScreenshotPreviewTrayController(callbacks: ScreenshotPreviewCallbacks(
            onCopy: { [weak self] item in self?.copyImageToPasteboard(item.cgImage, showHUD: true) },
            onSave: { [weak self] item in _ = self?.saveImageToDisk(item.cgImage, label: item.label, showHUD: true) },
            onPin: { [weak self] item in self?.pinManager.pin(image: item.cgImage, label: item.label) },
            onOCR: { [weak self] item in self?.runOCR(on: item.cgImage) },
            onAskAI: { [weak self] item, preset in self?.sendToAIChat(image: item.cgImage, label: item.label, preset: preset) },
            onDismiss: { _ in }
        ))
    }

    // MARK: - Command Dispatch

    func execute(_ command: ScreenshotCommand, afterHidingLauncher: Bool) {
        guard app.preferences.screenshotEnabled,
              app.isSearchCommandEnabled(command.rawValue) else { return }

        if command == .pin, let pastedImage = readImageFromPasteboard() {
            pinManager.pin(image: pastedImage, label: nil)
            WindowRoomHUD.shared.show(L10n.text("已贴图置顶"), kind: .success)
            return
        }

        if command == .scroll {
            WindowRoomHUD.shared.show(L10n.text("滚动截长图功能将在下一阶段上线"), kind: .warning)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            if afterHidingLauncher {
                try? await Task.sleep(for: .milliseconds(160))
            }
            guard await self.ensureScreenRecordingPermission() else { return }

            switch command {
            case .area:
                await self.startSelectionOverlay(mode: .standard)
            case .ocr:
                await self.startSelectionOverlay(mode: .ocrOnly)
            case .pin:
                await self.startSelectionOverlay(mode: .pinOnly)
            case .fullScreen:
                await self.captureCurrentFullScreen()
            case .scroll:
                break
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
        activeOverlay?.dismiss()
        activeOverlay = nil
        previewTray.dismissAll()
    }

    // MARK: - Selection Overlay & Full Screen

    private func startSelectionOverlay(mode: ScreenshotOverlayMode) async {
        activeOverlay?.dismiss()
        activeOverlay = nil

        do {
            let frames = try await ScreenshotCaptureEngine.captureAllDisplays(
                includeCursor: app.preferences.screenshotIncludeCursor
            )
            let session = ScreenshotSelectionOverlaySession(
                frames: frames,
                mode: mode,
                colorFormat: app.preferences.screenColorFormat,
                includeWindowShadow: app.preferences.screenshotIncludeWindowShadow,
                includeCursor: app.preferences.screenshotIncludeCursor
            ) { [weak self] outcome in
                self?.activeOverlay = nil
                self?.handleOverlayOutcome(outcome)
            }
            activeOverlay = session
            session.present()
        } catch {
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
        }
    }

    private func captureCurrentFullScreen() async {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? NSScreen.screens.first else {
            WindowRoomHUD.shared.show(L10n.text("未检测到可用显示器"), kind: .error)
            return
        }
        do {
            let frame = try await ScreenshotCaptureEngine.captureDisplay(
                screen,
                includeCursor: app.preferences.screenshotIncludeCursor
            )
            handleConfirmedScreenshot(frame.image, label: L10n.text("全屏"))
        } catch {
            WindowRoomHUD.shared.show(error.localizedDescription, kind: .error)
        }
    }

    private func handleOverlayOutcome(_ outcome: ScreenshotOverlayOutcome) {
        switch outcome {
        case .cancel:
            break
        case .copyDefault(let image, let label):
            handleConfirmedScreenshot(image, label: label)
        case .save(let image, let label):
            if let savedURL = saveImageToDisk(image, label: label, showHUD: true) {
                presentPreviewTrayIfEnabled(image: image, existingURL: savedURL, label: label, isSaved: true)
            }
        case .pin(let image, let screenRect, let label):
            pinManager.pin(image: image, initialScreenRect: screenRect, label: label)
        case .ocr(let image):
            runOCR(on: image)
        case .askAI(let image, let label, let preset):
            sendToAIChat(image: image, label: label, preset: preset)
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

    private func handleConfirmedScreenshot(_ image: CGImage, label: String?) {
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
        presentPreviewTrayIfEnabled(image: image, existingURL: savedURL, label: label, isSaved: savedURL != nil)
    }

    private func presentPreviewTrayIfEnabled(image: CGImage, existingURL: URL?, label: String?, isSaved: Bool) {
        guard app.preferences.screenshotShowPreviewOverlay else { return }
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
            nsImage: nsImage,
            fileURL: dragURL,
            label: label,
            pixelWidth: image.width,
            pixelHeight: image.height,
            isSavedToDestination: isSaved
        )
        previewTray.show(item: item, autoDismissSeconds: app.preferences.screenshotPreviewAutoDismissSeconds)
    }

    // MARK: - Copy, Save, OCR, Ask AI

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
        let directory = resolveSaveDirectory()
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

    private func runOCR(on image: CGImage) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let tempURL = try? self.writeStagingFile(image: image, format: .png, label: "ocr") else {
                WindowRoomHUD.shared.show(L10n.text("文字识别失败"), kind: .error)
                return
            }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let recognized = await self.recognizeText(at: tempURL)
            guard let text = recognized?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                WindowRoomHUD.shared.show(L10n.text("未识别到文字"), kind: .warning)
                return
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            WindowRoomHUD.shared.show(L10n.text("已复制识别文字"), kind: .success)
        }
    }

    private func sendToAIChat(image: CGImage, label: String?, preset: ScreenshotAskAIPreset) {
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
                let fallbackPrompt: String
                if let presetPrompt = preset.defaultPrompt {
                    fallbackPrompt = recognized.isEmpty ? presetPrompt : "\(presetPrompt)\n\n\(recognized)"
                } else {
                    fallbackPrompt = recognized
                }
                self.agentWindow.showPrefilling(prompt: fallbackPrompt, startNewConversation: preset.startsNewConversation)
                WindowRoomHUD.shared.show(L10n.text("当前模型暂不支持识图，已自动提取文字填入对话"), kind: .warning)
                return
            }

            if preset.startsNewConversation {
                self.agentWindow.showPrefilling(prompt: preset.defaultPrompt, startNewConversation: true)
            } else {
                self.agentWindow.show()
                if let prompt = preset.defaultPrompt {
                    self.agentWindow.model.prefillDraft(prompt)
                }
            }
            self.agentWindow.model.attach(fileURL: stagedURL)
            if preset.autoSubmit, let prompt = preset.defaultPrompt, !prompt.isEmpty {
                self.agentWindow.model.send()
            }
        }
    }

    // MARK: - Helpers

    private func ensureScreenRecordingPermission() async -> Bool {
        let state = await SystemPermissions.state(.screenRecording)
        if state == .authorized { return true }
        let colorScheme: ColorScheme = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        PermissionAuthorizationWindow.shared.show(.screenRecording, colorScheme: colorScheme)
        return false
    }

    private func resolveSaveDirectory() -> URL {
        if let custom = app.preferences.screenshotSaveDirectoryPath, !custom.isEmpty {
            return URL(filePath: custom)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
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
