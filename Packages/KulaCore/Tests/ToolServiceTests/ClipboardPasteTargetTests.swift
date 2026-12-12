import AppKit
import Testing
@testable import ToolService

@Suite(.serialized) @MainActor
struct ClipboardPasteTargetTests {
    @Test func selectionRangeUsesUTF16AndNeverLeaksSurroundingText() {
        let value = "前🍎中文\n后"
        #expect(ClipboardPasteTarget.selectedSubstring(in: value, range: NSRange(location: 1, length: 5)) == "🍎中文\n")
        for range in [NSRange(location: 1, length: 1), NSRange(location: 3, length: 0),
                      NSRange(location: 4, length: Int.max), NSRange(location: NSNotFound, length: 1)] {
            #expect(ClipboardPasteTarget.selectedSubstring(in: value, range: range) == nil)
        }
    }

    @Test func weChatCopyRequiresFreshTextAndRestoresRichClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("previous", forType: .string)
        let rtf = Data(#"{\rtf1\ansi previous}"#.utf8)
        board.setData(rtf, forType: .rtf)
        let text = await WeChatSelection.read(from: board, range: NSRange(location: 5, length: 4),
                                              valid: { true }, performCopy: {
            ClipboardAccess.copyText("你好🍎", to: board)
        })
        #expect(text == "你好🍎")
        #expect(board.string(forType: .string) == "previous")
        #expect(board.data(forType: .rtf) == rtf)
        #expect(ClipboardAccess.gate(from: board)?.restoredFromHistory == true)
        let stale = await WeChatSelection.read(from: board, range: nil, valid: { true }, performCopy: { true })
        #expect(stale == nil)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func weChatCopyPreservesNewerClipboardWritesAndHandlesEmptyRestores() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for _ in 0..<2 {
            let text = await WeChatSelection.read(from: board, range: nil, valid: { true }, performCopy: {
                ClipboardAccess.copyText("选中文本", to: board)
            })
            #expect(text == "选中文本")
            #expect(board.string(forType: .string) == nil)
        }
        let raced = await WeChatSelection.read(from: board, range: nil, valid: { true }, performCopy: {
            ClipboardAccess.copyText("选中文本", to: board)
            return ClipboardAccess.copyText("another copy", to: board)
        })
        #expect(raced == nil)
        #expect(board.string(forType: .string) == "another copy")
    }

    @Test func weChatCopyRejectsFocusChangesAndConcealedData() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var focused = true
        let changed = await WeChatSelection.read(from: board, range: nil, valid: { focused }, performCopy: {
            focused = false
            return ClipboardAccess.copyText("new copy", to: board)
        })
        #expect(changed == nil)
        #expect(board.string(forType: .string) == "new copy")
        let hidden = await WeChatSelection.read(from: board, range: nil, valid: { true }, performCopy: {
            ClipboardAccess.copyConcealed("hidden", to: board)
        })
        #expect(hidden == nil)
        let skipped = await WeChatSelection.read(from: board, range: nil, valid: { true }, performCopy: {
            Issue.record("must not overwrite concealed data")
            return true
        })
        #expect(skipped == nil)
        #expect(!ClipboardAccess.isCopyingSelection)
    }

    @Test func weChatPreviewInsertsRecheckedTextAndRestoresClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        for range in [nil, NSRange(location: 7, length: 4)] {
            var pasted: [String] = []
            let inserted = await WeChatSelection.replace("你好🍎", with: "你好，🍎！", on: board, range: range,
                valid: { true }, performCopy: { ClipboardAccess.copyText("你好🍎", to: board) }, performPaste: {
                    #expect(ClipboardAccess.gate(from: board)?.concealed == true)
                    pasted.append(board.string(forType: .string) ?? "")
                    return true
                })
            #expect(inserted)
            #expect(pasted == ["你好，🍎！"])
            #expect(board.string(forType: .string) == "previous")
        }
    }

    @Test func weChatPreviewRejectsDifferentSelectionOrFocusAndFailedPaste() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        for current in ["changed", "initial"] {
            let inserted = await WeChatSelection.replace("initial", with: "result", on: board, range: nil,
                valid: { ClipboardAccess.gate(from: board)?.concealed != true },
                performCopy: { ClipboardAccess.copyText(current, to: board) }, performPaste: {
                    Issue.record("must not paste after selection or focus changed")
                    return true
                })
            #expect(!inserted)
            #expect(board.string(forType: .string) == "previous")
        }
        let failed = await WeChatSelection.replace("initial", with: "result", on: board, range: nil,
            valid: { true }, performCopy: { ClipboardAccess.copyText("initial", to: board) },
            performPaste: { false })
        #expect(!failed)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func weChatPreviewDoesNotRestoreOverANewerCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let inserted = await WeChatSelection.replace("initial", with: "result", on: board, range: nil,
            valid: { true }, performCopy: { ClipboardAccess.copyText("initial", to: board) },
            performPaste: { ClipboardAccess.copyText("newer", to: board) })
        #expect(inserted)
        #expect(board.string(forType: .string) == "newer")
    }

    @Test func replacementRequiresOriginalTextAndRange() {
        let range = NSRange(location: 3, length: 2)
        let moved = NSRange(location: 7, length: 2)
        typealias Snapshot = ClipboardPasteTarget.Selection
        #expect(Snapshot.matches("🍎", range: range, current: "🍎", currentRange: range))
        #expect(!Snapshot.matches("🍎", range: range, current: "🍏", currentRange: range))
        #expect(!Snapshot.matches("🍎", range: range, current: "🍎", currentRange: moved))
        #expect(!Snapshot.matches("abc", range: nil, current: "abc", currentRange: nil))
        #expect(!Snapshot.matches("abc", range: range, current: "abc", currentRange: nil))
    }

    @Test func weChatTextSelectionDoesNotProveThereIsNoEditor() {
        // Observed in WeChat: AXButton, AXSelectedText not settable, readable AXSelectedTextRange.
        #expect(ClipboardPasteTarget.classify(role: kAXButtonRole, enabled: true,
            selectedTextSettable: false, hasSelectionRange: true) == .unknown)
    }

    @Test func missingAccessibilityIsUnknownRatherThanNoFocus() {
        #expect(ClipboardPasteTarget.classify(role: nil, enabled: nil,
            selectedTextSettable: false, hasSelectionRange: false) == .unknown)
    }

    @Test func ordinaryButtonsAndDisabledEditorsDoNotBecomePasteTargets() {
        #expect(ClipboardPasteTarget.classify(role: kAXButtonRole, enabled: true,
            selectedTextSettable: false, hasSelectionRange: false) == .nonInput)
        #expect(ClipboardPasteTarget.classify(role: kAXTextAreaRole, enabled: false,
            selectedTextSettable: true, hasSelectionRange: true) == .nonInput)
    }

    @Test func nativeAndChromiumTextInputsRemainRecognized() {
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole] {
            #expect(ClipboardPasteTarget.classify(role: role, enabled: true,
                selectedTextSettable: false, hasSelectionRange: false) == .input)
        }
    }
}
