import AppKit
import Contracts
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Explicit user-initiated actions on AI-generated files: save copy, copy text content,
/// drag out to Finder/other apps, and open with the system default application.
@MainActor
public enum GeneratedFileService {
    /// Opens an `NSSavePanel` defaulting to `~/Downloads` and atomically copies the file to the chosen path.
    @discardableResult
    public static func saveCopy(
        of sourceURL: URL,
        suggestedName: String? = nil,
        for window: NSWindow? = nil
    ) async throws -> URL? {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let name = (suggestedName?.isEmpty == false) ? suggestedName! : sourceURL.lastPathComponent
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = name
        let ext = URL(filePath: name).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [type]
        }
        if let downloads = try? FileManager.default.url(
            for: .downloadsDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) {
            panel.directoryURL = downloads
        }
        let response: NSApplication.ModalResponse
        if let window {
            response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { result in
                    continuation.resume(returning: result)
                }
            }
        } else {
            response = panel.runModal()
        }
        guard response == .OK, let destination = panel.url else { return nil }
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    /// Extracts and copies human-readable text content from plain/markdown/code, PDF, DOCX, or RTF files.
    @discardableResult
    public static func copyTextContent(of url: URL) -> Bool {
        guard let text = extractCopyableText(of: url), !text.isEmpty else { return false }
        return MessageClipboard.copy(text)
    }

    public static func canCopyTextContent(of url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let ext = url.pathExtension.lowercased()
        if ["pdf", "docx", "rtf"].contains(ext) { return true }
        if case .markdown? = PreviewFile(url: url) { return true }
        if case .plainText? = PreviewFile(url: url) { return true }
        return false
    }

    public static func extractCopyableText(of url: URL) -> String? {
        guard let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .ubiquitousItemDownloadingStatusKey]),
              info.isRegularFile == true, info.ubiquitousItemDownloadingStatus != .notDownloaded,
              let size = info.fileSize, size <= ComposerAttachmentService.maxFileBytes else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" {
            guard let doc = PDFDocument(url: url) else { return nil }
            let text = doc.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }
        if ext == "docx" || ext == "rtf" {
            guard let attr = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else {
                return nil
            }
            let text = attr.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        guard size <= 2 * 1024 * 1024, let data = try? Data(contentsOf: url), data.count <= 2 * 1024 * 1024 else { return nil }
        let encoding: String.Encoding = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            ? .utf16 : .utf8
        guard var text = String(data: data, encoding: encoding), !text.utf8.contains(0) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    /// Creates an `NSItemProvider` that allows dragging the generated file directly onto Desktop, Finder, Mail, or chat apps.
    public static func dragItemProvider(for url: URL, fileName: String? = nil) -> NSItemProvider {
        guard FileManager.default.fileExists(atPath: url.path) else { return NSItemProvider() }
        let provider = NSItemProvider()
        provider.suggestedName = (fileName?.isEmpty == false) ? fileName! : url.lastPathComponent
        let fileURLData = Data(url.absoluteString.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { completion in
            completion(fileURLData, nil)
            return nil
        }
        if let type = UTType(filenameExtension: url.pathExtension) {
            provider.registerFileRepresentation(
                forTypeIdentifier: type.identifier,
                fileOptions: [],
                visibility: .all
            ) { completion in
                completion(url, false, nil)
                return nil
            }
        }
        return provider
    }

    public static let blockedAutoOpenExtensions: Set<String> = [
        "app", "terminal", "command", "tool", "workflow", "action", "pkg", "mpkg", "dmg",
        "inetloc", "webloc", "fileloc", "applescript", "scpt", "scptd", "osa", "sh", "zsh",
        "bash", "mobileconfig", "shortcut", "url", "alias"
    ]

    public static func isDangerousToAutoOpen(_ url: URL) -> Bool {
        let file = url.resolvingSymlinksInPath()
        guard !blockedAutoOpenExtensions.contains(url.pathExtension.lowercased()),
              !blockedAutoOpenExtensions.contains(file.pathExtension.lowercased()),
              let values = try? file.resourceValues(forKeys: [.contentTypeKey, .isAliasFileKey, .isExecutableKey]),
              values.isAliasFile != true, values.isExecutable != true, let type = values.contentType else {
            return true
        }
        return [UTType.executable, .bundle, .application, .script].contains { type.conforms(to: $0) }
    }

    @discardableResult
    public static func openWithDefaultApp(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard !isDangerousToAutoOpen(url) else { return false }
        return NSWorkspace.shared.open(url)
    }

    /// Prompts the user to pick a directory for storing AI-generated files.
    public static func chooseOutputDirectory(initial: URL) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = CoreLocalization.text("选择生成文件目录")
        panel.message = CoreLocalization.text("选择 AI 生成文件的默认保存文件夹")
        panel.prompt = CoreLocalization.text("选择")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.resolvesAliases = true
        if FileManager.default.fileExists(atPath: initial.path) {
            panel.directoryURL = initial
        } else {
            let parent = initial.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                panel.directoryURL = parent
            }
        }
        return await panel.presentSheetOrModal() == .OK ? panel.url?.standardizedFileURL : nil
    }

    /// Opens the configured generated-files directory in Finder, creating it first if needed.
    @discardableResult
    public static func openOutputDirectory(_ url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return NSWorkspace.shared.open(url)
    }
}
