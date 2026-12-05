import Foundation
import Vision

/// On-device text recognition powered by Apple Vision (offline, zero external cost).
///
/// Vision keeps its recognition networks resident in whichever process runs them, so the app
/// prefers to call this through the short-lived `asky-ocr` helper (see `OCRHelperProtocol`).
public enum ImageTextRecognizer {
    public nonisolated static func recognizeText(at url: URL) -> String? {
        performRecognition(using: VNImageRequestHandler(url: url, options: [:]))
    }

    public nonisolated static func recognizeText(in data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        return performRecognition(using: VNImageRequestHandler(data: data, options: [:]))
    }

    private nonisolated static func performRecognition(using handler: VNImageRequestHandler) -> String? {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
            do {
                try handler.perform([request])
            } catch {
                return nil
            }
            let lines = (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return lines.joined(separator: "\n")
        }
    }
}

/// Wire format between the app and the `asky-ocr` helper.
///
/// The app launches `asky-ocr <image-path>...`; the helper recognizes each image in order and
/// writes one JSON object per line to stdout, then exits so Vision's memory returns to the system.
/// `text == nil` means recognition failed; an empty string means the image has no text.
public enum OCRHelperProtocol {
    public static let executableName = "asky-ocr"

    public struct Result: Codable, Equatable, Sendable {
        public var path: String
        public var text: String?

        public init(path: String, text: String?) {
            self.path = path
            self.text = text
        }
    }

    public static func encodeLine(_ result: Result) -> Data {
        var data = (try? JSONEncoder().encode(result)) ?? Data()
        data.append(0x0A)
        return data
    }

    /// Decodes every complete, well-formed line; malformed or truncated lines are skipped.
    public static func decode(_ output: Data) -> [Result] {
        output.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(Result.self, from: Data($0)) }
    }

    /// Entry point of the helper executable. Returns the process exit status.
    public static func runHelper(paths: [String], output: FileHandle = .standardOutput) -> Int32 {
        guard !paths.isEmpty else { return 64 }
        for path in paths {
            let text = ImageTextRecognizer.recognizeText(at: URL(filePath: path))
            output.write(encodeLine(Result(path: path, text: text)))
        }
        return 0
    }
}
