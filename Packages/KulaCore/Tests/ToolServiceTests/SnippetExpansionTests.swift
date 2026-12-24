import AppKit
import Testing
@testable import Contracts
@testable import ToolService

@Suite
@MainActor
struct SnippetExpansionTests {
    @Test func onlyTimeoutCanReenableTheTap() {
        #expect(!SnippetExpansionService.shouldReenableTap(after: .tapDisabledByUserInput))
        #expect(SnippetExpansionService.shouldReenableTap(after: .tapDisabledByTimeout))
        #expect(!SnippetExpansionService.shouldReenableTap(after: .keyDown))
    }

    @Test func localResponderCannotOverrideSecureOrMarkedText() {
        typealias Focus = SnippetExpansionService.FocusedElementState
        let responder = NSResponder()
        #expect(Focus(role: nil, subrole: nil, hasMarkedText: false, localResponder: responder).allowsInput)
        #expect(!Focus(role: nil, subrole: nil, hasMarkedText: true, localResponder: responder).allowsInput)
        #expect(!Focus(role: "AXTextField", subrole: "AXSecureTextField",
                       hasMarkedText: false, localResponder: responder).allowsInput)
        #expect(!Focus(role: "AXSecureTextField", subrole: nil,
                       hasMarkedText: false, localResponder: responder).allowsInput)
    }

    @Test func overlappingFocusChecksRequireEveryPrefixAndIgnoreStaleReplies() {
        typealias Focus = SnippetExpansionService.FocusedElementState
        let safe = Focus(role: "AXTextArea", subrole: nil, hasMarkedText: false)
        let candidates = [SnippetKeywordCandidate(id: "s", keyword: ";hi")]
        let prefixes: Set<String> = [";", ";h", ";hi"]
        var input = SnippetExpansionService.CandidateBuffer()
        func stage(_ start: Int) {
            for (offset, key) in [";", "h", "i"].enumerated() {
                let needed = input.stage(key, revision: start + offset, prefixes: prefixes, candidates: candidates)
                #expect(needed)
            }
        }

        let unrelated = input.stage("x", revision: 0, prefixes: prefixes, candidates: candidates)
        #expect(!unrelated)
        stage(1)
        #expect(input.resolve(revision: 3, focus: safe, current: 3) == nil)
        #expect(input.resolve(revision: 1, focus: safe, current: 3) == nil)
        #expect(input.resolve(revision: 2, focus: safe, current: 3)?.0.snippetID == "s")
        #expect(input.resolve(revision: 2, focus: safe, current: 3) == nil)

        for unsafe in [Focus(role: "AXTextField", subrole: "AXSecureTextField", hasMarkedText: false),
                       Focus(role: "AXTextArea", subrole: nil, hasMarkedText: true),
                       Focus(role: nil, subrole: nil, hasMarkedText: false)] {
            stage(4)
            #expect(input.resolve(revision: 6, focus: safe, current: 6) == nil)
            #expect(input.resolve(revision: 5, focus: unsafe, current: 6) == nil)
            #expect(!input.isPending(4))
            #expect(input.resolve(revision: 4, focus: safe, current: 6) == nil)
        }

        stage(7)
        for revision in 7...9 {
            #expect(input.resolve(revision: revision, focus: safe, current: 10) == nil)
        }
        stage(11)
        input.clear()
        #expect(input.resolve(revision: 13, focus: safe, current: 13) == nil)
    }

    @Test func unrelatedKeysSkipFocusIPCAndUnsafePrefixesNeverSurvive() {
        let candidates = [SnippetKeywordCandidate(id: "s", keyword: ";hi")]
        let prefixes: Set<String> = [";", ";h", ";hi"]
        typealias Focus = SnippetExpansionService.FocusedElementState
        let safe = Focus(role: "AXTextArea", subrole: nil, hasMarkedText: false)
        var buffer = SnippetKeywordBuffer()
        var probes = 0
        @discardableResult func type(_ text: String, _ focus: Focus) -> SnippetKeywordMatch? {
            buffer.handleCandidate(text, prefixes: prefixes, candidates: candidates) {
                probes += 1
                return focus.allowsInput
            }
        }
        for char in "ordinary unrelated text 中文" { type(String(char), safe) }
        #expect(probes == 0 && buffer.isEmpty)
        for unsafe in [Focus(role: "AXTextField", subrole: "AXSecureTextField", hasMarkedText: false),
                       Focus(role: "AXSecureTextField", subrole: nil, hasMarkedText: false),
                       Focus(role: "AXTextArea", subrole: nil, hasMarkedText: true),
                       Focus(role: nil, subrole: nil, hasMarkedText: false)] {
            type(";", safe)
            type("h", unsafe)
            #expect(buffer.isEmpty)
            #expect(type("i", safe) == nil)
            type(";h", safe)
            #expect(type("i", unsafe) == nil)
            #expect(buffer.isEmpty)
        }
        type(";", safe)
        let before = probes
        type("x", safe)
        #expect(probes == before)
        buffer.handleBackspace()
        type("h", safe)
        #expect(type("i", safe)?.snippetID == "s")
        #expect(buffer.isEmpty)
    }

    @Test
    func disabledExpanderNeverInstallsEventTap() {
        let service = SnippetExpansionService()
        let snippet = Snippet(id: "s1", name: "Sig", content: "Hello", keyword: ";hi", enabled: true)

        service.configure(enabled: false, snippets: [snippet], excludedBundleIDs: [])
        #expect(!service.isTapInstalled)

        // Even when enabled, zero keyword candidates must never install an event tap.
        let noKeyword = Snippet(id: "s2", name: "Plain", content: "No trigger", keyword: "", enabled: true)
        service.configure(enabled: true, snippets: [noKeyword], excludedBundleIDs: [])
        #expect(!service.isTapInstalled)

        service.stop()
        #expect(!service.isTapInstalled)
    }

    @Test func temporaryCopyLeavesConcealedAndOversizedItemsAlone() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(ClipboardAccess.copyConcealed("secret", to: board))
        let before = board.changeCount
        #expect(ClipboardAccess.snapshotForTemporaryCopy(from: board) == nil)
        #expect(board.changeCount == before)
        board.clearContents()
        #expect(board.setData(Data(count: 10 * 1024 * 1024 + 1), forType: .png))
        #expect(ClipboardAccess.snapshotForTemporaryCopy(from: board) == nil)
        #expect(ClipboardAccess.copyTransient("test", to: board))
        let saved = ClipboardAccess.capturePasteboardSnapshot(from: board)
        #expect(ClipboardAccess.restorePasteboardSnapshot(saved, to: board))
        #expect(board.types?.contains(.init("org.nspasteboard.TransientType")) == true)
        #expect(board.types?.contains(.init("org.nspasteboard.AutoGeneratedType")) == true)
    }

    @Test
    func transientCopyAndSnapshotRestoreAreIgnoredByClipboardGate() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        #expect(pasteboard.setString("original clipboard text", forType: .string))
        let snapshot = ClipboardAccess.capturePasteboardSnapshot(from: pasteboard)
        #expect(!snapshot.isEmpty)

        // Transient write is readable as string for Cmd+V, but marked concealed so ClipboardMonitor skips it.
        #expect(ClipboardAccess.copyTransient("expanded snippet", to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "expanded snippet")
        let transientGate = ClipboardAccess.gate(from: pasteboard)
        #expect(transientGate?.concealed == true)

        // Concealed clipboard must not leak into {clipboard} placeholder reads.
        #expect(ClipboardAccess.currentPlainText(from: pasteboard) == "")

        // Restoring snapshot puts original text back and marks restoredFromHistory so ClipboardMonitor skips it.
        #expect(ClipboardAccess.restorePasteboardSnapshot(snapshot, to: pasteboard))
        #expect(pasteboard.string(forType: .string) == "original clipboard text")
        let restoredGate = ClipboardAccess.gate(from: pasteboard)
        #expect(restoredGate?.restoredFromHistory == true)
        #expect(ClipboardAccess.currentPlainText(from: pasteboard) == "original clipboard text")
    }
}
