import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Contracts
import Foundation
import LocalStore
import Testing
import ToolService
import os
@testable import Adapters

@Suite("Batch C Desktop Capture")
@MainActor struct BatchCDesktopCaptureTests {
    private final class Host: DesktopCaptureHost {
        var screenAuthorized = true
        var screenBusy = false
        var currentDisplay: UInt32? = 42
        var externalPID: Int32? = 71
        var window = CaptureWindow(id: 17, pid: 71, launched: Date(), title: "Document", application: "Example")
        var clipboardRevision = 3
        var bitmap: CaptureImage?
        var samples: [CaptureScreen] = []
        var cancelled = false
        var pins = 0
        var attached = [String]()
        var clipboardReads = 0
        var historyReads = 0
        var recognized: String? = "ORDER-100"
        var colorFormat: ScreenColorFormat = .rgba
        var colors = [CaptureColor]()
        var picked: ScreenColor? = ScreenColor(red: 255, green: 0, blue: 0, alpha: 128)
        var pasteboard: String?
        var readbackMismatch = false
        var confirmations = [ConfirmationRequest]()
        var decision = ConfirmationDecision.approved
        var duringApproval: (() -> Void)?
        var disabled: CaptureAction?
        let image: CaptureImage

        init() throws {
            let context = try #require(CGContext(data: nil, width: 12, height: 7, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 7))
            let bitmap = try #require(context.makeImage())
            let bytes = NSMutableData()
            let output = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(output, bitmap, nil)
            let encoded = CGImageDestinationFinalize(output)
            try #require(encoded)
            image = CaptureImage(data: bytes as Data, width: bitmap.width, height: bitmap.height)
        }

        func denial(_ action: CaptureAction) -> OpenRouteOutcome? {
            disabled == action ? .commandDisabled(action.rawValue, settingsTab: action.feature.settingsTab) : nil
        }
        func windows() -> [CaptureWindow] { [window] }
        func captureScreen(_ target: CaptureScreen) throws -> CaptureImage {
            samples.append(target)
            if cancelled { throw CaptureStop(.cancelled) }
            return image
        }
        func clipboardImage(revision: Int) -> CaptureImage? { clipboardReads += 1; return bitmap }
        func historyImage(itemRef: String) -> CaptureImage? { historyReads += 1; return itemRef == "image" ? image : nil }
        func recognize(_ image: CaptureImage) -> String? { image.data == self.image.data ? recognized : nil }
        func pin(_ image: CaptureImage) -> Bool { pins += 1; return true }
        func attach(_ image: CaptureImage, session: String) -> Bool { attached.append(session); return true }
        func sample() -> ScreenColor? { picked }
        func copy(_ text: String) -> Bool { pasteboard = text; return true }
        func readCopiedText() -> String? { readbackMismatch ? "changed" : pasteboard }
        func record(_ color: ScreenColor) { colors.insert(CaptureColor(color, date: Date()), at: 0) }
        func delete(_ entry: CaptureColor) { colors.removeAll { $0 == entry } }
        func approve(_ request: ConfirmationRequest) -> ConfirmationDecision {
            confirmations.append(request)
            duringApproval?()
            return decision
        }
    }

    @MainActor private final class Fixture {
        let host: Host
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: LocalStore
        let service: ToolService
        let bridge: DesktopCaptureBridge
        let time = OSAllocatedUnfairLock(initialState: Date())
        let policy: OSAllocatedUnfairLock<PolicySnapshot>
        let agent = CallerOrigin.agent(sessionID: "chat")
        let mcp = CallerOrigin.mcp(instanceID: "external")

