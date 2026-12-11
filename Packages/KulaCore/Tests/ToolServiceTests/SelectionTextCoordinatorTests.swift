import AppKit
import Contracts
import Testing
@testable import ToolService

@Suite @MainActor
struct SelectionTextCoordinatorTests {
    @Test func classifyEditabilityDistinguishesEditableAndReadOnlyElements() {
        // Explicit editable AX roles
        for role in [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole] {
            #expect(
                SelectionTextCoordinator.classifyEditability(
                    role: role,
                    enabled: true,
                    selectedTextSettable: false,
                    hasSelectionRange: true
                ) == .editable
            )
        }

        // Settable selected text overrides non-standard role
        #expect(
            SelectionTextCoordinator.classifyEditability(
                role: kAXGroupRole,
                enabled: true,
                selectedTextSettable: true,
                hasSelectionRange: true
            ) == .editable
        )

        // Disabled editors are read-only
        #expect(
            SelectionTextCoordinator.classifyEditability(
                role: kAXTextAreaRole,
                enabled: false,
                selectedTextSettable: true,
                hasSelectionRange: true
            ) == .readOnly
        )

        // Web reading pages and static text stay read-only even when text is selected
        for role in [kAXStaticTextRole, "AXWebArea", "AXLink", "AXHeading", "AXPDFView"] {
            #expect(
                SelectionTextCoordinator.classifyEditability(
                    role: role,
                    enabled: true,
                    selectedTextSettable: false,
                    hasSelectionRange: true
                ) == .readOnly
            )
        }

        // Custom editors like WeChat expose AXButton with a selection range
        #expect(
            SelectionTextCoordinator.classifyEditability(
                role: kAXButtonRole,
                enabled: true,
                selectedTextSettable: false,
                hasSelectionRange: true
            ) == .unknown
        )
        #expect(
            SelectionTextCoordinator.classifyEditability(
                role: kAXButtonRole,
                enabled: true,
                selectedTextSettable: false,
                hasSelectionRange: false
            ) == .readOnly
        )
    }

    @Test func transientPasteboardWriteRestoresOriginalContentAndSuppressesHistory() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let customType = NSPasteboard.PasteboardType("app.asky.test.custom-payload")
        let originalItem = NSPasteboardItem()
        originalItem.setString("original clipboard text", forType: .string)
        originalItem.setData(Data([0xDE, 0xAD, 0xBE, 0xEF]), forType: customType)
        pasteboard.clearContents()
        #expect(pasteboard.writeObjects([originalItem]))

        var observedTransientActive = false
        var observedConcealedGate = false
        var observedTemporaryText: String?

        let outcome = await SelectionTextCoordinator.withTransientPasteboardText(
            "AI generated replacement",
            pasteboard: pasteboard,
            restoreDelay: .zero
        ) { expectedChangeCount in
            observedTransientActive = ClipboardAccess.isTransientOperationActive
            observedConcealedGate = ClipboardAccess.gate(from: pasteboard)?.concealed == true
            observedTemporaryText = pasteboard.string(forType: .string)
            #expect(ClipboardAccess.shouldSkipRecording(for: pasteboard, changeCount: expectedChangeCount))
            return expectedChangeCount
        }

        #expect(outcome > 0)
        #expect(observedTransientActive)
        #expect(observedConcealedGate)
        #expect(observedTemporaryText == "AI generated replacement")

        // After restoration: original text & custom data are back, and restored changeCount is suppressed
        #expect(!ClipboardAccess.isTransientOperationActive)
        #expect(pasteboard.string(forType: .string) == "original clipboard text")
        #expect(pasteboard.data(forType: customType) == Data([0xDE, 0xAD, 0xBE, 0xEF]))
        #expect(ClipboardAccess.shouldSkipRecording(for: pasteboard, changeCount: pasteboard.changeCount))
    }

    @Test func transientPasteboardDoesNotClobberExternalClipboardChanges() async {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        _ = ClipboardAccess.copyText("initial", to: pasteboard)

        await SelectionTextCoordinator.withTransientPasteboardText(
            "temporary",
            pasteboard: pasteboard,
            restoreDelay: .zero
        ) { _ in
            // Simulate user copying something new while paste is in flight
            _ = ClipboardAccess.copyText("user copied newer text", to: pasteboard)
        }

        #expect(pasteboard.string(forType: .string) == "user copied newer text")
        #expect(!ClipboardAccess.isTransientOperationActive)
    }
}
