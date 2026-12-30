import Contracts
import Foundation
import ToolService

public struct CaptureWindow: Equatable, Sendable {
    public let id: UInt32
    public let pid: Int32
    public let launched: Date
    public let title: String
    public let application: String

    public init(id: UInt32, pid: Int32, launched: Date, title: String, application: String) {
        self.id = id
        self.pid = pid
        self.launched = launched
        self.title = title
        self.application = application
    }
}

public enum CaptureScreen: Equatable, Sendable {
    case area, scroll, fullScreen(UInt32), window(CaptureWindow)
}

public struct CaptureImage: Sendable {
    public let data: Data
    public let width: Int
    public let height: Int
    public let scale: Double

    public init(data: Data, width: Int, height: Int, scale: Double = 1) {
        self.data = data
        self.width = width
        self.height = height
        self.scale = scale
    }
}

public struct CaptureColor: Equatable, Sendable {
    public let color: ScreenColor
    public let date: Date
    public init(_ color: ScreenColor, date: Date) { self.color = color; self.date = date }
}

public struct CaptureStop: Error {
    let outcome: OpenRouteOutcome
    public init(_ outcome: OpenRouteOutcome) { self.outcome = outcome }
}

/// Native operations stay behind this boundary so tests require no WindowServer, TCC or general pasteboard.
@MainActor public protocol DesktopCaptureHost: AnyObject {
    func denial(_ action: CaptureAction) -> OpenRouteOutcome?
    var screenAuthorized: Bool { get }
    var screenBusy: Bool { get }
    var currentDisplay: UInt32? { get }
    var externalPID: Int32? { get }
    func windows() -> [CaptureWindow]
    func captureScreen(_ target: CaptureScreen) async throws -> CaptureImage
    var clipboardRevision: Int { get }
    func clipboardImage(revision: Int) async throws -> CaptureImage?
    func historyImage(itemRef: String) async throws -> CaptureImage?
    func recognize(_ image: CaptureImage) async -> String?
    func pin(_ image: CaptureImage) async -> Bool
    func attach(_ image: CaptureImage, session: String) async -> Bool
    var colorFormat: ScreenColorFormat { get }
    var colors: [CaptureColor] { get }
    func sample() async throws -> ScreenColor?
    func copy(_ text: String) -> Bool
    func readCopiedText() -> String?
    func record(_ color: ScreenColor) throws
    func delete(_ entry: CaptureColor) throws
}

@MainActor public final class DesktopCaptureBridge: CaptureBridge {
    private struct Ref<Value> {
        var id = UUID().uuidString
        let session: String
        let date: Date
        let value: Value
    }

    private enum Input {
        case screen(CaptureScreen), image(Ref<CaptureImage>), clipboard(Int, fallback: Bool), history(String)
        case color(Ref<CaptureColor>), none

        var binding: String {
            switch self {
            case .screen(let target): "screen:\(target)"
            case .image(let ref): ref.id
            case .clipboard(let revision, _): "clipboard:\(revision)"
            case .history(let id): "history:\(id)"
            case .color(let ref): ref.id
            case .none: "-"
            }
        }

        var label: String? {
            switch self {
            case .screen(.window(let w)): [w.application, w.title].filter { !$0.isEmpty }.joined(separator: " — ")
            case .screen(.fullScreen(let display)): CoreLocalization.text("全屏截图") + " #\(display)"
            case .image(let ref): CoreLocalization.text("本次对话的截图") + " " + Args.iso(ref.date)
            case .clipboard(_, let fallback): fallback ? CoreLocalization.text("优先使用剪贴板图片，否则截取选定区域") : CoreLocalization.text("剪贴板图片")
            case .history(let id): CoreLocalization.text("剪贴板历史图片") + " " + id
            case .color(let ref): ref.value.color.formatted(.hex)
            case .none, .screen: nil
            }
        }
    }

    private let host: @MainActor @Sendable () -> (any DesktopCaptureHost)?
    private let now: @Sendable () -> Date
    private var images: [Ref<CaptureImage>] = []
    private var windows: [Ref<CaptureWindow>] = []
    private var colors: [Ref<CaptureColor>] = []
    private var cleanup: Task<Void, Never>?
    private var capturing = false

    public nonisolated init(now: @escaping @Sendable () -> Date = { Date() },
                            host: @escaping @MainActor @Sendable () -> (any DesktopCaptureHost)?) {
        self.now = now
        self.host = host
    }

    private func expire() {
        let cutoff = now().addingTimeInterval(-300)
        images.removeAll { $0.date <= cutoff }
        windows.removeAll { $0.date <= cutoff }
        colors.removeAll { $0.date <= cutoff }
    }