        init(withWindowTargets: Bool = false) async throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = try LocalStore(inMemoryWithRoot: root)
            let host = try Host()
            self.host = host
            bridge = DesktopCaptureBridge(now: { [time] in time.withLock { $0 } }, host: { host })
            let instance = MCPInstance(id: "external", name: "External", enabled: true, readOnly: false,
                                       sources: Array(DataSourceID.allCases))
            let p = OSAllocatedUnfairLock(initialState: PolicySnapshot(enabledSources: Set(DataSourceID.allCases),
                mcpInstances: [instance.id: instance], approvalMode: .fullAccess))
            policy = p
            service = ToolService(store: store, policy: { p.withLock { $0 } }, presenter: { await host.approve($0) })
            let owner = DesktopProcess(name: "Example", bundleID: "test.example", pid: 71, launchTime: host.window.launched,
                                       path: "", hidden: false, active: true)
            let runtime = DesktopRuntime(trusted: { true }, running: { [owner] }, windows: {
                [DesktopWindow(entry: .init(id: "row", title: "Document", application: owner.name,
                    applicationPath: "", processIdentifier: owner.pid), owner: owner, snapshot: nil)]
            }, windowAction: { _, _, _, _ in true })
            let targets = withWindowTargets ? DesktopTargets(runtime: runtime) : nil
            let config = AskyBuiltinToolsConfig(store: store, desktopBridges: DesktopBridges(target: targets, capture: bridge))
            for adapter in config.adapters() { await service.register(adapter) }
        }

        func close() { try? FileManager.default.removeItem(at: root) }

