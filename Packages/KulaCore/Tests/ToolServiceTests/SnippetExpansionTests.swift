import AppKit
import Testing
@testable import Contracts
@testable import ToolService

@Suite
@MainActor
struct SnippetExpansionTests {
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
