import AppKit
import CoreText
import Testing
@testable import TextRecognition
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

    @Test func webSelectionResolvesMarkersOnlyOnFocusOrItsWebArea() {
        let focus = AXUIElementCreateApplication(getpid())
        let web = AXUIElementCreateApplication(getppid())
        let markers = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [2], 1)
        for owner in [focus, web] {
            let text = ClipboardPasteTarget.webSelection(in: focus, read: { node, name in
                switch name {
                case kAXRoleAttribute: return (CFEqual(node, focus) ? "AXTextArea" : "AXWebArea") as CFString
                case kAXParentAttribute: return web
                case kAXSelectedTextMarkerRangeAttribute: return CFEqual(node, owner) ? markers : nil
                default: return nil
                }
            }, resolve: { name, node, argument in
                #expect(name == kAXStringForTextMarkerRangeParameterizedAttribute)
                #expect(CFEqual(node, owner))
                #expect(CFEqual(argument, markers))
                return "多行🍎\n选区" as CFString
            })
            #expect(text.text == "多行🍎\n选区")
        }
    }

    @Test func malformedWebMarkersNeverReadSurroundingTextOrCrossWebAreas() {
        let focus = AXUIElementCreateApplication(getpid())
        let text = ClipboardPasteTarget.webSelection(in: focus, read: { _, name in
            switch name {
            case kAXRoleAttribute: return "AXWebArea" as CFString
            case kAXSelectedTextMarkerRangeAttribute: return "invalid" as CFString
            default: Issue.record("unexpected attribute: \(name)"); return nil
            }
        }, resolve: { _, _, _ in
            Issue.record("must not resolve a non-marker value")
            return nil
        })
        #expect(text.text == nil)
        #expect(text.inWebArea)
    }

    @Test func feishuWebChildCanUseParentSelectionOrCopyEvenWithCaret() {
        let focus = AXUIElementCreateApplication(getpid())
        let web = AXUIElementCreateApplication(getppid())
        for selected in ["第一行🍎\n第二行", "  "] {
            let result = ClipboardPasteTarget.webSelection(in: focus, read: { node, name in
                switch name {
                case kAXRoleAttribute: return (CFEqual(node, focus) ? "AXTextArea" : "AXWebArea") as CFString
                case kAXParentAttribute: return web
                case kAXSelectedTextAttribute:
                    #expect(CFEqual(node, web))
                    return selected as CFString
                default: return nil
                }
            })
            #expect(result.inWebArea)
            #expect(result.text == (selected == "  " ? nil : selected))
        }
    }

    @Test func captureWaitsForPanelReleaseAndStopsOnWindowChange() async throws {
        var checks = 0
        try await ClipboardPasteTarget.waitForSelectionFocus(valid: { true }, panelHasFocus: {
            checks += 1
            return checks == 1
        })
        #expect(checks == 2)
        do {
            try await ClipboardPasteTarget.waitForSelectionFocus(valid: { false }, panelHasFocus: { false })
            Issue.record("must not read from a different window")
        } catch ClipboardPasteTarget.SelectionError.unavailable {}
    }

    @Test func missingOrUnresponsiveMenuFallsBackWithoutLosingClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for accepted in [false, true] {
            ClipboardAccess.copyText("before", to: board)
            let text = await SelectionCopyTarget.read(from: board, range: nil, valid: { true },
                performCopy: { accepted }, fallbackCopy: { ClipboardAccess.copyText("选区🍎", to: board) })
            #expect(text == "选区🍎")
            #expect(board.string(forType: .string) == "before")
        }
    }

    @Test func copyFallbackRequiresUnchangedClipboardAndOriginalFocus() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for changeFocus in [true, false] {
            var valid = true
            ClipboardAccess.copyText("before", to: board)
            let text = await SelectionCopyTarget.read(from: board, range: nil, valid: { valid }, performCopy: {
                if changeFocus { valid = false }
                else {
                    ClipboardAccess.copyText("first", to: board)
                    ClipboardAccess.copyText("newer", to: board)
                }
                return false
            }, fallbackCopy: {
                Issue.record("must not retry after losing focus or another clipboard write")
                return false
            })
            #expect(text == nil)
            #expect(board.string(forType: .string) == (changeFocus ? "before" : "newer"))
        }
    }

    @Test func webAreaCanCopyDespiteEmptyNumericRangeButNativeCaretCannot() {
        let caret = NSRange(location: 0, length: 0)
        #expect(SelectionCopyTarget.allowsCopy(role: "AXWebArea", range: caret))
        #expect(SelectionCopyTarget.allowsCopy(role: kAXTextAreaRole, range: caret, inWebArea: true))
        for id in ["com.bytedance.macos.feishu", "com.tencent.xinWeChat"] {
            #expect(SelectionCopyTarget.allowsCopy(role: kAXTextAreaRole, range: caret, bundleID: id))
        }
        #expect(SelectionCopyTarget.allowsCopy(role: "AXGroup", range: nil))
        #expect(!SelectionCopyTarget.allowsCopy(role: kAXTextAreaRole, range: caret))
        #expect(!SelectionCopyTarget.allowsCopy(role: kAXTextFieldRole, range: caret))
    }

    @Test func delayedCopyFromCustomEditorPreservesMultilineSelectionAndOriginalClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        let selection = "第一段🍎\n第二段"
        let text = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: {
            board.clearContents()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                #expect(ClipboardAccess.isCopyingSelection)
                board.setString(selection, forType: .string)
            }
            return true
        })
        #expect(text == selection)
        #expect(board.string(forType: .string) == "previous")
        #expect(!ClipboardAccess.isCopyingSelection)
    }

    @Test func selectionCopyRequiresFreshTextAndRestoresRichClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("previous", forType: .string)
        let rtf = Data(#"{\rtf1\ansi previous}"#.utf8)
        board.setData(rtf, forType: .rtf)
        let text = await SelectionCopyTarget.read(from: board, range: NSRange(location: 5, length: 4),
                                              valid: { true }, performCopy: {
            ClipboardAccess.copyText("你好🍎", to: board)
        })
        #expect(text == "你好🍎")
        #expect(board.string(forType: .string) == "previous")
        #expect(board.data(forType: .rtf) == rtf)
        #expect(ClipboardAccess.gate(from: board)?.restoredFromHistory == true)
        let stale = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: { true })
        #expect(stale == nil)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func selectionCopyPreservesNewerClipboardWritesAndHandlesEmptyRestores() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for _ in 0..<2 {
            let text = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: {
                ClipboardAccess.copyText("选中文本", to: board)
            })
            #expect(text == "选中文本")
            #expect(board.string(forType: .string) == nil)
        }
        let raced = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: {
            ClipboardAccess.copyText("选中文本", to: board)
            return ClipboardAccess.copyText("another copy", to: board)
        })
        #expect(raced == nil)
        #expect(board.string(forType: .string) == "another copy")
    }

    @Test func selectionCopyRejectsFocusChangesAndConcealedData() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var focused = true
        let changed = await SelectionCopyTarget.read(from: board, range: nil, valid: { focused }, performCopy: {
            focused = false
            return ClipboardAccess.copyText("new copy", to: board)
        })
        #expect(changed == nil)
        #expect(board.string(forType: .string) == "new copy")
        let hidden = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: {
            ClipboardAccess.copyConcealed("hidden", to: board)
        })
        #expect(hidden == nil)
        let skipped = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: {
            Issue.record("must not overwrite concealed data")
            return true
        })
        #expect(skipped == nil)
        #expect(!ClipboardAccess.isCopyingSelection)
    }

    @Test func chatReplacementIsScopedAndRechecksEvenWhenFeishuReportsACaret() async {
        #expect(SelectionCopyTarget.supportsMenuReplacement("com.bytedance.macos.feishu"))
        #expect(SelectionCopyTarget.supportsMenuReplacement("com.tencent.xinWeChat"))
        #expect(!SelectionCopyTarget.supportsMenuReplacement("com.apple.TextEdit"))
        #expect(!SelectionCopyTarget.supportsMenuReplacement(nil))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        for text in ["原文", "已改变"] {
            var writes = 0
            let inserted = await SelectionCopyTarget.replace("原文", with: "改写", on: board,
                range: NSRange(location: 0, length: 0), valid: { true },
                performCopy: { ClipboardAccess.copyText(text, to: board) }, performPaste: {
                    writes += 1
                    return board.string(forType: .string) == "改写"
                })
            #expect(inserted == (text == "原文"))
            #expect(writes == (text == "原文" ? 1 : 0))
            #expect(board.string(forType: .string) == "previous")
        }
    }

    @Test func weChatPreviewInsertsRecheckedTextAndRestoresClipboard() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        for range in [nil, NSRange(location: 7, length: 4)] {
            var pasted: [String] = []
            let inserted = await SelectionCopyTarget.replace("你好🍎", with: "你好，🍎！", on: board, range: range,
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

    @Test func weChatInsertRechecksUsingCopyFallbackAndNeverPostsTwice() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        for delayedSuccess in [true, false] {
            var pastes = 0
            var checks = 0
            let inserted = await SelectionCopyTarget.replace("original", with: "updated", on: board,
                range: NSRange(location: 3, length: 8), valid: { true }, performCopy: { false },
                fallbackCopy: { ClipboardAccess.copyText("original", to: board) }, performPaste: {
                    pastes += 1
                    return true
                }, didReplace: {
                    checks += 1
                    #expect(board.string(forType: .string) == "updated")
                    return delayedSuccess && checks >= 2
                })
            #expect(inserted == delayedSuccess)
            #expect(pastes == 1)
            #expect(board.string(forType: .string) == "previous")
        }
    }

    @Test func weChatPreviewRejectsDifferentSelectionOrFocusAndFailedPaste() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        for current in ["changed", "initial"] {
            let inserted = await SelectionCopyTarget.replace("initial", with: "result", on: board, range: nil,
                valid: { ClipboardAccess.gate(from: board)?.concealed != true },
                performCopy: { ClipboardAccess.copyText(current, to: board) }, performPaste: {
                    Issue.record("must not paste after selection or focus changed")
                    return true
                })
            #expect(!inserted)
            #expect(board.string(forType: .string) == "previous")
        }
        let failed = await SelectionCopyTarget.replace("initial", with: "result", on: board, range: nil,
            valid: { true }, performCopy: { ClipboardAccess.copyText("initial", to: board) },
            performPaste: { false })
        #expect(!failed)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func weChatPreviewDoesNotRestoreOverANewerCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let inserted = await SelectionCopyTarget.replace("initial", with: "result", on: board, range: nil,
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
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"] {
            #expect(ClipboardPasteTarget.classify(role: role, enabled: true,
                selectedTextSettable: false, hasSelectionRange: false) == .input)
        }
        #expect(ClipboardPasteTarget.classify(role: "AXGroup", enabled: true,
            selectedTextSettable: false, hasSelectionRange: false, hasEditableAncestor: true) == .input)
    }

    @Test func webCanvasTerminalAndFinderContainersRemainPasteableWithoutSelectionRange() {
        for role in ["AXWebArea", "AXGroup", kAXWindowRole, "AXOutline", "AXList", "AXBrowser", "AXCanvas", "AXLayoutArea"] {
            #expect(ClipboardPasteTarget.classify(role: role, enabled: true,
                selectedTextSettable: false, hasSelectionRange: false) == .unknown)
        }
    }

    @Test @MainActor func pasteTargetStaysActionableSoPrepareCanPromptAccessibility() throws {
        let liveApp = try #require(NSWorkspace.shared.runningApplications.first { !$0.isTerminated && $0.processIdentifier > 0 })
        let unknownTarget = ClipboardPasteTarget(application: liveApp, focusState: .unknown)
        let inputTarget = ClipboardPasteTarget(application: liveApp, focusState: .input)
        let nonInputTarget = ClipboardPasteTarget(application: liveApp, focusState: .nonInput)
        #expect(unknownTarget.canPaste)
        #expect(inputTarget.canPaste)
        #expect(!nonInputTarget.canPaste)
        #expect(!ClipboardPasteTarget.unavailable.canPaste)
    }

    @Test func destinationUsesCapturedApplicationOnlyForPasteableTargets() throws {
        let app = try #require(NSWorkspace.shared.runningApplications.first {
            !$0.isTerminated && $0.activationPolicy == .regular && $0.localizedName?.isEmpty == false
        })
        for state in [ClipboardPasteTarget.FocusState.input, .unknown] {
            let target = ClipboardPasteTarget(application: app, focusState: state)
            let destination = try #require(target.destination)
            #expect(destination.name == app.localizedName)
            #expect(target.destinationName == app.localizedName)
            #expect((destination.icon != nil) == (app.icon != nil))
        }
        #expect(ClipboardPasteTarget(application: app, focusState: .nonInput).destination == nil)
        #expect(ClipboardPasteTarget.unavailable.destination == nil)
    }

    @Test func deepWebAreaSelectionReachesBeyondEightLevels() {
        // Real-world DOM trees (e.g. X.com composer/search) nest focused AXGroup nodes ~40 levels below AXWebArea.
        let chain = (0..<42).map { AXUIElementCreateApplication(pid_t(10_000 + $0)) }
        let focus = chain.first!
        let web = chain.last!
        let markers = AXTextMarkerRangeCreateWithBytes(nil, [3], 1, [9], 1)
        var parents: [Int: AXUIElement] = [:]
        for index in 0..<(chain.count - 1) {
            parents[index] = chain[index + 1]
        }
        let result = ClipboardPasteTarget.webSelection(in: focus, read: { node, name in
            guard let index = chain.firstIndex(where: { CFEqual($0, node) }) else { return nil }
            switch name {
            case kAXRoleAttribute:
                return (index == chain.count - 1 ? "AXWebArea" : "AXGroup") as CFString
            case kAXParentAttribute:
                return parents[index]
            case kAXSelectedTextMarkerRangeAttribute:
                return index == chain.count - 1 ? markers : nil
            default:
                return nil
            }
        }, resolve: { name, node, argument in
            #expect(name == kAXStringForTextMarkerRangeParameterizedAttribute)
            #expect(CFEqual(node, web))
            #expect(CFEqual(argument, markers))
            return "X 深度选区" as CFString
        })
        #expect(result.inWebArea)
        #expect(result.text == "X 深度选区")
        #expect(result.webArea.map { CFEqual($0, web) } == true)
    }

    @Test func directReplacementVerificationDetectsChromiumNoOpAndAcceptsRealEdit() {
        let range = NSRange(location: 0, length: 8)
        // Chromium's AXPlatformNodeCocoa returns .success on setAccessibilitySelectedText: without mutating value or range.
        #expect(!ClipboardPasteTarget.didApplyDirectReplacement(
            original: "GPT 模很不错",
            replacement: "GPT 模型真不错",
            previousRange: range,
            previousValue: "GPT 模很不错",
            readValue: { "GPT 模很不错" },
            readRange: { range },
            readSelected: { _ in "GPT 模很不错" }
        ))
        // Native AppKit mutates value and collapses selection to caret immediately.
        #expect(ClipboardPasteTarget.didApplyDirectReplacement(
            original: "GPT 模很不错",
            replacement: "GPT 模型真不错",
            previousRange: range,
            previousValue: "GPT 模很不错",
            readValue: { "GPT 模型真不错" },
            readRange: { NSRange(location: 9, length: 0) },
            readSelected: { _ in nil }
        ))
        // Controls that omit AXValue still prove replacement via changed range or selected text.
        #expect(ClipboardPasteTarget.didApplyDirectReplacement(
            original: "old",
            replacement: "new",
            previousRange: NSRange(location: 2, length: 3),
            previousValue: nil,
            readValue: { nil },
            readRange: { NSRange(location: 5, length: 0) },
            readSelected: { _ in nil }
        ))
    }

    @Test func replaceabilityCoversFigmaChromeWebAndNativeWhileKeepingReadOnlyPagesCopyOnly() {
        // Figma canvas text editing: AXGroup with enabled Edit > Cut/Paste menu items.
        #expect(ClipboardPasteTarget.canReplaceSelection(
            role: "AXGroup", enabled: true, selectedTextSettable: false,
            valueSettable: false, hasEditableAncestor: false, inWebArea: true, menuEditState: .enabled))
        // Chrome X.com [contenteditable] composer: AXGroup with AXEditableAncestor.
        #expect(ClipboardPasteTarget.canReplaceSelection(
            role: "AXGroup", enabled: true, selectedTextSettable: false,
            valueSettable: false, hasEditableAncestor: true, inWebArea: true, menuEditState: .disabled))
        // Chrome search <input> / Omnibox: AXTextField with valueSettable / selectedTextSettable.
        #expect(ClipboardPasteTarget.canReplaceSelection(
            role: kAXTextFieldRole, enabled: true, selectedTextSettable: true,
            valueSettable: true, menuEditState: .enabled))
        // Chat apps with stale closed menus (WeChat, Feishu, Lark).
        for bundleID in ["com.tencent.xinWeChat", "com.bytedance.macos.feishu", "com.electron.lark"] {
            #expect(ClipboardPasteTarget.canReplaceSelection(
                role: "AXGroup", enabled: nil, selectedTextSettable: false,
                menuEditState: .disabled, bundleID: bundleID))
        }
        // Read-only web article / tweet in Chrome: Copy-only, no Replace button.
        #expect(!ClipboardPasteTarget.canReplaceSelection(
            role: "AXWebArea", enabled: true, selectedTextSettable: false,
            valueSettable: false, hasEditableAncestor: false, inWebArea: true, menuEditState: .disabled))
        #expect(!ClipboardPasteTarget.canReplaceSelection(
            role: "AXStaticText", enabled: true, selectedTextSettable: false,
            valueSettable: false, hasEditableAncestor: false, inWebArea: true, menuEditState: .disabled))
        // Read-only native document viewer and disabled input.
        #expect(!ClipboardPasteTarget.canReplaceSelection(
            role: kAXTextAreaRole, enabled: true, selectedTextSettable: false,
            valueSettable: false, inWebArea: false, menuEditState: .disabled))
        #expect(!ClipboardPasteTarget.canReplaceSelection(
            role: kAXTextFieldRole, enabled: false, selectedTextSettable: true))
    }

    @Test func allowsCopySupportsCanvasGroupZeroRangeAndLarkWhileBlockingNativeCaret() {
        let caret = NSRange(location: 0, length: 0)
        #expect(SelectionCopyTarget.allowsCopy(role: "AXGroup", range: caret))
        #expect(SelectionCopyTarget.allowsCopy(role: nil, range: caret))
        #expect(SelectionCopyTarget.allowsCopy(role: kAXTextAreaRole, range: caret, bundleID: "com.electron.lark"))
        #expect(!SelectionCopyTarget.allowsCopy(role: "AXSearchField", range: caret))
    }

    @Test func replaceUsesDirectOrWebSelectionVerifierWithoutRedundantClipboardCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        var pasted: [String] = []
        let ok = await SelectionCopyTarget.replace(
            "原文",
            with: "改写",
            on: board,
            range: NSRange(location: 0, length: 2),
            valid: { true },
            currentSelection: { "原文" },
            performCopy: {
                Issue.record("must not fire Cmd-C when direct/web AX already verified selection")
                return false
            },
            performPaste: {
                pasted.append(board.string(forType: .string) ?? "")
                return true
            }
        )
        #expect(ok)
        #expect(pasted == ["改写"])
        #expect(board.string(forType: .string) == "previous")

        let mismatch = await SelectionCopyTarget.replace(
            "原文",
            with: "改写",
            on: board,
            range: NSRange(location: 0, length: 2),
            valid: { true },
            currentSelection: { "已变化" },
            performCopy: { false },
            performPaste: {
                Issue.record("must not paste when AX selection changed")
                return true
            }
        )
        #expect(!mismatch)
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func nonTextCopyPayloadRestoresPreviousClipboardAndRichLengthDiffSucceeds() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        ClipboardAccess.copyText("previous", to: board)
        // Simulates copying a non-text canvas shape (HTML/custom metadata without plain text).
        let rejected = await SelectionCopyTarget.read(from: board, range: nil, valid: { true }, performCopy: {
            board.clearContents()
            return board.setData(Data("<span>figmeta</span>".utf8), forType: .html)
        })
        #expect(rejected == nil)
        #expect(board.string(forType: .string) == "previous")

        // Rich editors where plain-text UTF-16 count differs from internal CFRange length still succeed.
        let normalized = await SelectionCopyTarget.read(from: board, range: NSRange(location: 0, length: 12),
                                                        valid: { true }, performCopy: {
            ClipboardAccess.copyText("第一行\n第二行", to: board)
        })
        #expect(normalized == "第一行\n第二行")
        #expect(board.string(forType: .string) == "previous")
    }

    @Test func webSelectionPreservesMarkerCandidatesEvenWhenSelectedTextIsPresentOrStringResolutionFails() {
        let focus = AXUIElementCreateApplication(getpid())
        let web = AXUIElementCreateApplication(getppid())
        let webMarkers = AXTextMarkerRangeCreateWithBytes(nil, [3], 1, [4], 1)

        // When AXWebArea exposes both AXSelectedText and AXSelectedTextMarkerRange,
        // markerOwner must still be captured even if AXStringForTextMarkerRange fails.
        let result = ClipboardPasteTarget.webSelection(in: focus, read: { node, name in
            switch name {
            case kAXRoleAttribute: return (CFEqual(node, focus) ? "AXGroup" : "AXWebArea") as CFString
            case kAXParentAttribute: return web
            case kAXSelectedTextAttribute: return CFEqual(node, web) ? ("网页选区" as CFString) : nil
            case kAXSelectedTextMarkerRangeAttribute: return CFEqual(node, web) ? webMarkers : nil
            default: return nil
            }
        }, resolve: { _, _, _ in nil })

        #expect(result.inWebArea)
        #expect(result.text == "网页选区")
        #expect(result.markerOwner != nil)
        #expect(result.markerCandidates.count == 1)
        if let owner = result.markerOwner {
            #expect(CFEqual(owner.node, web))
            #expect(CFEqual(owner.markers, webMarkers))
        }

        // When both focused node and enclosing AXWebArea expose markers, collect both candidates.
        let focusMarkers = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [2], 1)
        let both = ClipboardPasteTarget.webSelection(in: focus, read: { node, name in
            switch name {
            case kAXRoleAttribute: return (CFEqual(node, focus) ? "AXStaticText" : "AXWebArea") as CFString
            case kAXParentAttribute: return web
            case kAXSelectedTextMarkerRangeAttribute: return CFEqual(node, focus) ? focusMarkers : webMarkers
            default: return nil
            }
        }, resolve: { _, node, _ in CFEqual(node, focus) ? ("正文" as CFString) : nil })

        #expect(both.text == "正文")
        #expect(both.markerCandidates.count == 2)
    }

    @Test func rangeBoundsFallsBackFromTrailingNewlineToEndpointsAndCaret() {
        let trimmed = ClipboardPasteTarget.rangeBounds(for: NSRange(location: 10, length: 6)) { probe in
            probe == NSRange(location: 10, length: 5) ? NSRect(x: 100, y: 200, width: 80, height: 18) : nil
        }
        #expect(trimmed == NSRect(x: 100, y: 200, width: 80, height: 18))

        let endpoints = ClipboardPasteTarget.rangeBounds(for: NSRange(location: 10, length: 20)) { probe in
            if probe == NSRange(location: 10, length: 1) { return NSRect(x: 120, y: 300, width: 8, height: 18) }
            if probe == NSRange(location: 29, length: 1) { return NSRect(x: 240, y: 260, width: 8, height: 18) }
            return nil
        }
        #expect(endpoints == NSRect(x: 120, y: 260, width: 128, height: 58))

        let caret = ClipboardPasteTarget.rangeBounds(for: NSRange(location: 5, length: 0)) { probe in
            probe == NSRange(location: 4, length: 1) ? NSRect(x: 310, y: 400, width: 1, height: 18) : nil
        }
        #expect(caret == NSRect(x: 310, y: 400, width: 1, height: 18))
    }

    @Test func normalizedScreenRectKeepsZeroWidthCaretClipsToWindowAndRejectsBogusCoordinates() {
        let mainScreen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSRect(x: 100, y: 120, width: 800, height: 600)

        // Zero-width caret rect (CG y=300..318 -> AppKit y=582..600) must survive and expand width to 1.
        let caret = ClipboardPasteTarget.normalizedScreenRect(
            fromCG: CGRect(x: 420, y: 300, width: 0, height: 18),
            primaryScreenTop: 900,
            screens: [mainScreen],
            windowBounds: window
        )
        #expect(caret == NSRect(x: 420, y: 582, width: 1, height: 18))

        // Tall selection extending outside the visible window is clipped back into the window.
        let clipped = ClipboardPasteTarget.normalizedScreenRect(
            fromCG: CGRect(x: 150, y: 50, width: 300, height: 900),
            primaryScreenTop: 900,
            screens: [mainScreen],
            windowBounds: window
        )
        #expect(clipped == NSRect(x: 150, y: 120, width: 300, height: 600))

        // Placeholder (0,0,0,0), (0,0,1,1), and off-window rects are rejected.
        #expect(ClipboardPasteTarget.normalizedScreenRect(
            fromCG: .zero, primaryScreenTop: 900, screens: [mainScreen], windowBounds: window) == nil)
        #expect(ClipboardPasteTarget.normalizedScreenRect(
            fromCG: CGRect(x: 0, y: 0, width: 1, height: 1), primaryScreenTop: 900, screens: [mainScreen]) == nil)
        #expect(ClipboardPasteTarget.normalizedScreenRect(
            fromCG: CGRect(x: 1100, y: 300, width: 100, height: 20),
            primaryScreenTop: 900, screens: [mainScreen], windowBounds: window) == nil)
    }

    @Test func resolvedAnchorBoundsPrefersSelectionAndCompactControlOverFarPointer() {
        let window = NSRect(x: 100, y: 100, width: 900, height: 700)
        let precise = NSRect(x: 240, y: 420, width: 160, height: 20)
        let caret = NSRect(x: 240, y: 420, width: 1, height: 20)
        let inputBox = NSRect(x: 140, y: 120, width: 500, height: 90)
        let farPointer = NSPoint(x: 1300, y: 800)

        // 1. Precise selection wins regardless of where the pointer moved.
        #expect(ClipboardPasteTarget.resolvedAnchorBounds(
            preciseSelection: precise, caretBounds: caret, elementFrame: inputBox,
            elementRole: kAXTextAreaRole, windowFrame: window, pointer: farPointer) == precise)

        // 2. Caret wins when full selection bounds are unavailable.
        #expect(ClipboardPasteTarget.resolvedAnchorBounds(
            preciseSelection: nil, caretBounds: caret, elementFrame: inputBox,
            elementRole: kAXTextAreaRole, windowFrame: window, pointer: farPointer) == caret)

        // 3. Compact focused control stays anchored to the control instead of following a far pointer.
        #expect(ClipboardPasteTarget.resolvedAnchorBounds(
            preciseSelection: nil, caretBounds: nil, elementFrame: inputBox,
            elementRole: kAXTextAreaRole, windowFrame: window, pointer: farPointer) == inputBox)

        // 4. Inside a wide compact input box, anchor to the control instead of chasing a drifted pointer.
        let insideInput = NSPoint(x: 420, y: 150)
        let wideInputAnchor = ClipboardPasteTarget.resolvedAnchorBounds(
            preciseSelection: nil, caretBounds: nil, elementFrame: inputBox,
            elementRole: kAXTextAreaRole, windowFrame: window, pointer: insideInput)
        #expect(wideInputAnchor == inputBox)

        // 5. Large container uses captured pointer only when pointer is inside the container;
        // otherwise falls back inside the container instead of chasing an off-window pointer.
        let largeWeb = NSRect(x: 100, y: 100, width: 900, height: 680)
        let insideWeb = NSPoint(x: 350, y: 400)
        #expect(ClipboardPasteTarget.resolvedAnchorBounds(
            preciseSelection: nil, caretBounds: nil, elementFrame: largeWeb,
            elementRole: "AXWebArea", windowFrame: window, pointer: insideWeb)
            == NSRect(origin: insideWeb, size: .zero))

        let offWindowFallback = ClipboardPasteTarget.resolvedAnchorBounds(
            preciseSelection: nil, caretBounds: nil, elementFrame: largeWeb,
            elementRole: "AXWebArea", windowFrame: window, pointer: farPointer)
        #expect(offWindowFallback != nil)
        if let fallback = offWindowFallback {
            #expect(largeWeb.contains(fallback.origin))
        }
    }

    @Test func visualLocatorMapsVisionCoordinatesAcrossPrimaryAndSecondaryScreens() {
        let primary = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let secondary = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
        let screens = [primary, secondary]

        let mainWindow = NSRect(x: 0, y: 107, width: 1470, height: 816)
        let sample = OCRHelperProtocol.LocateResult(x: 0.1, y: 0.25, width: 0.2, height: 0.05, highlighted: true)
        let mappedMain = SelectionVisualLocator.screenRect(from: sample, windowFrame: mainWindow, screens: screens)
        #expect(mappedMain != nil)
        if let r = mappedMain {
            #expect(abs(r.minX - 147.0) < 0.01)
            #expect(abs(r.minY - (107.0 + 0.25 * 816.0)) < 0.01)
            #expect(abs(r.width - 294.0) < 0.01)
            #expect(abs(r.height - 40.8) < 0.01)
        }

        let sideWindow = NSRect(x: -2560, y: 0, width: 2560, height: 1318)
        let mappedSide = SelectionVisualLocator.screenRect(from: sample, windowFrame: sideWindow, screens: screens)
        #expect(mappedSide != nil)
        if let r = mappedSide {
            #expect(abs(r.minX - (-2560.0 + 256.0)) < 0.01)
            #expect(abs(r.minY - (0.25 * 1318.0)) < 0.01)
        }

        let invalid = OCRHelperProtocol.LocateResult(x: 1.5, y: 0.2, width: 0.1, height: 0.1, highlighted: false)
        #expect(SelectionVisualLocator.screenRect(from: invalid, windowFrame: mainWindow, screens: screens) == nil)
    }

    @Test func ocrMatchRangeSupportsExactWhitespaceFoldedAndSingleCharOcrDrop() {
        let exact = ImageTextRecognizer.matchRange(of: "你是谁", in: "前缀你是谁后缀")
        #expect(exact?.1 == 3)
        if let range = exact?.0 {
            #expect(String("前缀你是谁后缀"[range]) == "你是谁")
        }

        let folded = ImageTextRecognizer.matchRange(of: "hello world", in: "hello   world!")
        #expect(folded?.1 == 2)

        let fuzzy = ImageTextRecognizer.matchRange(of: "有些时候快的离谱", in: "有些时候快离谱")
        #expect(fuzzy?.1 == 1)
        #expect(ImageTextRecognizer.matchRange(of: "完全无关", in: "你好世界") == nil)
    }

    @Test func visualLocatorPrefersHighlightedSelectionAmongDuplicateTextMatches() throws {
        // Render two identical "你是谁" lines on a dark background:
        // top line (unselected) has no highlight; bottom line (selected) has a green selection highlight.
        let width = 640, height = 320
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.12, green: 0.12, blue: 0.12, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        // Highlight behind the bottom occurrence (Vision y is bottom-left, so y=70 is near bottom).
        NSColor(srgbRed: 0.18, green: 0.42, blue: 0.28, alpha: 1).setFill()
        NSRect(x: 54, y: 66, width: 120, height: 38).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        // Top occurrence (unselected, y=220 in AppKit/Vision bottom-left coordinates)
        NSAttributedString(string: "你是谁", attributes: attrs).draw(at: NSPoint(x: 60, y: 220))
        // Bottom occurrence (selected with green highlight, y=70)
        NSAttributedString(string: "你是谁", attributes: attrs).draw(at: NSPoint(x: 60, y: 70))
        NSGraphicsContext.restoreGraphicsState()

        let cgImage = try #require(rep.cgImage)
        // Even when the pointer is far away near the top-right corner (near the unselected copy),
        // highlight contrast must pick the bottom highlighted selection.
        let located = ImageTextRecognizer.locateSelection(
            in: cgImage,
            text: "你是谁",
            pointer: CGPoint(x: 0.85, y: 0.80)
        )
        let hit = try #require(located)
        #expect(hit.highlighted)
        #expect(hit.y < 0.45)
        #expect(hit.x < 0.25)
    }
}