    private func scheduleCleanup() {
        guard cleanup == nil else { return }
        cleanup = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self else { return }
            self.cleanup = nil
            self.expire()
            if !self.images.isEmpty || !self.windows.isEmpty || !self.colors.isEmpty { self.scheduleCleanup() }
        }
    }

    // Keep the caller-scoped desktop ID usable by both window management and capture.
    func bindWindowReferences(_ issued: [(DesktopWindow, String)]) {
        guard case .agent(let session) = ToolAccess.origin, !session.isEmpty,
              ToolAccess.denial(for: .launcher, feature: .screenshot) == nil,
              ToolAccess.denial(for: .windowManagement, feature: .windowManagement) == nil,
              let host = host(), host.screenAuthorized, host.denial(.window) == nil else { return }
        expire()
        let candidates = host.windows()
        for (target, id) in issued where !target.entry.isMinimized {
            let matches = candidates.filter {
                $0.pid == target.owner.pid && $0.launched == target.owner.launchTime && $0.title == target.entry.title
            }
            guard matches.count == 1, let window = matches.first else { continue }
            windows.append(Ref(id: id, session: session, date: now(), value: window))
        }
        windows = Array(windows.suffix(160))
        scheduleCleanup()
    }

    private func input(_ r: CaptureRequest, _ host: any DesktopCaptureHost) throws -> Input {
        expire()
        if let stop = r.denial ?? host.denial(r.action) { throw CaptureStop(stop) }
        let a = r.arguments
        switch r.action {
        case .colors, .pickColor: return .none
        case .deleteColor, .copyColor:
            guard let ref = colors.first(where: { $0.session == r.session && $0.id == a["colorRef"]?.stringValue }),
                  host.colors.contains(ref.value) else { throw CaptureStop(.notFound) }
            return .color(ref)
        case .recent, .ocr, .pin, .askAI:
            if r.usesClipboard {
                if let item = a["itemRef"]?.stringValue { return .history(item) }
                return .clipboard(host.clipboardRevision, fallback: r.source == nil)
            }
            if r.action != .askAI || r.source != nil || a["captureRef"] != nil {
                let id = a["captureRef"]?.stringValue
                guard let image = images.last(where: { $0.session == r.session && (id == nil || id == $0.id) })
                else { throw CaptureStop(.notFound) }
                return .image(image)
            }
        default: break
        }
        try checkScreen(host)
        switch r.action {
        case .area: return .screen(.area)
        case .scroll: return .screen(.scroll)
        case .fullScreen:
            guard let id = host.currentDisplay else { throw CaptureStop(.notFound) }
            return .screen(.fullScreen(id))
        default:
            if let id = a["windowRef"]?.stringValue {
                guard let ref = windows.first(where: { $0.session == r.session && $0.id == id }),
                      host.windows().contains(ref.value) else { throw CaptureStop(.notFound) }
                return .screen(.window(ref.value))
            }
            guard let pid = host.externalPID, let window = host.windows().first(where: { $0.pid == pid })
            else { throw CaptureStop(.notFound) }
            return .screen(.window(window))
        }
    }

    private func checkScreen(_ host: any DesktopCaptureHost) throws {
        guard host.screenAuthorized else { throw CaptureStop(.missingPermission(.screenRecording)) }
        guard !capturing, !host.screenBusy else { throw CaptureStop(.busy) }
    }

    func preview(_ r: CaptureRequest) -> ConfirmationPreview {
        var preview = ConfirmationPreview(target: r.action.title, changes: [r.action.title], title: r.action.title)
        guard let host = host() else { preview.stopped = .notFound; return preview }
        do {
            let input = try input(r, host)
            preview.binding = input.binding
            preview.target = input.label ?? r.action.title
        } catch let stop as CaptureStop { preview.stopped = stop.outcome }
        catch { preview.stopped = .failed(r.action.title) }
        return preview
    }

    public func capture(request: JSONValue) async throws -> JSONValue {
        let r = try CaptureRequest(request)
        guard let host = host() else { return OpenRouteOutcome.notFound.receipt(url: nil, inChat: true) }
        do {
            let input = try input(r, host)
            if r.action != .recent && r.action != .colors {
                guard ToolAccess.approvedBinding == input.binding else { throw CaptureStop(.notFound) }
            }
            try Task.checkCancellation()
            var result = try await perform(r, input, host)
            result["status"] = result["status"] ?? "completed"
            result["action"] = .string(r.action.rawValue)
            return .object(result)
        } catch let stop as CaptureStop { return stop.outcome.receipt(url: nil, inChat: true) }
        catch is CancellationError { return OpenRouteOutcome.cancelled.receipt(url: nil, inChat: true) }
        catch { return OpenRouteOutcome.failed(r.action.title).receipt(url: nil, inChat: true) }
    }

    private func perform(_ r: CaptureRequest, _ input: Input, _ host: any DesktopCaptureHost) async throws -> [String: JSONValue] {
        if r.action.feature == .colorPicker { return try await colorAction(r, input, host) }
        let image: CaptureImage
        var output = [String: JSONValue]()
        var screen: CaptureScreen?
        switch input {
        case .image(let ref):
            image = ref.value
            output = metadata(ref)
        case .history(let id):
            guard let loaded = try await host.historyImage(itemRef: id) else { throw CaptureStop(.notFound) }
            image = loaded
        case .clipboard(let revision, let fallback):
            let loaded = try await host.clipboardImage(revision: revision)
            guard revision == host.clipboardRevision else { throw CaptureStop(.notFound) }
            if let loaded { image = loaded }
            else if fallback {
                if let denied = r.denial ?? host.denial(.area) { throw CaptureStop(denied) }
                screen = .area
                image = try await acquire(.area, host)
            } else { throw CaptureStop(.notFound) }
        case .screen(let target):
            screen = target
            image = try await acquire(target, host)
        default: throw CaptureStop(.notFound)
        }
        try Task.checkCancellation()
        if let denied = r.denial ?? host.denial(r.action) { throw CaptureStop(denied) }
        if screen != nil {
            guard host.screenAuthorized else { throw CaptureStop(.missingPermission(.screenRecording)) }
            let budget = 64 * 1024 * 1024
            guard !image.data.isEmpty, image.data.count <= budget, image.width > 0, image.height > 0 else {
                throw CaptureStop(.failed(r.action.title))
            }
            let ref = Ref(session: r.session, date: now(), value: image)
            images.append(ref)
            while images.count > 8 || images.reduce(0, { $0 + $1.value.data.count }) > budget { images.removeFirst() }
            scheduleCleanup()
            output = metadata(ref)
        }
        switch r.action {
        case .ocr:
            guard let text = await host.recognize(image) else { throw CaptureStop(.failed(r.action.title)) }
            try Task.checkCancellation()
            if let denied = r.denial ?? host.denial(r.action) { throw CaptureStop(denied) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            output["empty"] = .bool(trimmed.isEmpty)
            output["text"] = .string(trimmed)
        case .pin:
            guard await host.pin(image) else { throw CaptureStop(.failed(r.action.title)) }
            output["pinned"] = true
        case .askAI:
            guard await host.attach(image, session: r.session) else { throw CaptureStop(.failed(r.action.title)) }
            output["attached"] = true
            output["sent"] = false
        default: break
        }
        return output
    }

    private func acquire(_ screen: CaptureScreen, _ host: any DesktopCaptureHost) async throws -> CaptureImage {
        try checkScreen(host)
        capturing = true
        defer { capturing = false }
        return try await host.captureScreen(screen)
    }

    private func metadata(_ ref: Ref<CaptureImage>) -> [String: JSONValue] {
        ["captureRef": .string(ref.id), "timestamp": .string(Args.iso(ref.date)),
         "dimensions": ["width": .number(Double(ref.value.width)), "height": .number(Double(ref.value.height))]]
    }

    private func colorAction(_ r: CaptureRequest, _ input: Input, _ host: any DesktopCaptureHost) async throws -> [String: JSONValue] {
        let a = r.arguments
        if r.action == .colors {
            let query = (a["query"]?.stringValue ?? "").lowercased().filter { !$0.isWhitespace }
            let entries = host.colors.filter { entry in
                query.isEmpty || ScreenColorFormat.allCases.contains {
                    entry.color.formatted($0).lowercased().filter { !$0.isWhitespace }.contains(query)
                }
            }.prefix(Args.int(a["limit"], default: 10, max: 30))
            return ["colors": .array(entries.map { colorRow($0, session: r.session) })]
        }
        let color: ScreenColor
        if case .color(let ref) = input {
            if r.action == .deleteColor {
                try host.delete(ref.value)
                guard !host.colors.contains(ref.value) else { throw CaptureStop(.failed(r.action.title)) }
                colors.removeAll { $0.value == ref.value }
                return ["deleted": true, "colorRef": .string(ref.id)]
            }
            color = ref.value.color
        } else {
            guard let picked = try await host.sample() else { throw CaptureStop(.cancelled) }
            try Task.checkCancellation()
            if let denied = r.denial ?? host.denial(r.action) { throw CaptureStop(denied) }
            color = picked
        }
        let format = a["format"]?.stringValue.flatMap(ScreenColorFormat.init(rawValue:)) ?? host.colorFormat
        let value = color.formatted(format)
        let copied = host.copy(value) && host.readCopiedText() == value
        var result: [String: JSONValue] = ["copied": .bool(copied), "color": .string(value), "format": .string(format.rawValue),
                                          "values": values(color)]
        guard copied else { result["status"] = "failed"; return result }
        if r.action == .pickColor {
            do { try host.record(color) }
            catch { result["status"] = "failed"; return result }
            if let entry = host.colors.first(where: { $0.color == color }) {
                result["colorRef"] = colorRow(entry, session: r.session)["colorRef"]
            }
        }
        return result
    }

    private func values(_ color: ScreenColor) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: ScreenColorFormat.allCases.map { ($0.rawValue, .string(color.formatted($0))) }))
    }

    private func colorRow(_ entry: CaptureColor, session: String) -> JSONValue {
        let ref = colors.first { $0.session == session && $0.value == entry } ?? Ref(session: session, date: now(), value: entry)
        if !colors.contains(where: { $0.id == ref.id }) {
            colors.append(ref)
            if colors.count > 400 { colors.removeFirst() }
            scheduleCleanup()
        }
        return ["colorRef": .string(ref.id), "timestamp": .string(Args.iso(entry.date)), "values": values(entry.color)]
    }
}