        func call(_ a: JSONValue, origin: CallerOrigin? = nil, name: String = "asky_capture",
                  requestID: String = UUID().uuidString) async -> ExecutionResult {
            await service.submit(.init(requestID: requestID, tool: name, arguments: a, origin: origin ?? agent, intent: .explicitRequest))
        }
    }

    @Test func discoveryAndExternalBoundary() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let defs = await f.service.definitions(for: f.agent)
        #expect(defs.contains { $0.name == "asky_capture" && !$0.externallyExposable })
        for origin in [f.mcp, .launcher] {
            let names = await f.service.definitions(for: origin).map(\.name)
            #expect(!names.contains("asky_capture"))
            let denied = await f.call(["action": "area"], origin: origin)
            #expect(denied.error?.code == .notExposed)
        }
        for url in ["asky://command/screenshotArea", "asky://color-picker", "asky://command/colorHistory"] {
            let denied = await f.call(["url": .string(url)], origin: f.mcp, name: "asky_open")
            #expect(denied.error?.code == .notExposed)
        }
        let q: JSONValue = ["query": "capture", "scopes": ["capabilities"]]
        let discover = await f.call(q, name: "asky_search")
        let all = discover.output?["results"]?.arrayValue?.first?["actions"]?.arrayValue
        #expect(all?.count == 12)
        f.policy.withLock { $0.disabledFeatures = [.screenshot] }
        let colors = await f.call(q, name: "asky_search")
        #expect(colors.output?["results"]?.arrayValue?.first?["actions"]?.arrayValue?.count == 4)
        let sub = await f.call(["action": "ocr", "source": "clipboard"], requestID: "x:sub1")
        #expect(sub.status == .rejected)
        #expect(f.host.confirmations.isEmpty && f.host.clipboardReads == 0)
    }

    @Test func disabledDeniedBusyCancelledAndNoRealScreen() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.policy.withLock { $0.disabledFeatures = [.screenshot, .colorPicker] }
        for action in CaptureAction.allCases {
            var args: [String: JSONValue] = ["action": .string(action.rawValue)]
            if action == .copyColor || action == .deleteColor { args["colorRef"] = "old" }
            let result = await f.call(.object(args))
            #expect(result.output?["status"] == "featureDisabled")
            #expect(result.output?["canEnableInChat"] == true)
        }
        f.policy.withLock { $0.disabledFeatures = [] }
        f.host.screenAuthorized = false
        let denied = await f.call(["action": "window"])
        #expect(denied.output?["permission"] == "screenRecording")
        #expect(denied.output?["settingsURL"] == "asky://settings/permissions")
        #expect(denied.output?["status"] == "permissionDenied")
        f.host.screenAuthorized = true
        f.host.screenBusy = true
        let busy = await f.call(["action": "area"])
        #expect(busy.output?["status"] == "busy")
        #expect(f.host.confirmations.isEmpty)
        f.host.screenBusy = false
        f.host.cancelled = true
        let cancelled = await f.call(["action": "scroll"])
        #expect(cancelled.status == .cancelled)
        #expect(cancelled.output?["status"] == "cancelled")
        let missing = await f.call(["action": "recent"])
        #expect(missing.output?["status"] == "notFound")
    }

    @Test func authorizedCapturesAndSessionExpiry() async throws {
        let f = try await Fixture()
        defer { f.close() }
        for action in ["area", "window", "fullScreen", "scroll"] {
            let captured = await f.call(["action": .string(action)])
            #expect(captured.status == .completed)
            #expect(captured.output?["dimensions"] == ["width": 12, "height": 7])
            #expect(captured.output?["timestamp"] != nil)
        }
        #expect(f.host.samples == [.area, .window(f.host.window), .fullScreen(42), .scroll])
        let recent = await f.call(["action": "recent"])
        let ref = try #require(recent.output?["captureRef"])
        let ocr: JSONValue = ["action": "ocr", "captureRef": ref]
        f.host.screenAuthorized = false
        let cross = await f.call(ocr, origin: .agent(sessionID: "other"))
        #expect(cross.output?["status"] == "notFound")
        let text = await f.call(ocr)
        #expect(text.output?["text"] == "ORDER-100")
        #expect(text.output?["empty"] == false)
        let saved = ExecutionStore(f.store).record(requestID: text.requestID)
        #expect(saved?.result?.output == nil && saved?.result?.readback == nil)
        let ask = await f.call(["action": "askAI", "captureRef": ref])
        #expect(ask.output?["attached"] == true && ask.output?["sent"] == false)
        #expect(f.host.attached == ["chat"])
        let pin = await f.call(["action": "pin", "captureRef": ref])
        #expect(pin.output?["pinned"] == true && f.host.clipboardReads == 0)
        f.time.withLock { $0.addTimeInterval(301) }
        let expired = await f.call(ocr)
        #expect(expired.output?["status"] == "notFound")
        #expect(f.host.confirmations.allSatisfy { $0.requiresFreshApproval })
    }

    @Test func clipboardPriorityHistoryEmptyAndFailedOCR() async throws {
        let f = try await Fixture()
        defer { f.close() }
        f.host.screenAuthorized = false
        f.host.bitmap = f.host.image
        f.policy.withLock { _ = $0.enabledSources.remove(.clipboard) }
        for a: JSONValue in [["action": "pin"], ["action": "ocr", "source": "clipboard"],
                             ["action": "ocr", "source": "history", "itemRef": "image"]] {
            let denied = await f.call(a)
            #expect(denied.output?["status"] == "sourceDisabled")
        }
        #expect(f.host.clipboardReads == 0 && f.host.historyReads == 0 && f.host.confirmations.isEmpty)
        f.policy.withLock { _ = $0.enabledSources.insert(.clipboard) }
        let pinned = await f.call(["action": "pin"])
        #expect(pinned.output?["pinned"] == true && f.host.samples.isEmpty)
        f.host.recognized = " \n"
        let empty = await f.call(["action": "ocr", "source": "clipboard"])
        #expect(empty.output?["empty"] == true && empty.output?["text"] == "")
        f.host.recognized = nil
        let failed = await f.call(["action": "ocr", "source": "history", "itemRef": "image"])
        #expect(failed.status == .failed && failed.output?["status"] == "failed")
        #expect(failed.output?["empty"] == nil && f.host.historyReads == 1)
        f.host.screenAuthorized = true
        f.host.bitmap = nil
        let fallback = await f.call(["action": "pin"])
        #expect(fallback.output?["captureRef"] != nil && f.host.samples == [.area])
    }

    @Test func freshApprovalBindsTargetAndRechecksGrants() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let host = f.host
        host.decision = .rejected
        let rejected = await f.call(["action": "area"])
        #expect(rejected.error?.code == .userRejected && host.samples.isEmpty)
        host.decision = .approved
        host.duringApproval = { [weak host] in host?.clipboardRevision += 1 }
        let changed = await f.call(["action": "ocr", "source": "clipboard"])
        #expect(changed.output?["status"] == "notFound" && host.clipboardReads == 0)
        host.duringApproval = { [weak host] in host?.screenAuthorized = false }
        let denied = await f.call(["action": "fullScreen"])
        #expect(denied.output?["status"] == "permissionDenied" && host.samples.isEmpty)
        host.duringApproval = { [policy = f.policy] in policy.withLock { _ = $0.enabledSources.remove(.clipboard) } }
        let revoked = await f.call(["action": "ocr", "source": "history", "itemRef": "image"])
        #expect(revoked.output?["status"] == "sourceDisabled" && host.historyReads == 0)
        #expect(host.confirmations.count == 4 && host.confirmations.allSatisfy { $0.requiresFreshApproval })
    }

    @Test func pickerFormattingReadbackAndFreshDeletion() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let h = f.host
        let selected = await f.call(["action": "pickColor"])
        #expect(h.pasteboard == "rgba(255, 0, 0, 0.502)")
        let ref = try #require(selected.output?["colorRef"])
        let values = try #require(selected.output?["values"]?.objectValue)
        #expect(values.count == 5 && values["HEX"] == "#FF0000" && values["HSL"] == "hsl(0, 100%, 50%)")
        let rows = await f.call(["action": "colors", "query": " RGB(255, 0 ", "limit": 1])
        #expect(rows.output?["colors"]?.arrayValue?.first?["colorRef"] == ref)
        for format in ScreenColorFormat.allCases {
            let copy = await f.call(["action": "copyColor", "colorRef": ref, "format": .string(format.rawValue)])
            #expect(copy.output?["copied"] == true && h.pasteboard == values[format.rawValue]?.stringValue)
        }
        h.readbackMismatch = true
        let mismatch = await f.call(["action": "copyColor", "colorRef": ref])
        #expect(mismatch.status == .failed && mismatch.output?["copied"] == false)
        h.picked = nil
        let cancelled = await f.call(["action": "pickColor"])
        #expect(cancelled.status == .cancelled)
        let remove: JSONValue = ["action": "deleteColor", "colorRef": ref]
        h.decision = .rejected
        let denied = await f.call(remove)
        #expect(denied.status == .rejected && h.colors.count == 1)
        h.decision = .approved
        let removed = await f.call(remove)
        #expect(removed.output?["deleted"] == true && h.colors.isEmpty)
        #expect(h.confirmations.count == 2 && h.confirmations.allSatisfy { $0.requiresFreshApproval })
    }

    @Test func windowRefChecksPickerSourceAndWindowIdentity() async throws {
        let f = try await Fixture(withWindowTargets: true)
        defer { f.close() }
        for name in ["asky_files", "asky_apps", "asky_windows", "asky_capture"] {
            let found = await f.call(["query": .string(name), "scopes": ["capabilities"]], name: "asky_search")
            #expect(found.output?["results"]?.arrayValue?.first?["tool"] == .string(name))
        }
        let list = await f.call([:], name: "window_list")
        let ref = try #require(list.output?["windows"]?.arrayValue?.first?["windowRef"])
        let focus = await f.call(["action": "focus", "windowRef": ref], name: "asky_windows")
        #expect(focus.status == .completed)
        let args: JSONValue = ["action": "window", "windowRef": ref]
        let ok = await f.call(args)
        #expect(ok.status == .completed)
        f.host.screenAuthorized = false
        let blocked = await f.call(["action": "list"], name: "asky_windows")
        let unbound = try #require(blocked.output?["windows"]?.arrayValue?.first?["windowRef"])
        f.host.screenAuthorized = true
        let refused = await f.call(["action": "window", "windowRef": unbound])
        #expect(refused.output?["status"] == "notFound")
        let cross = await f.call(args, origin: .agent(sessionID: "another"))
        #expect(cross.output?["status"] == "notFound")
        f.host.window = CaptureWindow(id: 17, pid: 71, launched: .distantPast, title: "Document", application: "Example")
        let stale = await f.call(args)
        #expect(stale.output?["status"] == "notFound" && f.host.samples.count == 1)
        f.policy.withLock { _ = $0.enabledSources.remove(.windowManagement) }
        let denied = await f.call(args)
        #expect(denied.output?["status"] == "sourceDisabled")
        let suggested = await f.service.submit(.init(tool: "asky_capture", arguments: ["action": "pickColor"],
                                                     origin: f.agent, intent: .aiSuggested))
        #expect(suggested.status == .suggestion && f.host.pasteboard == nil)
    }

    @Test func strictArgumentValidation() async throws {
        let f = try await Fixture()
        defer { f.close() }
        for args: JSONValue in [["action": "area", "session": "injected"], ["action": "window", "pid": 1],
                                ["action": "ocr", "source": "history"], ["action": "pin", "source": "recent", "captureRef": "a"],
                                ["action": "deleteColor"], ["action": "copyColor", "colorRef": "x", "format": "bad"],
                                ["action": "colors", "limit": 1.5], ["action": "unknown"]] {
            let result = await f.call(args)
            #expect(result.error?.code == .invalidArguments)
        }
        #expect(f.host.confirmations.isEmpty)
    }
}
