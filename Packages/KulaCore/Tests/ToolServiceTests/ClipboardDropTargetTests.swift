import AppKit
import Testing
import os
@testable import ToolService

@Suite @MainActor
struct ClipboardDropTargetTests {
    @Test func terminalCaretUsesItsPaneWithoutIncludingToolbarOrSidebar() {
        let caret = CGRect(x: 268, y: 761, width: 8, height: 16)
        let pane = CGRect(x: 252, y: 73, width: 1208, height: 752)
        let region = ClipboardDropTarget.terminalBounds(input: caret, ancestors: [caret, pane])
        #expect(region == pane)
        #expect(region.contains(CGPoint(x: 500, y: 600)))
        #expect(!region.contains(CGPoint(x: 500, y: 50)))
        #expect(!region.contains(CGPoint(x: 100, y: 600)))
    }

    @Test func fullSizeInputsAndMissingTerminalPanesDoNotExpandToTheWindow() {
        let editor = CGRect(x: 100, y: 600, width: 300, height: 100)
        let window = CGRect(x: 0, y: 0, width: 1400, height: 900)
        #expect(ClipboardDropTarget.terminalBounds(input: editor, ancestors: [window]) == editor)
        let caret = CGRect(x: 268, y: 761, width: 8, height: 16)
        #expect(ClipboardDropTarget.terminalBounds(input: caret, ancestors: []) == caret)
    }
    @Test func emptyFeishuComposerIncludesPaddingButExcludesSendControls() {
        let line = CGRect(x: 402, y: 795, width: 772, height: 22)
        let wrapper = CGRect(x: 398, y: 795, width: 787, height: 34)
        let composer = CGRect(x: 389, y: 782, width: 1055, height: 48)
        let region = ClipboardDropTarget.feishuEditorBounds(input: line, ancestors: [wrapper, composer])
        #expect(region.contains(CGPoint(x: 1100, y: 790)))
        #expect(region.contains(CGPoint(x: 1100, y: 805)))
        #expect(!region.contains(CGPoint(x: 1200, y: 805)))
        #expect(!region.contains(CGPoint(x: 1100, y: 780)))
        #expect(!region.contains(CGPoint(x: 1100, y: 832)))
    }

    @Test func feishuEditorDoesNotExpandToUnrelatedAncestors() {
        let line = CGRect(x: 402, y: 795, width: 772, height: 22)
        let window = CGRect(x: 0, y: 33, width: 1470, height: 825)
        #expect(ClipboardDropTarget.feishuEditorBounds(input: line, ancestors: [window]) == line)
        let expanded = CGRect(x: 402, y: 562, width: 1028, height: 221)
        #expect(ClipboardDropTarget.feishuEditorBounds(input: expanded, ancestors: [window]) == expanded)
    }

    @Test func nativeSamplingFiltersOwnersAndPreservesFirstCrossing() async {
        let calls = OSAllocatedUnfairLock(initialState: [Int]())
        let gate = DispatchSemaphore(value: 0)
        let external = getpid() + 1
        let sampler = ClipboardDropSampler<ClipboardDropTarget.NativeText> { point in
            let x = Int(point.x)
            let pid = x == 0 ? getpid() : external
            let window: [String: Any] = [
                kCGWindowOwnerPID as String: pid,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 100, height: 100).dictionaryRepresentation
            ]
            let owner = ClipboardDropTarget.candidate(at: point, nativeTextOnly: true, listing: [window]) { owner in
                #expect(owner != getpid())
                return x == 1 ? "com.other.app" : "com.bytedance.macos.feishu"
            }
            guard let owner else { return nil }
            #expect(!Thread.isMainThread)
            calls.withLock { $0.append(x) }
            if x == 2 {
                #expect(gate.wait(timeout: .now() + 2) == .success)
                return nil
            }
            return x == 3 ? .init(pid: owner, text: "before") : nil
        }
        for x in 0...1 {
            sampler.move(to: CGPoint(x: x, y: 1))
            await ClipboardDropTarget.run {}
        }
        sampler.move(to: CGPoint(x: 2, y: 1))
        for x in 3...90 { sampler.move(to: CGPoint(x: x, y: 1)) }
        gate.signal()
        await ClipboardDropTarget.run {}
        #expect(calls.withLock { $0 } == [2, 3])
        sampler.seal()
        let baseline = sampler.finish(released: true)
        #expect(baseline == .init(pid: external, text: "before"))
        let inserted = ClipboardDropTarget.NativeText(pid: external, text: "before + inserted")
        #expect(baseline?.allowsFallback(after: inserted, sameEditor: true) == false)
        #expect(baseline?.allowsFallback(after: baseline, sameEditor: false) == false)
        #expect(baseline?.allowsFallback(after: baseline, sameEditor: true) == true)
        #expect(sampler.finish(released: true) == nil)
        #expect(ClipboardDropTarget.candidate(at: .zero, nativeTextOnly: false, listing: nil, bundle: { _ in nil }) == nil)
    }

    @Test func staleAndCancelledSamplesCannotBecomePasteBaselines() async throws {
        let gate = DispatchSemaphore(value: 0)
        let entered = OSAllocatedUnfairLock(initialState: false)
        let old = ClipboardDropSampler<String> { _ in
            entered.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 2)
            return "already inserted"
        }
        old.move(to: .zero)
        let deadline = ContinuousClock.now + .seconds(1)
        while !entered.withLock({ $0 }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(entered.withLock { $0 })
        old.seal()
        let fresh = ClipboardDropSampler<String> { _ in "new" }
        fresh.move(to: .zero)
        gate.signal()
        await ClipboardDropTarget.run {}
        #expect(old.finish(released: true) == nil)
        #expect(fresh.finish(released: false) == nil)
        #expect(fresh.finish(released: true) == nil)
    }

    @Test func movesWhileBusyCoalesceToNewestPoint() async {
        let gate = DispatchSemaphore(value: 0)
        let calls = OSAllocatedUnfairLock(initialState: [Int]())
        let sampler = ClipboardDropSampler<Int> { point in
            if point.x == 0 { _ = gate.wait(timeout: .now() + 2) }
            calls.withLock { $0.append(Int(point.x)) }
            return nil
        }
        for x in 0...90 { sampler.move(to: CGPoint(x: x, y: 1)) }
        gate.signal()
        await ClipboardDropTarget.run {}
        #expect(calls.withLock { $0 } == [0, 1, 90])
    }
}
