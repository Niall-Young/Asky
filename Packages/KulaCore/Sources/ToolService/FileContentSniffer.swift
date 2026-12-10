import Contracts
import Foundation
import UniformTypeIdentifiers

/// Result of inspecting file header bytes instead of trusting filename extensions alone.
public struct SniffedFileType: Sendable, Equatable {
    public let kind: AttachmentKind
    public let mimeType: String
    public let fileExtension: String

    public init(kind: AttachmentKind, mimeType: String, fileExtension: String) {
        self.kind = kind
        self.mimeType = mimeType
        self.fileExtension = fileExtension
    }
}

/// Magic-bytes content sniffer so mislabeled attachments (e.g. a PDF renamed to `.png` or a binary
/// renamed to `.txt`) are classified by their actual bytes rather than extension/MIME alone.
public enum FileContentSniffer {
    public static let sampleLimit = 4096

    public static func readHeader(from url: URL, maxBytes: Int = sampleLimit) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: maxBytes)) ?? Data()
    }

    public static func isPDF(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let prefix = data.prefix(1024)
        return prefix.range(of: Data("%PDF-".utf8)) != nil
    }

    public static func isPDF(at url: URL) -> Bool {
        isPDF(readHeader(from: url, maxBytes: 1024))
    }

    /// Identifies concrete binary formats from leading magic bytes. Returns `nil` when bytes do not
    /// match a known binary signature (so callers can fall back to extension or text heuristics).
    public static func sniffBinary(_ data: Data) -> SniffedFileType? {
        guard data.count >= 3 else { return nil }
        let bytes = [UInt8](data.prefix(sampleLimit))

        // PNG
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return SniffedFileType(kind: .image, mimeType: "image/png", fileExtension: "png")
        }
        // JPEG
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return SniffedFileType(kind: .image, mimeType: "image/jpeg", fileExtension: "jpg")
        }
        // GIF
        if bytes.count >= 6,
           (startsWithASCII(bytes, "GIF87a") || startsWithASCII(bytes, "GIF89a")) {
            return SniffedFileType(kind: .image, mimeType: "image/gif", fileExtension: "gif")
        }
        // TIFF
        if bytes.count >= 4,
           ((bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)) {
            return SniffedFileType(kind: .image, mimeType: "image/tiff", fileExtension: "tiff")
        }
        // BMP (verify reserved bytes == 0 and valid DIB header size to avoid matching text starting with "BM")
        if bytes.count >= 18,
           bytes[0] == 0x42, bytes[1] == 0x4D,
           bytes[6] == 0x00, bytes[7] == 0x00, bytes[8] == 0x00, bytes[9] == 0x00 {
            let dibSize = UInt32(bytes[14]) | (UInt32(bytes[15]) << 8)
                | (UInt32(bytes[16]) << 16) | (UInt32(bytes[17]) << 24)
            if [12, 40, 52, 56, 108, 124].contains(dibSize) {
                return SniffedFileType(kind: .image, mimeType: "image/bmp", fileExtension: "bmp")
            }
        }
        // RIFF containers (WebP / WAV)
        if bytes.count >= 12, startsWithASCII(bytes, "RIFF") {
            let form = String(bytes: bytes[8..<12], encoding: .ascii)
            if form == "WEBP" {
                return SniffedFileType(kind: .image, mimeType: "image/webp", fileExtension: "webp")
            }
            if form == "WAVE" {
                return SniffedFileType(kind: .file, mimeType: "audio/wav", fileExtension: "wav")
            }
        }
        // PDF (allow standard leading offset within first 1024 bytes)
        if isPDF(data) {
            return SniffedFileType(kind: .file, mimeType: "application/pdf", fileExtension: "pdf")
        }
        // ISO-BMFF (HEIC / MOV / M4A / MP4)
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 { // "ftyp"
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "heim", "mif1", "heis", "msf1"].contains(brand) {
                return SniffedFileType(kind: .image, mimeType: "image/heic", fileExtension: "heic")
            }
            if brand.hasPrefix("qt") {
                return SniffedFileType(kind: .file, mimeType: "video/quicktime", fileExtension: "mov")
            }
            if brand == "M4A " || brand == "M4B " {
                return SniffedFileType(kind: .file, mimeType: "audio/mp4", fileExtension: "m4a")
            }
            return SniffedFileType(kind: .file, mimeType: "video/mp4", fileExtension: "mp4")
        }
        // Audio / Video
        if startsWithASCII(bytes, "ID3")
            || (bytes[0] == 0xFF && (bytes[1] == 0xFB || bytes[1] == 0xF3 || bytes[1] == 0xF2)) {
            return SniffedFileType(kind: .file, mimeType: "audio/mpeg", fileExtension: "mp3")
        }
        if bytes.count >= 4, startsWithASCII(bytes, "OggS") {
            return SniffedFileType(kind: .file, mimeType: "audio/ogg", fileExtension: "ogg")
        }
        if bytes.count >= 4, startsWithASCII(bytes, "fLaC") {
            return SniffedFileType(kind: .file, mimeType: "audio/flac", fileExtension: "flac")
        }
        if bytes.count >= 4,
           bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 {
            return SniffedFileType(kind: .file, mimeType: "video/webm", fileExtension: "webm")
        }
        // Executables (Mach-O, ELF, PE) — never mistake for text or image.
        if bytes.count >= 4 {
            let magic = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            if [0xCFFAEDFE, 0xFEEDFACF, 0xCEFAEDFE, 0xFEEDFACE, 0xCAFEBABE, 0x7F454C46].contains(magic) {
                return SniffedFileType(kind: .file, mimeType: "application/octet-stream", fileExtension: "bin")
            }
        }
        if bytes.count >= 64, bytes[0] == 0x4D, bytes[1] == 0x5A, bytes.prefix(64).contains(0x00) {
            return SniffedFileType(kind: .file, mimeType: "application/octet-stream", fileExtension: "bin")
        }
        // ZIP / Office Open XML
        if bytes.count >= 4,
           bytes[0] == 0x50, bytes[1] == 0x4B, bytes[2] == 0x03, bytes[3] == 0x04 {
            let head = data.prefix(sampleLimit)
            if head.range(of: Data("word/".utf8)) != nil {
                return SniffedFileType(
                    kind: .file,
                    mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                    fileExtension: "docx"
                )
            }
            if head.range(of: Data("xl/".utf8)) != nil {
                return SniffedFileType(
                    kind: .file,
                    mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    fileExtension: "xlsx"
                )
            }
            if head.range(of: Data("ppt/".utf8)) != nil {
                return SniffedFileType(
                    kind: .file,
                    mimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                    fileExtension: "pptx"
                )
            }
            return SniffedFileType(kind: .file, mimeType: "application/zip", fileExtension: "zip")
        }
        return nil
    }

    /// True when the sample bytes decode cleanly as UTF-8 text without NUL bytes or binary control noise.
    public static func looksLikeUTF8Text(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        if data.contains(0x00) { return false }

        // Trim up to 3 trailing bytes in case the sample cut a multi-byte UTF-8 character in half.
        var trimmed = data
        var decoded: String?
        for _ in 0..<4 {
            if let s = String(data: trimmed, encoding: .utf8) {
                decoded = s
                break
            }
            guard !trimmed.isEmpty else { break }
            trimmed = trimmed.dropLast()
        }
        guard let text = decoded, !text.isEmpty else { return false }

        var controlCount = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            let v = scalar.value
            if (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D && v != 0x0C) || v == 0x7F {
                controlCount += 1
            }
        }
        return total > 0 && Double(controlCount) / Double(total) < 0.02
    }

    /// Classifies an attachment using magic bytes first, then filename extension UTType, then UTF-8 text heuristic.
    public static func classify(url: URL, header: Data? = nil) -> (kind: AttachmentKind, mimeType: String) {
        let sample = header ?? readHeader(from: url)
        if let sniffed = sniffBinary(sample) {
            return (sniffed.kind, sniffed.mimeType)
        }

        let ext = url.pathExtension
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        if let type {
            let kind: AttachmentKind = type.conforms(to: .image) ? .image
                : type.conforms(to: .text) ? .text : .file
            let mime = type.preferredMIMEType ?? (kind == .text ? "text/plain" : "application/octet-stream")
            return (kind, mime)
        }

        if looksLikeUTF8Text(sample) {
            return (.text, "text/plain")
        }
        return (.file, "application/octet-stream")
    }

    private static func startsWithASCII(_ bytes: [UInt8], _ prefix: String) -> Bool {
        let target = Array(prefix.utf8)
        guard bytes.count >= target.count else { return false }
        for i in 0..<target.count where bytes[i] != target[i] {
            return false
        }
        return true
    }
}
