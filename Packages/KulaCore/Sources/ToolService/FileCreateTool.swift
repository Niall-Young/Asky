import Foundation
import Contracts

/// Built-in agent-only tool that generates a local file inside the user's configured output directory
/// (defaulting to `~/Documents/Asky`) and returns verified metadata so the chat transcript renders
/// an interactive file card.
public struct FileCreateTool: ToolAdapter {
    public static let toolName = "file_create"
    public static let maxContentBytes = 2 * 1024 * 1024 // 2 MiB

    public static var defaultOutputDirectory: URL {
        if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            return documents.appendingPathComponent("Asky", isDirectory: true).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("Asky", isDirectory: true)
            .standardizedFileURL
    }

    private let outputDirectory: @Sendable () -> URL

    public init(outputDirectory: @escaping @Sendable () -> URL = { FileCreateTool.defaultOutputDirectory }) {
        self.outputDirectory = outputDirectory
    }

    public var deduplicatesArguments: Bool { false }

    public var definition: ToolDefinition {
        ToolDefinition(
            name: Self.toolName,
            summary: CoreLocalization.text("生成本地文件并在对话中展示文件卡片，支持 Markdown、PDF、DOCX、RTF、HTML、CSV、JSON、TXT 及常见代码文件"),
            inputSchema: [
                "type": "object",
                "properties": [
                    "fileName": [
                        "type": "string",
                        "description": .string(CoreLocalization.text("文件名（含扩展名），如 report.pdf、周报.docx、notes.md、data.csv，不能包含路径分隔符"))
                    ],
                    "content": [
                        "type": "string",
                        "description": .string(CoreLocalization.text("文件内容；生成 PDF/DOCX/RTF 时用结构化 Markdown 撰写正文，文本与代码文件直接写入对应内容"))
                    ],
                    "title": [
                        "type": "string",
                        "description": .string(CoreLocalization.text("可选文档标题，用于 PDF/DOCX/RTF 元数据"))
                    ],
                    "summary": [
                        "type": "string",
                        "description": .string(CoreLocalization.text("可选的一句话简介（不超过 80 字），显示在文件卡片上"))
                    ]
                ],
                "required": ["fileName", "content"],
                "additionalProperties": false
            ],
            source: .memory,
            effect: .write,
            writeKind: .create,
            confirmation: .never,
            externallyExposable: false
        )
    }

    public func preview(_ arguments: JSONValue) async throws -> ConfirmationPreview {
        let name = try Self.sanitizeFileName(arguments["fileName"]?.stringValue ?? "")
        return ConfirmationPreview(target: name, changes: [name])
    }

    public func execute(_ arguments: JSONValue) async throws -> AdapterOutput {
        let rawName = arguments["fileName"]?.stringValue ?? ""
        let fileName = try Self.sanitizeFileName(rawName)
        guard let content = arguments["content"]?.stringValue,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError(.invalidArguments, CoreLocalization.text("文件内容不能为空"))
        }
        guard content.utf8.count <= Self.maxContentBytes else {
            throw ToolError(.invalidArguments, CoreLocalization.text("文件内容超过大小上限"))
        }

        let title = arguments["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSummary = arguments["summary"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = rawSummary.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }

        let fileExtension = URL(filePath: fileName).pathExtension.lowercased()
        let generated: DocumentFileGenerator.Output
        do {
            generated = try DocumentFileGenerator.generate(
                content: content,
                fileExtension: fileExtension,
                title: (title?.isEmpty == false) ? title : URL(filePath: fileName).deletingPathExtension().lastPathComponent
            )
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("文件生成失败：%@", error.localizedDescription))
        }

        let folder = outputDirectory().standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("文件生成失败：%@", error.localizedDescription))
        }

        let (destination, resolvedFileName) = Self.uniqueDestination(in: folder, fileName: fileName)
        do {
            try generated.data.write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
        } catch {
            throw ToolError(.adapterFailure, CoreLocalization.format("文件生成失败：%@", error.localizedDescription))
        }

        let mimeType = GeneratedFileCard.inferredMimeType(forExtension: fileExtension)
        var payload: [String: JSONValue] = [
            "fileName": .string(resolvedFileName),
            "path": .string(destination.path),
            "fileExtension": .string(fileExtension),
            "mimeType": .string(mimeType),
            "byteSize": .number(Double(generated.data.count)),
            "managed": false
        ]
        if let summary { payload["summary"] = .string(summary) }
        if let pageCount = generated.pageCount { payload["pageCount"] = .number(Double(pageCount)) }

        return AdapterOutput(
            output: .object(payload),
            targets: [TargetRef(kind: "file", identifier: destination.path)]
        )
    }

    public func readback(_ arguments: JSONValue, output: AdapterOutput?) async -> JSONValue? {
        guard let output,
              let path = output.output["path"]?.stringValue else { return nil }
        let url = URL(filePath: path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let diskSize = values.fileSize, diskSize > 0 else {
            return nil
        }
        var verified = output.output.objectValue ?? [:]
        verified["byteSize"] = .number(Double(diskSize))
        return .object(verified)
    }

    public static func sanitizeFileName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 180 else {
            throw ToolError(.invalidArguments, CoreLocalization.text("文件名无效，请提供不含路径分隔符的合法文件名"))
        }
        guard !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.contains(":"),
              trimmed != ".",
              trimmed != "..",
              !trimmed.hasPrefix(".") else {
            throw ToolError(.invalidArguments, CoreLocalization.text("文件名无效，请提供不含路径分隔符的合法文件名"))
        }
        let cleaned = trimmed.filter { ch in
            !(ch.unicodeScalars.count == 1 && ch.unicodeScalars.first!.value < 0x20)
        }
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else {
            throw ToolError(.invalidArguments, CoreLocalization.text("文件名无效，请提供不含路径分隔符的合法文件名"))
        }
        try DocumentFileGenerator.validateExtension(URL(filePath: cleaned).pathExtension)
        return cleaned
    }

    /// Picks a collision-free flat file path inside `directory` (e.g. `report.pdf`, `report 2.pdf`, `report 3.pdf`).
    public static func uniqueDestination(in directory: URL, fileName: String) -> (url: URL, fileName: String) {
        let initial = directory.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: initial.path) {
            return (initial, fileName)
        }
        let ext = initial.pathExtension
        let stem = ext.isEmpty ? fileName : initial.deletingPathExtension().lastPathComponent
        for suffix in 2...1000 {
            let candidateName = ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)"
            let candidateURL = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidateURL.path) {
                return (candidateURL, candidateName)
            }
        }
        let stamp = Int(Date().timeIntervalSince1970)
        let fallbackName = ext.isEmpty ? "\(stem)-\(stamp)" : "\(stem)-\(stamp).\(ext)"
        return (directory.appendingPathComponent(fallbackName), fallbackName)
    }
}
