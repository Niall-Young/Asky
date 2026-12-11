import AppKit
import Testing
@testable import Contracts
@testable import ToolService

@Suite
@MainActor
struct SnippetExpansionTests {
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
