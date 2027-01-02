import AppKit
import Contracts
import LocalStore
import ToolService
import SwiftUI
import os

@main @MainActor
enum DesignSystemRegression {
    private static var failures = [String]()

    private static func check(_ value: Bool, _ label: String) {
        if !value { failures.append(label) }
    }

    private static func bitmap(_ view: some View, _ scheme: ColorScheme) -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view.environment(\.displayScale, 2).environment(\.colorScheme, scheme))
        renderer.scale = 2
        return NSBitmapImageRep(cgImage: renderer.cgImage!)
    }

    // Compare opaque glyph interiors on clear surfaces, independent of the window backdrop.
    private static func formLabelInk(_ scheme: ColorScheme) {
        func peak(_ view: some View) -> CGFloat {
            let image = bitmap(view, scheme)
            var alpha: CGFloat = 0
            for y in 0..<image.pixelsHigh {
                for x in 0..<image.pixelsWide {
                    alpha = max(alpha, image.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                }
            }
            return alpha
        }
        let title = "田田"
        let tertiary = peak(DSColor.Text.tertiary.frame(width: 2, height: 2))
        let primary = peak(DSColor.Text.primary.frame(width: 2, height: 2))
        let field = peak(DSFormLabel(title).fixedSize())
        let launcher = peak(LauncherFormLabel(title).fixedSize())
        let cell = peak(DSCell(title: title) { EmptyView() }.frame(width: 120))
        check(abs(field - tertiary) < 0.01 && abs(launcher - tertiary) < 0.01 && abs(cell - primary) < 0.01 && cell > field,
              "Form label and cell ink \(scheme): \(field), \(launcher), \(cell)")
    }

    // Read the ink, excluding antialiasing fringes. Compare two identical lines so the
    // distance between like glyphs measures the baseline pitch independently of padding.
    private static func typography(_ scheme: ColorScheme) {
        for token in [DSTypography.Token.body, .cellTitle, .cardTitle, .compactRow, .control, .button] {
            check(token.fontSize == 14 && token.lineHeight == 22
                  && token.font == NSFont.systemFont(ofSize: 14, weight: .regular), "14/22 regular \(token)")
        }
        check(DSSizing.cellIconSize == 16 && DSSizing.compactIcon == 16 && DSRadius.xs == 4, "row artwork")
        check(DSSpacing.sectionGap == 8 && DSSizing.standaloneShortcutColumn == 144, "settings layout")
        for token in DSTypography.Token.allCases {
            check(token.fontSize >= 12, "text below 12 pt \(token)")
            let expected = Int(token.fontSize + 8) * 2
            let name = "\(scheme) \(token.rawValue)"
            let samples = token == .metricValue ? ["126", "94", "12,804"] : ["H", "中", "Asky 设计", "搜索设置", "Asky"]
            for sample in samples {
                func render(_ text: String) -> NSBitmapImageRep {
                    bitmap(DSLabel(text).dsTextStyle(token).fixedSize(), scheme)
                }
                let single = render(sample)
                let multi = render(sample + "\n" + sample)
                let wrapped = bitmap(DSLabel(sample + " " + sample).dsTextStyle(token)
                    .frame(width: CGFloat(single.pixelsWide) / 2 + 1).fixedSize(horizontal: false, vertical: true), scheme)
                check(wrapped.pixelsHigh == expected * 2, "\(name) soft wrap \(wrapped.pixelsHigh)")
                check(single.pixelsHigh == expected, "\(name) single \(single.pixelsHigh) expected \(expected)")
                check(multi.pixelsHigh == expected * 2, "\(name) multiline \(multi.pixelsHigh) expected \(expected * 2)")
                func ink(_ image: NSBitmapImageRep, _ region: Range<Int>) -> [Int] {
                    region.filter { y in
                        (0..<image.pixelsWide).contains { x in
                            (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) >= 0.20
                        }
                    }
                }
                let rows = ink(single, 0..<single.pixelsHigh)
                let upper = ink(multi, 0..<multi.pixelsHigh / 2)
                let lower = ink(multi, multi.pixelsHigh / 2..<multi.pixelsHigh)
                let firstWrap = ink(wrapped, 0..<wrapped.pixelsHigh / 2)
                let lastWrap = ink(wrapped, wrapped.pixelsHigh / 2..<wrapped.pixelsHigh)
                check((lastWrap.first ?? 0) - (firstWrap.first ?? 0) == expected, "\(name) soft wrap baseline")
                guard let top = rows.first, let bottom = rows.last, let first = upper.first, let second = lower.first else {
                    failures.append("\(name) missing ink")
                    continue
                }
                let delta = Double(top + bottom + 1 - single.pixelsHigh) / 4
                print("\(name) \(sample) center=\(delta)pt pitch=\(Double(second - first) / 2)pt")
                // Descenders extend below the cap band without moving the baseline.
                if sample == "H" || sample == "中" || sample == "搜索设置" || sample == "126" || sample == "94" {
                    check(abs(delta) <= 0.5, "\(name) \(sample) ink delta \(delta)")
                }
                check(second - first == expected, "\(name) \(sample) pitch \(second - first)")
            }
        }
    }

    // Read the baseline of the actual, center-aligned tags before any stack can
    // align them. A separate ink check catches offsets invisible to ViewDimensions.
    private struct BaselineProbe: Layout {
        let result: OSAllocatedUnfairLock<[CGFloat]>

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            CGSize(width: 100 * subviews.count, height: 20)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let positions = subviews.enumerated().map { index, view in
                let d = view.dimensions(in: .unspecified)
                let point = CGPoint(x: bounds.minX + CGFloat(index * 100), y: bounds.midY - d.height / 2)
                view.place(at: point, anchor: .topLeading, proposal: .unspecified)
                return point.y + d[VerticalAlignment.firstTextBaseline]
            }
            result.withLock { $0 = positions }
        }
    }

    private static func tagBaselines(_ scheme: ColorScheme) {
        let words = ["Neutral", "Success", "Warning", "Danger", "Accent", "中文", "Asky 设计"]
        let result = OSAllocatedUnfairLock(initialState: [CGFloat]())
        _ = bitmap(BaselineProbe(result: result) {
            ForEach(words, id: \.self) { word in DSTag(title: word) }
        }, scheme)
        let baselines = result.withLock { $0 }
        check(baselines.count == words.count && Set(baselines).count == 1, "tag baselines \(baselines)")
        // The same flat-bottomed capital identifies the rendered baseline even
        // when the rest of the run contains descenders or uses a fallback font.
        let pixels = words.compactMap { word -> Int? in
            let image = bitmap(DSLabel("H " + word).dsTextStyle(.tag).fixedSize(), scheme)
            return (0..<image.pixelsHigh).last { y in
                (0..<16).contains { x in (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
            }
        }
        print("\(scheme) baseline=\(baselines) H bottom pixels=\(pixels)")
        check(pixels.count == words.count && Set(pixels).count == 1, "tag ink baselines \(pixels)")
    }

    // Use an actual AppKit backing store. ImageRenderer omits native editors.
    private static func fieldPixels(_ scheme: ColorScheme) async throws {
        func capture(_ view: some View, width: CGFloat = 200) async throws -> NSBitmapImageRep {
            try await snapshot(view.frame(width: width).background(DSColor.Surface.card)
                .environment(\.displayScale, 2).environment(\.colorScheme, scheme), width: width)
        }
        func contrast(_ image: NSBitmapImageRep, _ x: Int, _ y: Int, _ reference: Int) -> CGFloat {
            func red(_ x: Int) -> CGFloat {
                image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0
            }
            return abs(red(x) - red(reference))
        }
        func editor(_ image: NSBitmapImageRep, _ label: String, height: Int) {
            check(image.pixelsHigh == height * 2, label + " field height")
            let ink = (4..<(image.pixelsHigh - 4)).filter { y in
                (10..<300).contains { x in contrast(image, x, y, 312) > 0.18 }
            }
            guard let first = ink.first, let last = ink.last else { failures.append(label + " no text"); return }
            let top = CGFloat(first) / 2
            let bottom = CGFloat(image.pixelsHigh - last - 1) / 2
            print("\(scheme) \(label) margins=\(top),\(bottom)pt")
            check(abs(top - bottom) <= 1, "\(label) text margins \(top),\(bottom)")
        }
        let path = try await capture(DSPathField(path: .constant("~/Documents"), placeholder: "") {})
        editor(path, "~/Documents", height: 32)
        check(DSBorderWidth.field(.settings, focused: false) == 0 &&
              DSBorderWidth.field(.launcher, focused: false) == 1 &&
              DSBorderWidth.field(.settings, focused: true) == 1.5, "field strokes")
        let settings = try await [
            path, capture(DSInput(text: .constant(""), placeholder: "")),
            capture(DSInput(text: .constant(""), placeholder: "", size: .compact)),
            capture(DSMultilineField(text: .constant(""), placeholder: "")),
            capture(DSSelect(selection: .constant(1), options: [(1, "One")], style: .field))
        ]
        for image in settings {
            let y = image.pixelsHigh / 2
            check([0, 1, 398, 399].allSatisfy { contrast(image, $0, y, 6) < 0.01 }, "Settings field edge")
        }
        let launcher = try await capture(DSInput(text: .constant(""), placeholder: "", variant: .launcher))
        check([0, 1, 398, 399].allSatisfy { contrast(launcher, $0, 32, 6) > 0.08 } &&
              contrast(launcher, 2, 32, 6) < 0.01, "Launcher 1 pt inset stroke")
        for focused in [false, true] {
            let select = try await capture(LauncherSelectLabel(title: "Design", image: nil,
                                                               focused: focused, expanded: false))
            let pixels = focused ? 3 : 2
            check(select.pixelsHigh == 64 && (0..<pixels).allSatisfy {
                contrast(select, $0, 32, 6) > 0.08 && contrast(select, 399 - $0, 32, 393) > 0.08
            } && contrast(select, pixels, 32, 6) < 0.01, "Launcher field inset \(scheme) \(pixels)px")
        }
        let hover = try await capture(DSPathField(path: .constant("~/Documents"), placeholder: "",
                                                 browse: {}, browseHovered: true))
        for x in [342, 344, 390, 392] {
            for y in stride(from: 14, through: 50, by: 6) {
                let idleColor = path.colorAt(x: x, y: y)
                check(idleColor == hover.colorAt(x: x, y: y) && contrast(hover, x, y, 312) < 0.01,
                      "browse button background \(x),\(y)")
            }
        }
        let table = DSCommandTableBlock(content: .module("Commands", .constant([
            DSCommandTableBlock.Command(id: "one", title: "First", icon: .clipboard),
            DSCommandTableBlock.Command(id: "two", title: "Second", icon: .files, alias: "cbbb", shortcut: "⌃⇧ V")
        ])))
        let card = try await capture(table, width: 536)
        check(card.pixelsHigh == (12 + 20 + 8 + 2 * 46) * 2, "module header or row pitch")
        // Scan through the top and bottom of both empty 24 pt slots.
        for y in [102, 103, 104, 147, 148, 149] {
            check((620...991).allSatisfy { contrast(card, $0, y, 550) < 0.01 }, "idle alias/hotkey chrome")
        }
        let checkEdges = (1000..<1060).filter { contrast(card, $0, 126, 550) > 0.1 }
        check(checkEdges.first == 1012 && checkEdges.last == 1039, "14 pt checkbox at right inset \(checkEdges)")
        func checkMinus(_ image: NSBitmapImageRep, height: Int, name: String) {
            let mid = image.pixelsHigh - height
            let xs = (290..<390).filter { contrast(image, $0, mid, 300) > 0.05 }
            let ys = (mid - height..<mid + height).filter { contrast(image, 348, $0, 300) > 0.05 }
            check(xs == Array(328..<368) && ys == Array(mid - 20..<mid + 20), "\(name) minus bounds")
            let fill = contrast(image, 332, mid, 300)
            let expected: CGFloat = scheme == .light ? 0.075 * 248 / 255 : 0.10 * 219 / 255
            check(abs(fill - expected) < 0.009, "\(name) surface.action \(fill)")
            check(contrast(image, 348, mid, 300) > 0.45, "\(name) missing minus")
            print("\(scheme) \(name) minus \(xs.count)×\(ys.count) px, fill Δ\(fill)")
        }
        let idleRow = try await capture(DSCompactListRow(title: "Folder", icon: "folder", remove: {}))
        check((290..<390).allSatisfy { contrast(idleRow, $0, 34, 280) < 0.01 }, "idle minus")
        let compact = try await capture(DSCompactListRow(title: "Folder", icon: "folder", remove: {}, hovered: true))
        checkMinus(compact, height: 34, name: "compact")
        let item = DSReorderableListBlock.Item(id: "define", title: "Define Word", icon: .notepadSearch, category: "Dictionary")
        let drag = try await capture(DSReorderableListBlock(title: "Fallback Commands", addTitle: "Add",
            items: .constant([item]), candidates: [], hovered: item.id))
        checkMinus(drag, height: 46, name: "drag")

        let groups = [DSCommandTableBlock.Section(id: "group", title: "Extensions", icon: .plugins, children: [
            .init(id: "one", title: "First", icon: .clipboard), .init(id: "two", title: "Second", icon: .files)
        ])]
        let plain = try await capture(DSCommandTableBlock(content: .groups(.constant(groups))), width: 536)
        let filtered = try await capture(DSCommandTableBlock(content: .groups(.constant(groups)), query: "Second"), width: 536)
        check(plain.pixelsHigh == 92 && filtered.pixelsHigh == (46 + 24 + 46) * 2, "query filtering without search bar")
        let scopes = try await capture(DSDisclosureCell(title: "Search Scopes", detail: "2", expanded: .constant(false)) {
            EmptyView()
        }, width: 536)
        let titleWidth = ("Search Scopes" as NSString).size(withAttributes: [.font: DSTypography.Token.cellTitle.font]).width
        let end = 32 + Int(titleWidth * 2)
        let chevron = ((end + 8)..<(end + 48)).filter { x in
            (28...64).contains { y in contrast(scopes, x, y, 500) > 0.15 }
        }
        check(!chevron.isEmpty && (chevron.last ?? 0) < end + 46, "chevron must follow title")
        for (value, unit) in [(16, " pt"), (100, "%")] {
            let control = DSSlider(value: .constant(value), range: 0...100, unit: unit)
            let slider = try await capture(control.padding(.horizontal, 16), width: 356)
            let focused = try await capture(control.face(focused: true).padding(.horizontal, 16), width: 356)
            let center = 46.0 + 508.0 * Double(value) / 100.0
            var ring = 0, outside = 0
            for y in 0..<64 {
                for x in 0..<712 where focused.colorAt(x: x, y: y) != slider.colorAt(x: x, y: y) {
                    if hypot(Double(x) + 0.5 - center, Double(y) + 0.5 - 32) < 20 {
                        ring += 1
                    } else {
                        outside += 1
                    }
                }
            }
            print("\(scheme) slider \(value) focus pixels=\(ring) outside=\(outside)")
            check(ring > 100 && outside == 0, "focus must only change slider thumb")
            let reference = try await capture(DSLabel(String(value) + unit).dsTextStyle(.control).monospacedDigit(), width: 48)
            func inkWidth(_ rep: NSBitmapImageRep, _ xs: Range<Int>) -> Int {
                let ink = xs.filter { x in (0..<rep.pixelsHigh).contains { y in contrast(rep, x, y, 0) > 0.2 } }
                return (ink.last ?? 0) - (ink.first ?? 0) + 1
            }
            let number = inkWidth(slider, 584..<712)
            check(number > 24 && abs(number - inkWidth(reference, 0..<96)) <= 1, "slider value clipped")
            for y in [0, 1, 62, 63] {
                check((0..<712).allSatisfy { contrast(slider, $0, y, 0) < 0.01 }, "outer slider focus ring")
            }
        }
        for size in [DSInput.Size.compact, .regular] {
            for text in ["Asky", ""] {
                let input = try await capture(DSInput(text: .constant(text), placeholder: "Add pattern…", size: size))
                editor(input, text.isEmpty ? "Add pattern…" : text, height: size == .regular ? 32 : 26)
            }
        }
        for symbol in ["arrow.clockwise", "plus", "folder"] {
            let folder = symbol == "folder"
            let image = folder ? path : try await capture(DSButton(title: symbol, style: .iconOnly, icon: symbol) {}, width: 24)
            let side = image.pixelsHigh
            let start = image.pixelsWide - side
            let interior = 7..<(side - 7)
            let points = interior.flatMap { y in
                interior.compactMap { x -> CGPoint? in
                    guard contrast(image, start + x, y, start + 6) > 0.2 else { return nil }
                    return CGPoint(x: x, y: y)
                }
            }
            func delta(_ values: [CGFloat]) -> CGFloat {
                guard let low = values.min(), let high = values.max() else { return .infinity }
                return (low + high + 1 - CGFloat(side)) / 4
            }
            let dx = delta(points.map(\.x)), dy = delta(points.map(\.y))
            print("\(scheme) icon=\(symbol) center=(\(dx),\(dy))pt")
            check(abs(dx) <= 0.5 && abs(dy) <= 0.5, "\(symbol) off center (\(dx),\(dy))")
        }
        func checkKeys(_ shortcut: String, count: Int, recording: Bool = false) async throws {
            let view = DSKeycaps(shortcut: shortcut, recording: recording).padding(4)
            let width = NSHostingView(rootView: view).fittingSize.width
            let image = try await capture(view, width: width)
            let side = recording ? 56 : 40, gap = recording ? 8 : 6
            check(image.pixelsHigh == side + 16, "keycap height \(shortcut)")
            // Fractional name widths can center the row on the next backing pixel.
            let origin = (7...9).first { contrast(image, $0, 8 + side / 2, 0) > 0.15 } ?? 8
            for index in 0..<count {
                let left = origin + index * (side + gap)
                let right = index == count - 1 ? image.pixelsWide - 8 : left + side
                if right <= left || right > image.pixelsWide { failures.append("missing key \(shortcut)"); return }
                let mid = (left + right) / 2, center = 8 + side / 2
                // Compare the two pixels of each inner stroke and empty interior to the same parent.
                for d in -1...2 {
                    let edges = [(left + d, center), (right - d - 1, center), (mid, 8 + d), (mid, 7 + side - d)]
                    let stroke = d == 0 || d == 1
                    for (x, y) in edges {
                        let delta = contrast(image, x, y, 0)
                        check(stroke ? (0.16...0.23).contains(delta) : delta < 0.005,
                              "\(shortcut) recording=\(recording) edge \(x),\(y) Δ\(delta)")
                    }
                }
                for (x, y) in [(mid, 14), (mid, side + 1), (left + 5, center), (right - 6, center)] {
                    check(contrast(image, x, y, 0) < 0.005, "filled keycap \(shortcut) recording=\(recording)")
                }
                if !recording && right - left == 40 {
                    let rows = (15..<41).filter { y in
                        ((left + 5)..<(left + 35)).contains { contrast(image, $0, y, 0) > 0.18 }
                    }
                    let top = rows.first ?? 0, bottom = rows.last ?? 0
                    print("\(scheme) \(shortcut)[\(index)] ink \(top)...\(bottom)")
                    let height = CGFloat(bottom - top + 1) / 2
                    if shortcut.hasPrefix("⌃") && index == 0 {
                        let columns = ((left + 5)..<(left + 35)).filter { x in
                            rows.contains { contrast(image, x, $0, 0) > 0.18 }
                        }
                        check((3.2...4.5).contains(height) && (12...14).contains(columns.count),
                              "compact Control ink \(height) × \(CGFloat(columns.count) / 2)")
                    } else {
                        // The 12 pt letter descends below the symbol band (e.g. Q).
                        let isLetter = index == count - 1 && shortcut.last?.isLetter == true
                        let limit: CGFloat = isLetter ? DSTypography.Token.kbd.fontSize - 1 : 10.5
                        check((7...limit).contains(height), "key ink height \(shortcut) \(index)")
                    }
                    check(abs(top + bottom + 1 - 56) <= 4, "key ink center \(shortcut) \(index)")
                }
            }
            if !shortcut.contains("Space") && shortcut != "Esc" {
                check(image.pixelsWide == 16 + count * side + (count - 1) * gap, "keycap dimensions \(shortcut)")
            }
        }
        for (shortcut, count) in [("⌃⇧ V", 3), ("⌃⌥N", 3), ("⌃⌘", 2), ("⌃⌥←", 3), ("→", 1), ("↑", 1),
                                  ("↓", 1), ("⌥ Space", 2), ("⇧ Q", 2), ("⌥ S", 2), ("Esc", 1)] {
            try await checkKeys(shortcut, count: count)
        }
        try await checkKeys("⌃⌘", count: 2, recording: true)
        try await checkKeys("⌃⌥ N", count: 3, recording: true)
        try await checkKeys("⌥ Space", count: 2, recording: true)
    }

    @Observable final class SegmentFixture {
        var selection = 0
        var expanded = false
        var sections: [DSCommandTableBlock.Section] = []
        var commands = [DSCommandTableBlock.Command(id: "apps", title: "Applications", icon: .applications, instructions: ""),
                        .init(id: "copy", title: "Clipboard", icon: .clipboard, alias: "cbbb", shortcut: "⌃⇧ V")]
    }

    private struct TestModule: View {
        @Bindable var fixture: SegmentFixture

        var body: some View {
            DSCommandTableBlock(content: .module("Commands", $fixture.commands))
        }
    }

    private struct TestGroups: View {
        @Bindable var fixture: SegmentFixture

        var body: some View {
            DSCommandTableBlock(content: .groups($fixture.sections))
        }
    }

    private final class HeightSamples {
        var values = [CGFloat]()
    }

    // Yield to AppKit between layout passes, including the first frame after
    // an editor is removed. A single layout after the animation misses it.
    private static func flush(_ host: NSView, delay: Int = 55) async throws {
        host.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            RunLoop.main.perform { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(delay))
        host.layoutSubtreeIfNeeded()
        precondition(host.window?.isVisible != true && !NSApp.isActive)
    }

    private static func galleryTeardown() async throws {
        let window = SettingsEditingWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 3100),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let probe = DSActionProbe()
        let host = NSHostingView(rootView: DSStorybook(appearance: .light).environment(\.dsActionProbe, probe))
        window.contentView = host
        func press(_ name: String, delay: Int = 65) async throws {
            guard let action = probe.actions[name] else { failures.append("Missing gallery action " + name); return }
            action()
            try await flush(host, delay: delay)
        }
        func remove(_ titles: [String]) async throws {
            for title in titles {
                let name = "minus:" + title
                try await press(name)
                check(probe.actions[name] == nil, "row remained after deletion: " + title)
            }
            check(!probe.actions.keys.contains(where: { $0.hasPrefix("minus:") }), "gallery list not empty")
        }
        func recorders(_ view: NSView) -> [HotKeyRecorderField] {
            if let field = view as? HotKeyRecorderField { return [field] }
            return view.subviews.flatMap { recorders($0) }
        }
        func switchWhileRecording(_ name: String, title: String, scheme: ColorScheme, glass: Bool) async throws {
            guard let field = recorders(host).first(where: {
                $0.destination?.title == title && $0.destination?.scheme == scheme
            }), field.accessibilityPerformPress(), let panel = field.anchoredPopover else {
                failures.append("No recorder for " + name)
                return
            }
            try await flush(host)
            panel.contentView?.layoutSubtreeIfNeeded()
            check(field.recording && !panel.isVisible && panel.contentView != nil &&
                  panel.destination.glassOverride == glass, "open recorder before " + name)
            let released = { [weak bubble = panel.contentView] in bubble == nil }
            try await press(name, delay: 300)
            if name == "Split" {
                check(recorders(host).filter { $0.destination?.title == title }.count == 2, "split panes")
                // The original pane survives. Either close on relayout or keep
                // the panel with its mounted recorder until the next click.
                if field.recording {
                    check(field.window === window && field.anchoredPopover === panel, "orphan in Split")
                    field.cancelRecording()
                    try await flush(host)
                }
            }
            check(!field.recording && field.anchoredPopover == nil && panel.parent == nil &&
                  panel.contentView == nil, "recorder survived " + name)
            panel.dismiss()
            try await flush(host)
            check(released(), "retained recorder host after " + name)
        }
        try await flush(host, delay: 200)
        try await remove(["Documents", "Desktop"])
        try await switchWhileRecording("switch:Liquid Glass", title: "Hotkey", scheme: .light, glass: true)
        try await switchWhileRecording("switch:Liquid Glass", title: "Hotkey", scheme: .light, glass: false)
        try await press("Search Scopes", delay: 350)
        try await switchWhileRecording("Blocks & Templates", title: "Hotkey", scheme: .light, glass: true)
        try await remove(["~/Documents", "~/Developer", "~/Desktop", "node_modules", "*.log", ".git",
                          "Define Word", "Search Snippets", "Google Search", "Quick AI"])
        try await press("Clipboard History", delay: 350)
        try await switchWhileRecording("Split", title: "Clipboard History", scheme: .light, glass: true)
        // Open the newly mounted dark pane's drawer before removing either
        // pane. Both panes expose a disclosure with the same title.
        try await press("Clipboard History", delay: 350)
        try await switchWhileRecording("Dark", title: "Clipboard History", scheme: .light, glass: true)
        try await switchWhileRecording("Light", title: "Clipboard History", scheme: .dark, glass: true)
        try await switchWhileRecording("Tokens", title: "Clipboard History", scheme: .light, glass: true)
        check(recorders(host).isEmpty, "Tokens retained recorders")
        try await press("Settings")
        try await press("Components")
        check(recorders(host).contains { $0.destination?.title == "Hotkey" }, "Components remount")
        print("Gallery lifecycle: 12 deletions, glass on/off, tab and pane teardown")
    }

    private static func aliasPixels(_ scheme: ColorScheme, grouped: Bool) async throws {
        let command = DSCommandTableBlock.Command(id: "chat", title: "AI Chat", icon: .aiChat, alias: "ai")
        let group = DSCommandTableBlock.Section(id: "extensions", title: "Extensions", icon: .plugins,
                                                children: [command], expanded: true)
        let table = DSCommandTableBlock(content: grouped ? .groups(.constant([group])) : .module("Commands", .constant([command])))
        let probe = DSActionProbe()
        let host = NSHostingView(rootView: table.frame(width: 536)
            .environment(\.dsActionProbe, probe).environment(\.colorScheme, scheme).environment(\.displayScale, 2))
        let window = SettingsEditingWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        func field(_ view: NSView) -> NSTextField? {
            if let input = view as? NSTextField, input.isEditable { return input }
            for child in view.subviews {
                if let input = field(child) { return input }
            }
            return nil
        }
        let name = "\(scheme)-\(grouped ? "extensions" : "commands")"
        // The last row is 46 pt tall. At 2x the Alias column starts at pixel
        // 594 in a 536 pt card. Stop at the first blank column to exclude the i.
        func firstLetter(_ image: NSBitmapImageRep) -> CGRect? {
            let center = image.pixelsHigh - 46
            var ink = CGRect.null
            for x in 586..<650 {
                var hit = false
                for y in (center - 20)..<(center + 20) {
                    guard let red = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent,
                          scheme == .light ? red < 0.5 : red > 0.63 else { continue }
                    ink = ink.union(CGRect(x: x, y: y, width: 1, height: 1))
                    hit = true
                }
                if !hit && !ink.isNull { break }
            }
            return ink.width >= 8 && ink.height >= 10 ? ink : nil
        }
        try await flush(host)
        let idle = pixels(host)
        guard let start = firstLetter(idle) else { failures.append(name + " missing idle a"); return }
        check(abs(start.minX - 587) <= 1, name + " idle column moved")
        if grouped {
            let headingX = (578..<640).first { x in
                (98..<130).contains { y in
                    guard let red = idle.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent else { return false }
                    return scheme == .light ? red < 0.7 : red > 0.4
                }
            }
            check(abs(CGFloat(headingX ?? 0) - start.minX) <= 1, name + " header alignment")
        }
        func verify(_ image: NSBitmapImageRep, _ state: String) {
            guard let ink = firstLetter(image) else { failures.append(name + " missing a " + state); return }
            let dx = (ink.minX - start.minX) / 2, dy = (ink.minY - start.minY) / 2
            print("Alias \(name) \(state) a@2x \(start.origin) -> \(ink.origin), Δx=\(dx) pt Δy=\(dy) pt")
            check(abs(dx) <= 0.5 && abs(dy) <= 0.5 && abs(ink.maxY - start.maxY) <= 1,
                  name + " Alias moved " + state)
        }
        for submit in [true, false] {
            guard let press = probe.actions["alias:ai"] else { failures.append("Missing Alias button"); return }
            press()
            try await flush(host)
            guard let input = field(host), window.makeFirstResponder(input),
                  let editor = input.currentEditor() as? NSTextView else {
                failures.append("Missing Alias editor")
                return
            }
            editor.setSelectedRange(NSRange(location: 2, length: 0))
            editor.insertionPointColor = .clear
            try await flush(host, delay: 180)
            let active = pixels(host)
            verify(active, "editing")
            // An 80 pt slot begins 8 pt before the text. The 1.5 pt ring
            // occupies three physical pixels on each side.
            let y = active.pixelsHigh - 46
            let edges = (570..<748).filter { x in
                guard let a = active.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent,
                      let b = idle.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent else { return false }
                return abs(a - b) > 0.2
            }
            check(edges.prefix(3) == [570, 571, 572] && edges.suffix(3) == [727, 728, 729],
                  name + " Alias focus ring " + String(describing: edges))
            if submit { editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
            else { window.makeFirstResponder(nil) }
            try await flush(host, delay: 180)
            check(field(host) == nil, name + " editor did not close")
            verify(pixels(host), submit ? "submit" : "blur")
        }
    }

    private static func interactions(_ scheme: ColorScheme) async throws {
        let window = SettingsEditingWindow(contentRect: NSRect(x: 0, y: 0, width: 536, height: 460),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var sections = [DSCommandTableBlock.Section(id: "group", title: "Extensions", icon: .plugins,
            children: [.init(id: "one", title: "First", icon: .clipboard),
                       .init(id: "two", title: "Second", icon: .files)])]
        sections[0].children[1].enabled = false
        check(sections[0].selection == .mixed, "mixed group")
        sections[0].selection = .on
        check(sections[0].children.allSatisfy(\.enabled), "enable group")
        sections[0].selection = .off
        check(sections[0].children.allSatisfy { !$0.enabled }, "disable group")
        sections[0].children[0].enabled = true
        check(sections[0].selection == .mixed && DSCheckboxValue.mixed.toggled == .on &&
              DSCheckboxValue.on.toggled == .off && DSCheckboxValue.off.toggled == .on, "checkbox transitions")
        let probe = DSActionProbe()
        var removed = false
        let fixture = SegmentFixture()
        let segment = Binding(get: { fixture.selection }, set: { fixture.selection = $0 })
        let scope = DSSegmentedControl(selection: segment, options: [(0, "One"), (1, "Longer option")])
        fixture.sections = sections
        let heights = HeightSamples(), modules = HeightSamples(), groups = HeightSamples()
        let expanded = Binding(get: { fixture.expanded }, set: { fixture.expanded = $0 })
        let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) {
            scope
            DSDisclosureCell(title: "Search Scopes", detail: "2", expanded: expanded) {
                DSCell(title: "Folder") { EmptyView() }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.values.append($0) }
            TestModule(fixture: fixture)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { modules.values.append($0) }
            TestGroups(fixture: fixture)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { groups.values.append($0) }
            DSCompactListRow(title: "Folder", icon: "folder", remove: { removed = true })
            DSButton(title: "Saving", style: .primaryAccent, icon: "plus", loading: true) {}
        }.frame(width: 536, height: 460, alignment: .topLeading)
          .environment(\.dsActionProbe, probe)
          .background(DSColor.Background.canvas).environment(\.colorScheme, scheme)
          .environment(\.displayScale, 2))
        window.contentView = host
        func settle() async throws {
            try await flush(host, delay: 350)
            precondition(!window.isVisible && !NSApp.isActive)
        }
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        func press(_ label: String) {
            guard let action = probe.actions[label] else { failures.append("Missing action \(label)"); return }
            action()
        }
        try await settle()
        func segmentFrame() -> CGRect {
            let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / host.bounds.width
            let scan = Int(5 * scale)
            let fill = (0..<Int(145 * scale)).filter { x in
                let color = rep.colorAt(x: x, y: scan)?.usingColorSpace(.sRGB)?.redComponent ?? 0
                return scheme == .light ? color > 0.97 : color > 0.29
            }
            let runs = fill.reduce(into: [[Int]]()) { runs, x in
                if runs.last?.last != x - 1 { runs.append([]) }
                runs[runs.count - 1].append(x)
            }
            guard let longest = runs.max(by: { $0.count < $1.count }), let start = longest.first else { return .zero }
            return CGRect(x: CGFloat(start) / scale, y: 2, width: CGFloat(longest.count) / scale, height: 24)
        }
        func verifyTravel(_ samples: HeightSamples, from: CGFloat, to: CGFloat, label: String) {
            let steps = samples.values.filter { $0 > min(from, to) + 1 && $0 < max(from, to) - 1 }
            print("\(label) \(from) -> \(samples.values.last ?? -1) intermediate=\(steps.count)")
            check(abs((samples.values.last ?? -1) - to) < 0.5, label + " height")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                check(!steps.isEmpty, label + " missing animated height")
            }
            samples.values.removeAll()
        }
        check(!descendants(host).contains { $0 is NSProgressIndicator }, "native loading spinner")
        press("Search Scopes")
        try await settle()
        check(fixture.expanded, "cell expansion")
        verifyTravel(heights, from: 46, to: 92, label: "cell expansion")
        press("Search Scopes")
        try await settle()
        check(!fixture.expanded, "cell collapse")
        verifyTravel(heights, from: 92, to: 46, label: "cell collapse")
        press("Extensions")
        try await settle()
        check(fixture.sections[0].expanded, "group expansion")
        let nested = descendants(host).compactMap { $0 as? HotKeyRecorderField }
            .first { $0.destination?.title == "First" }
        check(nested?.accessibilityPerformPress() == true && nested?.anchoredPopover?.destination.title == "First",
              "grouped command popover")
        try await flush(host)
        nested?.cancelRecording()
        try await flush(host)
        verifyTravel(groups, from: 46, to: 162, label: "group expansion")
        press("Extensions")
        try await settle()
        check(!fixture.sections[0].expanded, "group collapse")
        verifyTravel(groups, from: 162, to: 46, label: "group collapse")
        let before = segmentFrame()
        press("Longer option")
        try await settle()
        let after = segmentFrame()
        print("segment frame=\(before) -> \(after)")
        check(fixture.selection == 1 && after.minX > before.maxX && after.width > before.width, "segment selection and travel")
        press("check:Extensions")
        check(fixture.sections[0].selection == .on, "mixed to all")
        press("check:Extensions")
        check(fixture.sections[0].selection == .off, "all to none")
        press("check:Clipboard")
        check(!fixture.commands[1].enabled, "command checkbox")
        press("minus:Folder")
        try await flush(host)
        check(removed, "compact remove")
        press("Applications")
        try await settle()
        let fullHeight = modules.values.last ?? 0
        check(fullHeight > 240, "drawer content height")
        verifyTravel(modules, from: 132, to: fullHeight, label: "drawer expansion")
        let editors = descendants(host).compactMap { $0 as? NSTextView }.filter { !$0.isFieldEditor }
        check(editors.count == 1 && editors.first?.defaultParagraphStyle?.minimumLineHeight == 22, "expanded instructions")
        editors.first?.insertText("First\nSecond", replacementRange: NSRange(location: 0, length: 0))
        try await flush(host)
        check(fixture.commands.first?.instructions == "First\nSecond", "multiline instructions edit")
        press("Applications")
        try await settle()
        verifyTravel(modules, from: fullHeight, to: 132, label: "drawer collapse")
        check(!descendants(host).contains { $0 is NSTextView }, "collapsed instructions")
        guard let recorder = descendants(host).compactMap({ $0 as? HotKeyRecorderField }).first(where: { $0.label.isEmpty }) else {
            failures.append("missing recorder")
            return
        }
        func record(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
            check(recorder.accessibilityPerformPress() && recorder.recording && recorder.anchoredPopover != nil,
                  "anchored recorder")
            try await settle()
            check(window.firstResponder === recorder && recorder.recording, "retain recorder first responder")
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                         characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: code)!
            recorder.keyDown(with: event)
            check(!recorder.recording, "recorder dismissal")
            try await settle()
            check(recorder.label == fixture.commands[0].shortcut, "recorded shortcut survives rerender")
        }
        try await record(12, .shift)
        check(fixture.commands[0].shortcut == "⇧ Q", "record binding")
        try await record(53)
        check(fixture.commands[0].shortcut == "⇧ Q", "cancel recording")
        try await record(51)
        check(fixture.commands[0].shortcut.isEmpty, "clear recording")

        for exit in ["submit", "cancel", "blur"] {
            guard let before = fixture.commands.last?.alias else { break }
            press("alias:" + before)
            try await flush(host)
            guard let input = descendants(host).compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }),
                  window.makeFirstResponder(input), let editor = input.currentEditor() as? NSTextView else {
                failures.append("missing alias editor for " + exit)
                break
            }
            editor.insertText(" " + exit + " ", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await flush(host)
            switch exit {
            case "submit": editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            case "cancel": editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            default: window.makeFirstResponder(nil)
            }
            try await flush(host)
            let expected = exit == "cancel" ? before : exit
            check(fixture.commands.last?.alias == expected && probe.actions["alias:" + expected] != nil,
                  "exit Alias via " + exit)
        }

        // Reverse a collapse before its completion callback unmounts the editor.
        for _ in 0..<3 {
            for name in ["Search Scopes", "Applications", "Extensions", "Search Scopes", "Applications", "Extensions"] {
                press(name)
                try await flush(host, delay: 18)
            }
        }
        try await settle()
        check(!fixture.expanded && fixture.sections.first?.expanded == false &&
              !descendants(host).contains { $0 is NSTextView }, "rapid disclosure teardown")

        // Keep references across changes, just as an outgoing SwiftUI node does.
        let source = Binding(get: { fixture.commands }, set: { fixture.commands = $0 })
        guard let original = fixture.commands.first else { return }
        let row = source.dsRow(original)
        let instructions = row.instructions.dsText(or: "snapshot")
        press("Applications")
        try await settle()
        fixture.commands.reverse()
        try await flush(host)
        instructions.wrappedValue = "reordered"
        try await flush(host)
        check(fixture.commands.last?.instructions == "reordered", "wrong command after reorder")
        row.instructions.wrappedValue = nil
        try await flush(host)
        instructions.wrappedValue = "late edit"
        try await flush(host)
        check(instructions.wrappedValue == "snapshot" && fixture.commands.last?.instructions == nil,
              "removed instructions resurrected")
        fixture.commands.removeAll { $0.id == original.id }
        try await flush(host)
        row.alias.wrappedValue = "stale"
        try await flush(host)
        check(row.wrappedValue.id == original.id && fixture.commands.map(\.alias) == ["blur"], "removed row write")
        press("Extensions")
        try await settle()
        guard let group = fixture.sections.first, let child = group.children.first else { return }
        let groupsSource = Binding(get: { fixture.sections }, set: { fixture.sections = $0 })
        let nestedRow = groupsSource.dsRow(group).children.dsRow(child)
        fixture.sections.removeAll()
        try await flush(host)
        nestedRow.enabled.wrappedValue.toggle()
        try await flush(host)
        check(fixture.sections.isEmpty && nestedRow.wrappedValue.enabled == child.enabled, "removed group write")
        print("\(scheme) Alias submit/cancel/blur, missing instructions and stale row reads/writes")

        var items = ["A", "B", "C"].map { DSReorderableListBlock.Item(id: $0, title: $0, icon: .files, category: "") }
        var drag = DSReorderableListBlock.Drag(id: "A", origin: 0, translation: 22)
        drag.reorder(&items)
        check(items.map(\.id) == ["A", "B", "C"], "before threshold")
        drag.translation = 24
        drag.reorder(&items)
        check(items.map(\.id) == ["B", "A", "C"], "reorder across midpoint")
        drag.translation = 300
        drag.reorder(&items)
        check(items.map(\.id) == ["B", "C", "A"], "reorder bottom")
        drag.translation = -100
        drag.reorder(&items)
        check(items.map(\.id) == ["A", "B", "C"], "reorder top")
    }

    private static func insertionPoint(_ scheme: ColorScheme) async throws -> NSBitmapImageRep {
        func editor(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let field = editor(in: child) { return field }
            }
            return nil
        }
        for height: CGFloat in [26, 32] {
            let host = NSHostingView(rootView: DSInput(text: .constant("Asky"), placeholder: "",
                                                       size: height == 26 ? .compact : .regular)
                .frame(width: 200).environment(\.displayScale, 2).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
            guard let field = editor(in: host), window.makeFirstResponder(field),
                  let text = field.currentEditor() as? NSTextView else {
                failures.append("no native editor"); continue
            }
            let range = NSRange(location: (text.string as NSString).length, length: 0)
            text.setSelectedRange(range)
            host.layoutSubtreeIfNeeded()
            let caret = window.convertFromScreen(text.firstRect(forCharacterRange: range, actualRange: nil))
            // firstRect is the IME line fragment, not the blinking caret bitmap.
            // It should be centered inside the native editor, which moves as a
            // whole when the text ink is optically centered in the outer control.
            let delta = caret.midY - host.bounds.midY
            let native = field.convert(field.bounds, to: nil)
            print("\(scheme) caret height=\(height) rect=\(caret) delta=\(delta)")
            check(caret.height > 0 && caret.midY == native.midY, "insertion point outside editor center")
            check(abs(delta + DSTypography.editorOffset) == 0, "editor offset \(delta)")
            precondition(!window.isVisible && !NSApp.isActive)
        }
        let path = DSPathField(path: .constant("~/Documents"), placeholder: "Directory") {}
            .frame(width: 324).padding(16).background(DSColor.Surface.card)
            .environment(\.displayScale, 2).environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: path)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 356, height: 64),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        guard let field = editor(in: host), window.makeFirstResponder(field), let text = field.currentEditor() as? NSTextView else {
            failures.append("no path editor")
            return pixels(host)
        }
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
        try await Task.sleep(for: .milliseconds(250))
        precondition(!window.isVisible && !NSApp.isActive)
        let focused = pixels(host)
        for x in 32...34 {
            let edge = focused.colorAt(x: x, y: 64)!.usingColorSpace(.sRGB)!
            let fill = focused.colorAt(x: 36, y: 64)!.usingColorSpace(.sRGB)!
            let channels = [edge.redComponent, edge.greenComponent, edge.blueComponent]
            print("\(scheme) path focus x=\(x) RGB \(channels)")
            check(channels.max()! - channels.min()! < 0.025, "chromatic path focus ring")
            check(abs(edge.redComponent - fill.redComponent) > 0.15, "missing 1.5 pt focus ring")
        }
        return focused
    }

    private static func controls(_ scheme: ColorScheme) {
        func size(_ view: some View, height: Int, width: Int? = nil, name: String) {
            let image = bitmap(view, scheme)
            check(image.pixelsHigh == height * 2, "\(name) height \(image.pixelsHigh)")
            if let width { check(image.pixelsWide == width * 2, "\(name) width \(image.pixelsWide)") }
        }
        for state in [false, true] {
            let toggle = DSSwitch(title: "Switch", isOn: .constant(state))
            size(toggle, height: 16, width: 36, name: "switch")
            let image = bitmap(toggle, scheme)
            func white(_ x: Int, _ y: Int) -> Bool {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.alphaComponent > 0.8 && min(color.redComponent, color.greenComponent, color.blueComponent) > 0.92
            }
            let thumb = (0..<image.pixelsWide).filter { white($0, 16) }
            let vertical = (0..<image.pixelsHigh).filter { white(state ? 48 : 24, $0) }
            check(thumb.first == (state ? 27 : 3) && thumb.count == 42, "thumb width and travel")
            check(vertical.first == 3 && vertical.count == 26, "thumb height and inset")
        }
        size(DSInput(text: .constant("Pattern"), placeholder: "", size: .compact).frame(width: 200),
             height: 26, name: "compact input")
        size(DSInput(text: .constant("Name"), placeholder: "").frame(width: 200), height: 32, name: "regular input")
        size(DSSecureField(title: "Key", text: .constant(""), placeholder: "").frame(width: 200),
             height: 32, name: "standalone password")
        size(DSPathField(path: .constant("~"), placeholder: "") {}.frame(width: 200),
             height: 32, name: "standalone path")
        size(DSIconInput(text: .constant("Room"), placeholder: "", variant: .launcher,
                         picker: DSIconPicker(symbols: ["link"], selection: .constant("link"))).frame(width: 200),
             height: 32, name: "Launcher icon input")
        size(DSSegmentedControl(selection: .constant(0), options: [(0, "One"), (1, "Two")]),
             height: 28, name: "segments")
        size(DSSegmentedControl(selection: .constant(0), options: [(0, "Aa"), (1, "Aa"), (2, "Aa")], style: .square),
             height: 32, width: 96, name: "square segments")
        for value in DSCheckboxValue.allCases {
            let box = DSCheckbox(title: "Test", value: .constant(value))
            size(box, height: 24, width: 24, name: "checkbox")
            let image = bitmap(box, scheme)
            let marks = (0..<48).filter { (image.colorAt(x: $0, y: 24)?.alphaComponent ?? 0) > 0.1 }
            check(marks.first == 10 && marks.last == 37, "14 pt checkbox face")
        }
        size(DSProgressBar(fraction: 0.4).frame(width: 100), height: 5, name: "progress")
        size(DSSlider(value: .constant(12), range: 0...32).frame(width: 200), height: 32, name: "slider")
        size(DSStepper(value: .constant(2), range: 0...2), height: 26, name: "stepper")
        size(DSCell(title: "Row") { EmptyView() }.frame(width: 300), height: 46, name: "cell")
        size(DSCompactListRow(title: "Row").frame(width: 300), height: 34, name: "compact")
        size(DSButton(title: "Add", style: .iconOnly, icon: "plus") {}, height: 24, width: 24, name: "icon")
        for style in [DSButton.Style.secondary, .primaryAccent, .destructive] {
            size(DSButton(title: "Save", style: style) {}, height: 24, name: "button")
        }
        let short = bitmap(DSButton(title: "I") {}, scheme)
        let idle = bitmap(DSButton(title: "Save") {}, scheme)
        check(short.pixelsWide < idle.pixelsWide, "content-sized button")
        let ready = bitmap(DSButton(title: "Save", icon: "plus", loading: false) {}, scheme)
        let loading = bitmap(DSButton(title: "Save", icon: "plus", loading: true, activityVisible: true) {}, scheme)
        check(idle.pixelsHigh == 48 && ready.pixelsWide == loading.pixelsWide && loading.pixelsWide > idle.pixelsWide, "button dimensions")
        size(DSButton(title: "Sync", style: .iconOnly, icon: "plus", loading: true) {},
             height: 24, width: 24, name: "loading icon")
        size(DSLoadingIndicator(ink: DSColor.Text.primary), height: 13, width: 13, name: "comet")
        let textInk = (60..<(loading.pixelsWide - 12)).filter { x in
            (8..<40).contains { (loading.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.45 }
        }
        check(textInk.count > 20, "loading label missing")
        check(DSTypography.Token.metricValue.font.fontName.lowercased().contains("dinish")
              && DSTypography.Token.metricValue.lineHeight == 50, "DINish metric font")
        check(DSTypography.Token.allCases.allSatisfy { $0.fontSize >= 12 }
              && DSTypography.Token.kbd.fontSize == 12 && DSSizing.keycap == 20 && DSRadius.keycap == 5.5
              && DSSpacing.keyInset == 6 && DSSizing.keyGap == 3, "key geometry")
        for (key, symbol) in ["⌃": "control", "⌥": "option", "⇧": "shift", "⌘": "command",
                              "↵": "return", "⌫": "delete.left", "⎋": "escape", "←": "arrow.left",
                              "→": "arrow.right", "↑": "arrow.up", "↓": "arrow.down"] {
            check(DSKeycaps.symbols[key] == symbol, "missing symbol " + key)
        }
        let chord = "⌃⌥⇧⌘ Space"
        check(CGFloat(bitmap(DSKeycaps(shortcut: chord), scheme).pixelsWide) / 2 <= DSKeycaps.width(for: chord),
              "long chord exceeds column")
        for step in [0, 1, 2, 3, 4, 3, 2, 1, 0] {
            let reveal = DSRevealLayout(progress: CGFloat(step) / 4) { Color.clear.frame(width: 200, height: 100) }
            let measured = NSHostingView(rootView: reveal).fittingSize.height
            check(measured == CGFloat(step * 25), "disclosure intermediate height")
        }
        let tag = bitmap(DSTag(title: "Tag"), scheme)
        check(tag.pixelsHigh == 40, "tag height")
        for image in [tag, idle] {
            // At (2.25, 2.25) pt a 6 pt continuous corner is filled. A 10 or
            // 12 pt capsule leaves this pixel outside the silhouette.
            let corner = image.colorAt(x: 4, y: 4)?.alphaComponent ?? 0
            let face = image.colorAt(x: 16, y: 4)?.alphaComponent ?? 1
            check(corner > 0 && corner >= face * 0.85, "button or tag has capsule corners")
            let center = image.pixelsWide / 2
            let samples = (0...3).compactMap { image.colorAt(x: center, y: $0)?.alphaComponent }
            check(samples.count == 4 && (samples.max() ?? 1) - (samples.min() ?? 0) < 0.01, "unexpected outline")
        }
        check(DSRadius.sm == 6 && DSRadius.md == 8, "control radii")
        check(DSButton.Style.secondary.radius == DSRadius.sm && DSButton.Style.secondary.height == 24,
              "compact button geometry")
        check(DSSizing.actionBorder == 0 && DSSizing.tagBorder == 0, "border tokens")
    }

    private static func selections(_ scheme: ColorScheme) async throws {
        let presenter = SettingsChoicePresenter.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 230),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        defer { window.close() }
        var previews = [NSBitmapImageRep]()
        func anchor(_ view: NSView) -> SettingsChoiceAnchorView? {
            if let value = view as? SettingsChoiceAnchorView { return value }
            for child in view.subviews {
                if let value = anchor(child) { return value }
            }
            return nil
        }
        for style in [DSSelect<Int>.Style.inline, .field] {
            for glass in [false, true] {
                var selected = 0
                let selection = Binding<Int>(get: { selected }, set: { selected = $0 })
                let field = DSSelect(selection: selection, options: [(0, "不处理"), (1, "隐藏"), (2, "最小化")], style: style)
                let host = NSHostingView(rootView: Group {
                    if style == .inline {
                        DSSectionCard { DSCell(title: "其他窗口") { field } }
                    } else {
                        field
                    }
                }
                .padding(24).frame(width: 400, height: 230, alignment: .topTrailing)
                .background(SolidWindowPalette.settingsWindowBackground(scheme))
                .environment(\.dsGlassOverride, glass).environment(\.colorScheme, scheme))
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                guard let trigger = anchor(host) else { failures.append("missing select trigger"); continue }
                check(trigger.focusFromKeyboard(), "keyboard focus")
                trigger.openMenu()
                try await Task.sleep(for: .milliseconds(300))
                guard let model = presenter.activeOverlay?.model else { failures.append("missing select menu"); continue }
                check(model.isExpanded && model.presentation == .anchoredSelect, "anchored menu")
                check(model.glassOverride == glass && model.previewScheme == scheme, "menu appearance")
                check(model.placement.menuRect.minY - model.triggerRect.maxY == 6, "select gap")
                let rect = model.placement.menuRect
                check(rect.maxX == model.triggerRect.maxX, "Select trailing edge")
                if style == .field {
                    check(rect.width == trigger.bounds.width && rect.minX == model.triggerRect.minX, "Select field Δwidth/ΔminX")
                } else {
                    check(rect.width >= AgentMenuLayout.width && rect.width > trigger.bounds.width, "Inline menu minimum")
                }
                if glass, ProcessInfo.processInfo.environment["ASKY_SELECT_IMAGES"] != nil {
                    previews.append(try OffscreenWindowRenderer.capture(window))
                }
                trigger.selectItem(at: 1)
                check(selected == 1, "select binding")
                presenter.dismiss(animated: false)
                precondition(!window.isVisible && !NSApp.isActive)
            }
        }
        if previews.count == 2, let path = ProcessInfo.processInfo.environment["ASKY_SELECT_IMAGES"] {
            let image = bitmap(HStack(spacing: 0) {
                ForEach(previews.indices, id: \.self) { Image(decorative: previews[$0].cgImage!, scale: 2) }
            }, scheme)
            try write(image, scheme == .dark ? "select-overview-dark" : "select-overview-light", URL(filePath: path))
        }
    }

    private static func snapshot(_ content: some View, width: CGFloat, delay: Int = 60) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: content)
        let size = NSSize(width: width, height: ceil(host.fittingSize.height))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        try await Task.sleep(for: .milliseconds(delay))
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive)
        return pixels(host)
    }

    private static func export(_ tab: DSStorybook.Tab, settingsPage: DSStorybook.SettingsPage = .components, metrics: Bool, name: String, output: URL) async throws {
        let width: CGFloat = settingsPage == .blocks ? 1600 : 1320
        let content = DSStorybook(tab: tab, settingsPage: settingsPage, metrics: metrics, exporting: true)
            .frame(width: width).fixedSize(horizontal: false, vertical: true)
            .environment(\.displayScale, 2).environment(\.colorScheme, .light)
        let bitmap = try await snapshot(content, width: width, delay: 250)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appending(path: name + "@2x.png"))
        print("Exported \(name) \(bitmap.pixelsWide)×\(bitmap.pixelsHigh)")
    }

    /// The gallery must never issue a request, including while waiting for native views to settle.
    private final class OfflineProtocol: URLProtocol, @unchecked Sendable {
        static let requests = OSAllocatedUnfairLock(initialState: 0)

        override class func canInit(with request: URLRequest) -> Bool {
            ["http", "https"].contains(request.url?.scheme ?? "")
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.requests.withLock { $0 += 1 }
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }

    // As with the recorder, compose the actual child surface at its measured screen offset.
    private static func compositeForm(_ panel: FormPopoverPanel, over window: NSWindow) async throws -> NSBitmapImageRep {
        precondition(!window.isVisible && !panel.isVisible && !NSApp.isActive)
        let host = window.contentView!, surface = panel.contentView!
        let frame = host.convert(window.convertFromScreen(panel.frame), from: nil)
        surface.appearance = panel.effectiveAppearance
        panel.contentView = nil
        host.addSubview(surface, positioned: .above, relativeTo: nil)
        surface.frame = frame
        defer {
            surface.removeFromSuperview()
            panel.contentView = surface
        }
        try await flush(host, delay: 150)
        check(surface.frame == frame, "Child changed size during composition")
        return try OffscreenWindowRenderer.capture(window)
    }

    private static func exerciseFormPanels(_ host: NSView, samples: DSLauncherSamples) async throws {
        let owner = host.window!, screen = NSScreen.main!.visibleFrame
        func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { views($0) } }
        func frame(_ view: NSView) -> CGRect { host.convert(view.bounds, from: view) }
        let fields = views(host).compactMap { $0 as? ChatFormControlMarker.MarkerView }
        let watched = ["value-姓名", "value-分组", "chat-form-picker-date", "value-文件路径"]
        let controls = fields.filter { watched.contains($0.identifier?.rawValue ?? "") }
        check(watched.allSatisfy { id in controls.filter { $0.identifier?.rawValue == id }.count == 4 }, "Missing form geometry")
        let pickers = fields.filter { $0.identifier?.rawValue.hasPrefix("chat-form-picker-") == true }
        let kinds = ["date", "date", "time", "time-3", "duration", "duration-1", "datetime", "date_range", "time_range", "datetime_range"]
        let choices = views(host).compactMap { $0 as? SettingsChoiceAnchorView }.filter { $0.itemTitles == ["设计", "产品", "工程"] }
        check(choices.count == 4, "Missing form Select")
        for dark in [false, true] {
            let triggers = pickers.filter { (frame($0).midX > host.bounds.midX) == dark }
            check(triggers.map { $0.identifier!.rawValue }.sorted() == kinds.map { "chat-form-picker-" + $0 }.sorted(),
                  "Missing temporal fields \(triggers.map { $0.identifier!.rawValue })")
            let selects = choices.filter { (frame($0).midX > host.bounds.midX) == dark }
            for anchor in (triggers as [NSView]) + selects {
                let local = anchor.convert(anchor.bounds, to: nil)
                let name = anchor.identifier?.rawValue ?? "select"
                // Keep each fixture on the same display even when the export is taller than the screen.
                owner.setFrameOrigin(CGPoint(x: screen.midX - local.midX, y: screen.minY + 405 - local.minY))
                try await flush(host)
                let trigger = owner.convertToScreen(local)
                let before = controls.map(frame)
                let resting = frame(anchor)
                if let choice = anchor as? SettingsChoiceAnchorView { choice.openMenu() }
                else { (anchor as? ChatFormControlMarker.MarkerView)?.trigger?() }
                try await flush(host, delay: 185)
                guard let child = owner.childWindows?.first as? FormPopoverPanel, let root = child.contentView else {
                    failures.append("Missing panel \(name) \(trigger)")
                    continue
                }
                try await flush(root)
                let panel = child.frame
                check(owner.childWindows?.count == 1 && child.parent === owner && !child.canBecomeKey &&
                      !child.canBecomeMain && child.styleMask.contains(.nonactivatingPanel), "Child ownership \(name)")
                check(child.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (dark ? .darkAqua : .aqua), "Scheme \(name)")
                check(trigger.minY - panel.maxY == 6 && panel.minX == trigger.minX, "\(name) anchor \(trigger) → \(panel)")
                check(controls.map(frame) == before && frame(anchor) == resting, "\(name) moved the form")
                if let choice = anchor as? SettingsChoiceAnchorView {
                    check(panel.width == choice.bounds.width && panel.height >= 3 * DSLauncherSizing.fieldOption, "Select clipped")
                    SettingsChoicePresenter.shared.dismiss(animated: false)
                } else {
                    let content = views(root).first { $0.identifier?.rawValue == "form-picker-overlay" }
                    check(content?.bounds.size == panel.size, "\(name) compressed \(String(describing: content?.bounds)) → \(panel)")
                    for cell in views(root) where cell.identifier?.rawValue.hasPrefix("chat-form-day-") == true {
                        let rect = cell.convert(cell.bounds, to: nil)
                        check(rect.size == CGSize(width: 32, height: 32) && root.bounds.contains(rect), "\(name) day \(rect)")
                    }
                    if name == "chat-form-picker-date" {
                        check(panel.size == CGSize(width: 276, height: 308), "Calendar size")
                    }
                    let key = String(name.dropFirst("chat-form-picker-".count))
                    if key == "date" || key == "date_range" {
                        let id = dark ? "chat-form-day-2026-12-28" : "chat-form-day-2026-12-29"
                        let day = views(root).first { $0.identifier?.rawValue == id } as? ChatFormControlMarker.MarkerView
                        day?.trigger?()
                        check(samples.values[key]?.hasPrefix(dark ? "2026-12-28" : "2026-12-29") == true,
                              "\(key) selection \(String(describing: samples.values[key]))")
                        check((child.parent == nil) == (key == "date"), "\(key) selection lifetime")
                    } else {
                        let unit = key.hasPrefix("duration") ? "second" : "minute"
                        let number = dark ? 32 : 31
                        let cell = views(root).first { $0.identifier?.rawValue == "chat-form-unit-\(unit)-\(number)" }
                        check(cell?.accessibilityPerformPress() == true && samples.values[key]?.contains(String(number)) == true,
                              "\(key) selection \(String(describing: samples.values[key]))")
                        check(child.parent === owner, "\(key) closed before multi-part editing finished")
                    }
                    FormPickerOverlayController.active?.dismiss(animated: false)
                }
                try await flush(host)
                check(child.parent == nil && child.contentView == nil && (owner.childWindows ?? []).isEmpty, "Orphan \(name)")
                check(controls.map(frame) == before && frame(anchor) == resting, "\(name) moved on close")
                print("Form panel dark=\(dark) \(name) trigger=\(resting) size=\(panel.size) Δfields=0")
            }
        }
    }

    private static func launcherForms(output: URL) async throws -> NSBitmapImageRep {
        check(ChatFormDatePopover.preferredSize == CGSize(width: 276, height: 308), "Calendar initial size")
        let display = CGRect(x: -1200, y: 40, width: 1200, height: 900)
        for y in stride(from: CGFloat(40), through: 890, by: 0.5) {
            let trigger = CGRect(x: -600, y: y, width: 164, height: 32)
            let panel = FormPopoverPanel.placement(trigger: trigger, size: ChatFormDatePopover.preferredSize, screen: display)
            check(panel.minX == trigger.minX && panel.size == CGSize(width: 276, height: 308) &&
                  (y >= 354 ? trigger.minY - panel.maxY == 6 : panel.minY - trigger.maxY == 6), "Screen edge \(y)")
        }
        let type = DSLauncherType.form
        check(type.size == 14 && type.lineHeight == 22 && type.weight == .regular, "Launcher form type")
        let size = CGSize(width: 1050, height: 780)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let screen = NSScreen.main!.visibleFrame
        window.setFrameOrigin(CGPoint(x: screen.midX - size.width / 2, y: screen.minY + 30))
        // Deliberately oppose the host appearance to the canvas.
        window.appearance = NSAppearance(named: .aqua)
        let presenter = SettingsChoicePresenter.shared
        var viewport: NSBitmapImageRep?
        for glass in [false, true] {
            let host = NSHostingView(rootView: DSStorybook(tab: .launcher, appearance: .dark, glass: glass, scene: .forms)
                .frame(width: size.width, height: size.height).environment(\.displayScale, 2))
            let scene = Scene(frame: CGRect(origin: .zero, size: size))
            scene.wantsLayer = true
            window.contentView = scene
            host.frame = scene.bounds
            scene.addSubview(host)
            try await flush(host, delay: 300)
            func views(_ parent: NSView) -> [NSView] { [parent] + parent.subviews.flatMap { views($0) } }
            func frame(_ view: NSView) -> CGRect { host.convert(view.bounds, from: view) }
            func marker(_ id: String) -> ChatFormControlMarker.MarkerView? {
                views(host).compactMap { $0 as? ChatFormControlMarker.MarkerView }
                    .filter { $0.identifier?.rawValue == id }.min { frame($0).minY < frame($1).minY }
            }
            let idle = try OffscreenWindowRenderer.capture(window)
            let bottom = idle.pixelsHigh - 1
            for x in [20, idle.pixelsWide - 20] {
                for y in (bottom - 130)...bottom {
                    check(abs(idle.colorAt(x: x, y: y)!.brightnessComponent -
                              idle.colorAt(x: x, y: bottom - 140)!.brightnessComponent) < 0.01, "Gallery bottom fade")
                }
            }
            if glass { viewport = idle }
            guard let trigger = views(host).compactMap({ $0 as? SettingsChoiceAnchorView })
                .filter({ $0.itemTitles == ["设计", "产品", "工程"] }).min(by: { frame($0).minY < frame($1).minY })
            else { throw CocoaError(.coderValueNotFound) }
            trigger.openMenu()
            try await flush(host, delay: 400)
            guard let overlay = presenter.activeOverlay else { throw CocoaError(.coderValueNotFound) }
            let model = overlay.model
            let rect = model.placement.menuRect
            check(model.previewScheme == .dark && model.glassOverride == glass &&
                  overlay.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, "Launcher select theme")
            check(rect.minX == model.triggerRect.minX && rect.width == model.triggerRect.width &&
                  rect.minY - model.triggerRect.maxY == 6, "Launcher select anchor")
            guard let select = overlay.window as? FormPopoverPanel, select.parent === window else {
                throw CocoaError(.coderValueNotFound)
            }
            let menu = try await compositeForm(select, over: window)
            let luminance = menu.colorAt(x: Int(rect.midX * 2), y: Int((rect.maxY - 20) * 2))!
                .usingColorSpace(.sRGB)!.brightnessComponent
            check(luminance < 0.5, "Dark select pixels \(luminance)")
            print("Dark select glass=\(glass) brightness=\(luminance) rect=\(rect)")
            if glass { try write(menu, "04-launcher-dark-select-popover", output) }
            presenter.dismiss(animated: false)
            try await flush(host)
            guard let date = marker("chat-form-picker-date"), let open = date.trigger else {
                throw CocoaError(.coderValueNotFound)
            }
            let resting = frame(date)
            open()
            try await flush(host, delay: 400)
            guard let child = window.childWindows?.first as? FormPopoverPanel,
                  let root = child.contentView, let shell = FormPickerOverlayController.active?.shell.view else {
                throw CocoaError(.coderValueNotFound)
            }
            root.layoutSubtreeIfNeeded()
            let field = frame(date), panel = host.convert(window.convertFromScreen(child.frame), from: nil)
            check(field == resting && panel.minX == field.minX && panel.minY - field.maxY == 6 &&
                  panel.size == CGSize(width: 276, height: 308) && panel.maxY > frame(shell).maxY &&
                  child.parent === window && child.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
                  "Calendar anchor \(field) → \(panel), shell \(frame(shell))")
            if !glass {
                check((root as? LegacySurfaceContainerView)?.effectView.blendingMode == .behindWindow, "Legacy calendar")
            }
            let cells = views(root).filter { $0.identifier?.rawValue.hasPrefix("chat-form-day-") == true }.map {
                host.convert(window.convertFromScreen(child.convertToScreen($0.convert($0.bounds, to: nil))), from: nil)
            }
            let rows = Set(cells.map { $0.minY - panel.minY }).sorted()
            check(cells.count == 31 && cells.allSatisfy { panel.contains($0) && $0.size == CGSize(width: 32, height: 32) },
                  "December day cells \(cells)")
            check(rows.first == 82 && zip(rows, rows.dropFirst()).allSatisfy { $1 - $0 == 36 } &&
                  cells.map(\.minX).min() == panel.minX + 14 && cells.map(\.maxX).max() == panel.maxX - 14,
                  "Calendar padding and row pitch \(rows)")
            print("Calendar glass=\(glass) resting=\(resting) trigger=\(field) panel=\(panel) rows=\(rows)")
            if glass {
                let capture = try await compositeForm(child, over: window)
                try write(capture, "05-launcher-dark-date-popover", output)
            }
            FormPickerOverlayController.active?.dismiss(animated: false)
            try await flush(host)
            check(frame(date) == resting && (window.childWindows ?? []).isEmpty, "Calendar dismissal moved the form")
            open()
            try await flush(host)
            if let clip = date.enclosingScrollView?.contentView {
                NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
                check((window.childWindows ?? []).isEmpty, "Scroll dismissal")
            }
            FormPickerOverlayController.active?.dismiss(animated: false)
        }
        // A light canvas inside a dark host must override AppKit, even after a screen-edge flip.
        let light = NSHostingView(rootView: DSStorybook(tab: .launcher, appearance: .light, scene: .forms)
            .frame(width: size.width, height: size.height))
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = light
        try await flush(light, delay: 220)
        func dateMarker(_ view: NSView) -> ChatFormControlMarker.MarkerView? {
            if view.identifier?.rawValue == "chat-form-picker-date" { return view as? ChatFormControlMarker.MarkerView }
            return view.subviews.compactMap(dateMarker).first
        }
        guard let date = dateMarker(light), let open = date.trigger else { throw CocoaError(.coderValueNotFound) }
        let slot = date.convert(date.bounds, to: nil)
        window.setFrameOrigin(CGPoint(x: screen.midX - slot.midX, y: screen.minY + 280 - slot.minY))
        try await flush(light)
        open()
        try await flush(light)
        weak var released: NSWindow?
        released = window.childWindows?.first
        let field = window.convertToScreen(slot)
        check(released?.frame.minY == field.maxY + 6 && released?.frame.minX == field.minX &&
              released?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua, "Light screen-edge flip")
        window.close()
        try await flush(light)
        check((window.childWindows ?? []).isEmpty && released == nil, "Closed parent retained calendar")
        guard let viewport else { throw CocoaError(.coderValueNotFound) }
        return viewport
    }

    private static func write(_ image: NSBitmapImageRep, _ name: String, _ output: URL) throws {
        try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: name + "@2x.png"))
    }

    private static func checkFormPixels(_ host: NSView, _ image: NSBitmapImageRep, viewport: NSBitmapImageRep, samples: DSLauncherSamples)
        async throws -> NSBitmapImageRep {
        var frames: [String: [CGRect]] = [:]
        func collect(_ view: NSView) {
            if let marker = view as? ChatFormControlMarker.MarkerView, let id = marker.identifier?.rawValue {
                frames[id, default: []].append(host.convert(marker.bounds, from: marker))
            }
            for child in view.subviews { collect(child) }
        }
        collect(host)
        func rgb(_ x: CGFloat, _ y: CGFloat) -> [Int] {
            let pixel = image.colorAt(x: Int((x * 2).rounded()), y: Int((y * 2).rounded()))!.usingColorSpace(.sRGB)!
            return [pixel.redComponent, pixel.greenComponent, pixel.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        func textInk(_ rect: CGRect, dark: Bool) -> (center: CGFloat, color: [Int]) {
            let rows = Int(rect.minY * 2)..<Int(rect.maxY * 2)
            let columns = Int(rect.minX * 2)..<Int(rect.maxX * 2)
            var ink = [Int](), peak = dark ? [0, 0, 0] : [255, 255, 255]
            for y in rows {
                for x in columns {
                    let pixel = rgb(CGFloat(x) / 2, CGFloat(y) / 2)
                    if dark ? pixel[1] > 105 : pixel[1] < 165 { ink.append(y) }
                    if dark ? pixel[1] > peak[1] : pixel[1] < peak[1] { peak = pixel }
                }
            }
            return (CGFloat((ink.first ?? 0) + (ink.last ?? 0) + 1) / 4, peak)
        }
        for dark in [false, true] {
            func column(_ key: String) -> [CGRect] {
                (frames[key] ?? []).filter { ($0.midX > host.bounds.midX) == dark }.sorted { $0.midY < $1.midY }
            }
            for index in 0..<2 {
                let stacked = index == 1
                var fills = [[Int]](), strokes = [[Int]](), colors = [[Int]]()
                var controlX: CGFloat?, labelX: CGFloat?
                for title in ["姓名", "分组", "日期", "文件路径"] + (stacked ? ["内容"] : []) {
                    let boxes = column(title == "日期" ? "chat-form-picker-date" : "value-" + title)
                    guard let box = title == "内容" ? boxes.first : (stacked ? boxes.last : boxes.first),
                          let label = column("label-" + title).min(by: {
                              abs($0.midY - box.minY) < abs($1.midY - box.minY)
                          }) else { failures.append("Missing Launcher field \(title)"); continue }
                    let prefix = "Launcher dark=\(dark) stacked=\(stacked) \(title)"
                    let ink = bitmap(LauncherFormLabel(title).fixedSize(), dark ? .dark : .light)
                    check(abs(label.height - 22) <= 0.5 && abs(label.width * 2 - CGFloat(ink.pixelsWide)) <= 2,
                          "\(prefix) label size \(label)")
                    let rendered = textInk(label, dark: dark)
                    colors.append(rendered.color)
                    check(abs(rendered.center - label.midY) <= 1, "\(prefix) label ink \(rendered.center - label.midY)")
                    if stacked {
                        check(abs(label.minX - box.minX) <= 0.5 && abs(box.minY - label.maxY - 6) <= 0.5 &&
                              abs(box.width - 308) <= 0.5, "\(prefix) stacked label \(label) \(box)")
                    } else {
                        check(abs(label.midY - box.midY) <= 0.5 && label.maxX < box.minX &&
                              abs(label.minX - (labelX ?? label.minX)) <= 0.5, "\(prefix) side label \(label) \(box)")
                    }
                    labelX = label.minX
                    if title != "内容" {
                        check(abs(box.minX - (controlX ?? box.minX)) <= 0.5 && box.height == 32, "\(prefix) field \(box)")
                        controlX = box.minX
                    }
                    let fill = rgb(box.minX + 4, box.midY)
                    let stroke = rgb(box.minX, box.midY)
                    check(stroke != fill && rgb(box.minX + 0.5, box.midY) == stroke &&
                          rgb(box.minX + 1, box.midY) == fill, "\(prefix) 1 pt inner stroke")
                    fills.append(fill)
                    strokes.append(stroke)
                }
                for c in 0..<3 {
                    let channel = fills.map { $0[c] }
                    check((channel.max() ?? 0) - (channel.min() ?? 0) <= 1, "Field RGB \(fills)")
                }
                // Translucent ink can round one RGB step differently on the fixed and scrolling backdrops.
                for c in 0..<3 {
                    let channel = colors.map { $0[c] }
                    check((channel.max() ?? 0) - (channel.min() ?? 0) <= 1, "Label colors \(colors)")
                }
                check(Set(strokes).count == 1, "Field border RGB \(strokes)")
                print("Forms dark=\(dark) stacked=\(stacked) fills=\(fills) borders=\(strokes) labels=\(colors)")
                let boxes = column("launcher-check"), labels = column("launcher-check-title")
                guard boxes.count == 2, labels.count == 2 else { failures.append("Missing checkbox"); continue }
                let box = boxes[index], label = labels[index]
                check(box.width == 16 && label.height == 22 && label.minX - box.maxX == 8 &&
                      box.midY == label.midY && box.minX == controlX, "Checkbox \(box) \(label)")
                let checkbox = textInk(label, dark: dark)
                check(checkbox.color == colors.first, "Checkbox and field labels must match in \(dark ? "dark" : "light") mode")
                let delta = checkbox.center - box.midY
                check(abs(delta) <= 0.75, "Checkbox optical center \(delta)")
                check(abs(rgb(box.minX, box.midY)[1] - rgb(box.minX - 2, box.midY)[1]) > 35, "Checkbox stroke")
                print("Checkbox optical center \(delta) pt")
            }
        }
        try await exerciseFormPanels(host, samples: samples)

        // Append two native crops to the export only. Never insert a zoom into the live gallery.
        guard let box = frames["launcher-check"]?.filter({ $0.minX > host.bounds.midX }).min(by: { $0.minY < $1.minY }),
              let detail = image.cgImage?.cropping(to: CGRect(x: box.minX * 2 - 40, y: box.midY * 2 - 39,
                                                              width: 275, height: 90)),
              let bottom = viewport.cgImage?.cropping(to: CGRect(x: 0, y: viewport.pixelsHigh - 360,
                                                                 width: viewport.pixelsWide, height: 360)),
              let context = CGContext(data: nil, width: image.pixelsWide, height: image.pixelsHigh + 360,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        context.draw(image.cgImage!, in: CGRect(x: 0, y: 360, width: image.pixelsWide, height: image.pixelsHigh))
        context.draw(bottom, in: CGRect(x: 1100, y: 0, width: bottom.width, height: bottom.height))
        context.interpolationQuality = .none
        context.draw(detail, in: CGRect(x: 0, y: 0, width: 1100, height: 360))
        let sheet = NSBitmapImageRep(cgImage: context.makeImage()!)
        sheet.size = CGSize(width: CGFloat(sheet.pixelsWide) / 2, height: CGFloat(sheet.pixelsHigh) / 2)
        return sheet
    }

    private static func launcherListGeometry(_ scheme: ColorScheme) {
        check(LauncherLayout.inputHeight == 64 && LauncherLayout.rowHeight == 40 &&
              LauncherLayout.rowSpacing == 0 && LauncherLayout.rowCornerRadius == 8, "Launcher bar and row")
        check(LauncherLayout.rowIconSize == 22 && LauncherLayout.rowIconSpacing == 8 && LauncherLayout.searchIconSize == 20 &&
              LauncherLayout.iconSpacing == 10 && DSLauncherSizing.contentRailInset == 18, "Launcher rail")
        let topGap = DSLauncherSizing.sectionTopGap, bottomGap = DSLauncherSizing.sectionToFirstRowGap
        let iconInset = (LauncherLayout.rowHeight - LauncherLayout.rowIconSize) / 2
        check(DSLauncherSizing.firstSectionTopGap == 6 && topGap == 19 &&
              bottomGap == 3 && DSLauncherType.section.size == 12, "Launcher sections")
        check(topGap > bottomGap && topGap > bottomGap + iconInset,
              "The previous selection must be farther away than the next unselected icon")

        // Subtract the glyph's own side bearing so the check measures the text origin.
        func firstInk(_ image: NSBitmapImageRep) -> Int {
            (0..<image.pixelsWide).first { x in
                (0..<image.pixelsHigh).contains { y in (image.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 }
            } ?? -1
        }
        let title = "APP 应用"
        let label = bitmap(DSLabel(title).dsTextStyle(.sectionHeader, color: DSColor.Text.secondary)
            .fixedSize(), scheme)
        let result = SearchResult(source: .keyword, target: .init(kind: "url", identifier: "https://google.com"),
                                  title: "Google", actions: [])
        for width in [DSLauncherSizing.width, DSLauncherSizing.list] {
            let row = bitmap(ResultRow(result: result, selected: false, keyword: "go", commandTag: "go",
                                       category: .command)
                .padding(.horizontal, LauncherLayout.listHorizontalPadding).frame(width: width), scheme)
            let rowIconLeft = firstInk(row)
            let iconRows = (0..<row.pixelsHigh).filter { y in
                (row.colorAt(x: 58, y: y)?.alphaComponent ?? 0) > 0.5
            }
            check(iconRows == Array(18..<62), "Centered 22 pt Launcher tile at 2x")
            let right = (0..<row.pixelsWide).last { x in
                (row.colorAt(x: x, y: row.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.04
            } ?? -1
            check(rowIconLeft == 36 && row.pixelsWide - right - 1 == 36 && row.pixelsHigh == 80,
                  "Launcher row edges and height at 2x \(scheme) \(width)")
            for first in [true, false] {
                let header = bitmap(DSLauncherSectionHeader(title: title, isFirst: first)
                    .padding(.horizontal, LauncherLayout.listHorizontalPadding).frame(width: width), scheme)
                let inkRows = (0..<header.pixelsHigh).filter { y in
                    (0..<180).contains { x in (header.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 }
                }
                let bottom = header.pixelsHigh - (inkRows.last ?? -1) - 1
                check((first ? 11...13 : 36...40).contains(inkRows.first ?? -1) && (5...8).contains(bottom),
                      "Launcher section visible gaps at 2x \(scheme) \(width)")
                if first, let top = inkRows.first, let last = inkRows.last {
                    let midY = LauncherLayout.inputHeight + CGFloat(top + last + 1) / 4
                    check((75...76).contains(midY), "First section ink center \(midY)")
                }
                let sectionHeaderLeft = firstInk(header) - firstInk(label)
                check(sectionHeaderLeft == rowIconLeft && header.pixelsHigh == (first ? 42 : 68),
                      "Launcher section at 2x \(scheme) \(width) delta=\(sectionHeaderLeft - rowIconLeft)")
            }
            for selectedAbove in [true, false] {
                let stack = bitmap(VStack(spacing: DSLauncherSizing.rowSpacing) {
                    ResultRow(result: result, selected: selectedAbove, keyword: "go")
                    DSLauncherSectionHeader(title: "文件文档", isFirst: false)
                    ResultRow(result: result, selected: !selectedAbove, keyword: "go")
                }.frame(width: width), scheme)
                // Sample the selection away from text. Measure title ink and both icons on the leading rail.
                let fill = (0..<stack.pixelsHigh).filter { y in
                    (stack.colorAt(x: 16, y: y)?.alphaComponent ?? 0) > 0.06
                }
                let ink = (0..<stack.pixelsHigh).filter { y in
                    (20..<60).contains { x in (stack.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.2 }
                }
                let header = ink.filter { (80..<148).contains($0) }
                guard let first = header.first, let last = header.last,
                      let above = selectedAbove ? fill.last : ink.last(where: { $0 < 80 }),
                      let below = selectedAbove ? ink.first(where: { $0 >= 148 }) : fill.first else {
                    check(false, "Missing Launcher selection, icon or section ink")
                    continue
                }
                let top = first - above - 1, bottom = below - last - 1
                check(fill.count == 80 && top > bottom &&
                      (selectedAbove ? (36...40).contains(top) : (5...8).contains(bottom)),
                      "Launcher section at 2x \(scheme) \(width) selectedAbove=\(selectedAbove) gaps=\(top)/\(bottom)")
            }
        }
    }

    private static func launcher(output: URL) async throws {
        precondition(URLProtocol.registerClass(OfflineProtocol.self))
        defer { URLProtocol.unregisterClass(OfflineProtocol.self) }
        check(DSStorybook.Tab.allCases.contains(.launcher) && DSLauncherScene.allCases.count == 7, "Launcher scenes")
        check(DSLauncherSizing.splitWidth == 1580 && DSLauncherSizing.width == 750 &&
              DSLauncherSizing.width - DSLauncherSizing.list - DSBorderWidth.regular == 477, "Launcher split")
        check(DSLauncherType.search.lineHeight == 26 && DSLauncherType.title.lineHeight == 22.5 &&
              DSLauncherType.answer.lineHeight == 44 && DSLauncherType.answerFont.fontName.contains("DINish"),
              "Launcher type")
        check(KeycapBadge.Size.compact.height == DSLauncherSizing.compactKey &&
              KeycapBadge.Size.standard.height == DSLauncherSizing.actionKey, "Launcher keycaps")
        let samples = DSLauncherSamples()
        samples.move(-1)
        check(samples.command == 0, "Launcher first")
        samples.move(100)
        samples.move(1)
        check(samples.command == samples.results.count - 1, "Launcher last")
        samples.query = "ff"
        samples.move(-1)
        check(samples.results.count == 1 && samples.command == 0, "Launcher alias")
        for scheme in [ColorScheme.light, .dark] {
            launcherListGeometry(scheme)
            func alpha(_ selected: Bool, _ hovered: Bool, disabled: Bool = false) -> CGFloat {
                let view = DSLauncherSelectionBackground(selected: selected, hovered: hovered)
                    .frame(width: 40, height: 40).disabled(disabled)
                return bitmap(view, scheme).colorAt(x: 40, y: 40)!.alphaComponent
            }
            check(abs(alpha(true, true) - 0.10) < 0.01 && alpha(true, false) == alpha(true, true)
                  && abs(alpha(false, true) - 0.04) < 0.01 && alpha(false, false) == 0
                  && alpha(true, true, disabled: true) == 0, "Launcher neutral priority \(scheme)")
            let compact = DSStorybook(tab: .launcher, appearance: scheme == .dark ? .dark : .light,
                                       glass: false, metrics: true, scene: .window)
                .frame(width: 1050, height: 760)
            _ = try await snapshot(compact, width: 1050)
        }
        for width: CGFloat in [1050, 1280, 1580] {
            let narrow = DSStorybook(tab: .launcher, glass: false, scene: .commands)
                .frame(width: width, height: 740)
            let image = try await snapshot(narrow, width: width)
            check(image.pixelsWide == Int(width * 2), "Launcher viewport \(width)")
        }
        let viewport = try await launcherForms(output: output)
        let exports: [(String, [DSLauncherScene])] = [
            ("01-launcher-window-list-split", [.window, .commands, .answers]),
            ("02-launcher-detail-grid-actions-split", [.detail, .actions]),
            ("03-launcher-forms-states-split", [.forms, .states])
        ]
        check(Set(exports.flatMap(\.1)) == Set(DSLauncherScene.allCases), "Launcher scene coverage")
        for (name, scenes) in exports {
            let gallery = DSLauncherSamples()
            let content = DSStorybook(tab: .launcher, exporting: true, exportScenes: scenes, launcher: gallery)
                .environment(\.dsActionProbe, scenes.contains(.forms) ? DSActionProbe() : nil)
                .frame(width: 1600).fixedSize(horizontal: false, vertical: true)
                .environment(\.displayScale, 2).environment(\.colorScheme, .light)
            let host = NSHostingView(rootView: content)
            let size = NSSize(width: 1600, height: ceil(host.fittingSize.height))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            var image = try OffscreenWindowRenderer.capture(window)
            if scenes.contains(.forms) { image = try await checkFormPixels(host, image, viewport: viewport, samples: gallery) }
            check(image.pixelsWide == 3200 && image.pixelsHigh >= 1600, "Launcher split export \(name)")
            try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: name + "@2x.png"))
            print("Exported \(name) \(image.pixelsWide)×\(image.pixelsHigh)")
        }
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        check(OfflineProtocol.requests.withLock { $0 } == 0, "Launcher HTTP requests")
        print("Launcher scenes=7 HTTP requests=\(OfflineProtocol.requests.withLock { $0 })")
    }

    private struct RecorderFixture: View {
        @State var commands = [
            DSCommandTableBlock.Command(id: "calendar", title: "Calendar", icon: .calendar),
            .init(id: "notes", title: "Notes", icon: .notepad, shortcut: "⌃⌥ N"),
            .init(id: "history", title: "Clipboard History", icon: .clipboard, alias: "cbbb", shortcut: "⌃⇧ V"),
            .init(id: "paste", title: "Paste Sequentially", icon: .clipboard)
        ]
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            HStack(spacing: 0) {
                DSCommandTableBlock(content: .module("Commands", $commands), record: { _, code, _, _ in
                    code == 45 ? .rejected("Notes") : .accepted
                })
                .frame(width: 460).padding(12)
                .frame(height: 280, alignment: .bottom)
                .background(DSColor.Background.grouped)
                DSCommandTableBlock(content: .module("Commands", .constant([
                    .init(id: "calendar", title: "Calendar", icon: .calendar),
                    .init(id: "notes", title: "Notes", icon: .notepad),
                    .init(id: "snippets", title: "Snippets", icon: .snippets),
                    .init(id: "apps", title: "Applications", icon: .applications)
                ])))
                    .frame(width: 460).padding(12)
                    .frame(width: 156, height: 280, alignment: .bottomLeading)
                    .background(DSColor.Background.grouped)
                    .environment(\.colorScheme, scheme == .light ? .dark : .light)
            }.frame(width: 640, height: 280).clipped()
        }
    }

    private final class Scene: NSView {
        override var isFlipped: Bool { true }
    }

    // A hidden child window has no WindowServer backdrop. Mount its live hosting view over
    // the real command table at the panel's screen offset, then render one CA layer tree.
    private static func composite(_ panel: DSHotkeyRecorderPopover, over window: NSWindow,
                                  glass: Bool) async throws -> NSBitmapImageRep {
        precondition(!window.isVisible && !panel.isVisible && !NSApp.isActive)
        let host = window.contentView!, bubble = panel.contentView!
        let frame = host.convert(window.convertFromScreen(panel.frame), from: nil)
        panel.contentView = nil
        host.addSubview(bubble, positioned: .above, relativeTo: nil)
        bubble.frame = frame
        defer {
            bubble.removeFromSuperview()
            panel.contentView = bubble
        }
        func render() async throws -> NSBitmapImageRep {
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            return try OffscreenWindowRenderer.capture(window)
        }
        let scene = try await render()
        check(bubble.window === window && bubble.frame == frame, "live panel placement")
        // Switch the substrate underneath the actual material, never the exported scene.
        let substrate = NSView(frame: frame)
        substrate.wantsLayer = true
        host.addSubview(substrate, positioned: .below, relativeTo: bubble)
        defer { substrate.removeFromSuperview() }
        let stripe = CALayer()
        stripe.frame = CGRect(x: 100, y: 0, width: frame.width - 100, height: frame.height)
        stripe.backgroundColor = NSColor.white.cgColor
        substrate.layer!.backgroundColor = NSColor.black.cgColor
        substrate.layer!.addSublayer(stripe)
        let split = try await render()
        stripe.removeFromSuperlayer()
        let black = try await render()
        func delta(_ dx: Int) -> CGFloat {
            let x = Int(frame.minX * 2) + 200 + dx, y = Int(frame.minY * 2) + 140
            func red(_ image: NSBitmapImageRep) -> CGFloat {
                image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!.redComponent
            }
            return abs(red(split) - red(black))
        }
        let far = delta(60), spread = delta(-6), outside = delta(-80)
        print("glass \(glass) Δ white=\(far), 3pt into black=\(spread), 40pt into black=\(outside)")
        if glass && !SurfaceCompatibility.supportsLiquidGlass {
            // A behind-window AppKit blur needs WindowServer on pre-26 systems.
            func backdrop(_ view: NSView) -> Bool {
                (view as? NSVisualEffectView)?.blendingMode == .behindWindow ||
                    view.subviews.contains { backdrop($0) }
            }
            check(backdrop(bubble), "missing legacy behind-window blur")
        } else if glass {
            check(far > 0.04 && far < 0.98 && spread > outside + 0.005 && spread < far,
                  "glass must transmit and blur across a high-contrast edge")
        } else {
            check(far < 0.005 && spread < 0.005, "opaque fallback transmitted background")
        }
        return scene
    }

    private static func pixels(_ view: NSView) -> NSBitmapImageRep {
        let size = view.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private static func exportRecorder(output: URL) async throws {
        let glass = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = glass }
        var captures: [NSBitmapImageRep] = []
        for (scheme, enabled) in [(ColorScheme.light, true), (.dark, true), (.light, false), (.dark, false)] {
            let probe = DSActionProbe()
            // A gallery override must win in both directions, even across the child panel boundary.
            SurfaceCompatibility.state.liquidGlassEnabled = !enabled
            let window = SettingsEditingWindow(contentRect: CGRect(x: 80, y: 90, width: 640, height: 280),
                                                styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = NSHostingView(rootView: RecorderFixture().environment(\.colorScheme, scheme)
                .environment(\.dsGlassOverride, enabled)
                .environment(\.displayScale, 2).environment(\.dsActionProbe, probe))
            let scene = Scene(frame: host.frame)
            scene.wantsLayer = true
            window.contentView = scene
            host.frame = scene.bounds
            scene.addSubview(host)
            func settle() async throws {
                try await flush(host, delay: 130)
                precondition(!window.isVisible && !NSApp.isActive)
            }
            func fields(_ view: NSView) -> [HotKeyRecorderField] {
                if let field = view as? HotKeyRecorderField { return [field] }
                return view.subviews.flatMap { fields($0) }
            }
            try await settle()
            guard let field = fields(host).first(where: { $0.label == "⌃⇧ V" }) else {
                failures.append("missing mounted shortcut")
                return
            }
            let slot = field.convert(field.bounds, to: nil)
            func mouse(_ point: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 1,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .keyDown) {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 1,
                    windowNumber: window.windowNumber, context: nil, characters: "n", charactersIgnoringModifiers: "n",
                    isARepeat: false, keyCode: code)!)
            }
            let center = CGPoint(x: slot.midX, y: slot.midY)
            check(slot.size == CGSize(width: 112, height: 28), "hotkey slot \(slot)")
            check(probe.actions["clear:Clipboard History"] == nil, "idle clear button")
            let idle = pixels(host)
            field.mouseEntered(with: mouse(center))
            try await settle()
            let hovered = pixels(host)
            let sample = host.convert(center, from: nil)
            let x = Int(sample.x * 2) + 40, y = Int(sample.y * 2)
            check(idle.colorAt(x: x, y: y) != hovered.colorAt(x: x, y: y), "hover fill missing")
            guard probe.actions["clear:Clipboard History"] != nil else {
                failures.append("hover clear missing")
                return
            }

            let click = mouse(CGPoint(x: slot.minX + 14, y: slot.midY))
            field.mouseDown(with: click)
            try await settle()
            guard let panel = field.anchoredPopover, let bubble = panel.contentView else {
                failures.append("shortcut click failed to open DSHotkeyRecorderPopover")
                return
            }
            check(!panel.isVisible && !panel.canBecomeKey && window.firstResponder === field, "non-key panel")
            check(panel.destination.title == "Clipboard History" && DSHotkeyRecorderPopover.escape == "Esc",
                  "popover footer")
            check(panel.above && abs(panel.frame.minX + 32 + panel.tipX - window.convertPoint(toScreen: center).x) < 1,
                  "arrow is not anchored to shortcut")
            key(59, [.control, .command], type: .flagsChanged)
            try await settle()
            check(panel.state.liveModifiers == ["⌃", "⌘"] && field.label == "⌃⇧ V", "live modifiers")
            bubble.layoutSubtreeIfNeeded()
            let card = pixels(host)
            check((0..<224).allSatisfy { column in
                let x = Int(sample.x * 2) - 112 + column
                return hovered.colorAt(x: x, y: y) == card.colorAt(x: x, y: y)
            }, "recorder replaced the shortcut in its row")
            let location = window.convertFromScreen(panel.frame)
            print("\(scheme) slot \(slot), panel \(location), content \(bubble.bounds)")
            check(bubble.bounds.size == CGSize(width: 376, height: 197), "panel geometry")
            check(panel.destination.glassOverride == enabled, "lost gallery glass override")
            let transparent = enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let capture = try await composite(panel, over: window, glass: transparent)
            if enabled { captures.append(capture) }
            key(45, [.control, .option])
            try await settle()
            check(panel.state.errorMessage == "Notes" && field.recording, "conflict in bubble")
            key(53)
            try await settle()
            check(field.anchoredPopover == nil && panel.contentView == nil && !field.recording && field.label == "⌃⇧ V", "Escape")
            field.mouseDown(with: mouse(center))
            try await settle()
            check(field.anchoredPopover != nil, "reopen before outside click")
            window.sendEvent(mouse(.zero))
            try await settle()
            check(field.anchoredPopover == nil && !field.recording, "outside click")
            field.mouseDown(with: mouse(CGPoint(x: slot.maxX - 14, y: slot.midY)))
            try await settle()
            check(field.label.isEmpty && field.anchoredPopover == nil && !field.recording &&
                  probe.actions["clear:Clipboard History"] == nil, "clear to Add Hotkey")
            field.mouseDown(with: click)
            try await settle()
            check(field.anchoredPopover != nil, "Add Hotkey opens panel")
            key(53)
            try await settle()
            let standalone = NSHostingView(rootView: DSHotKeyField(value: .constant("⇧ Q"), reset: {})
                .environment(\.colorScheme, scheme))
            window.contentView = standalone
            try await settle()
            guard let form = fields(standalone).first else { failures.append("no form recorder"); continue }
            form.mouseDown(with: mouse(form.convert(CGPoint(x: 8, y: 8), to: nil)))
            check(form.anchoredPopover?.destination.title == "Hotkey" && window.firstResponder === form,
                  "standalone form popover")
            try await flush(standalone)
            key(53)
            try await flush(standalone)
        }
        let image = bitmap(HStack(spacing: 0) {
            ForEach(captures.indices, id: \.self) { Image(decorative: captures[$0].cgImage!, scale: 2) }
        }, .light)
        try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: "05-storybook-hotkey-popover@2x.png"))
        print("Exported popover \(image.pixelsWide)×\(image.pixelsHigh)")
    }

    /// Register before mounting the first AI pane. Fail closed on URL-loading
    /// requests, including those started by an implicit image/metadata loader.
    private final class NetworkTrap: URLProtocol, @unchecked Sendable {
        static let requests = OSAllocatedUnfairLock(initialState: 0)
        override class func canInit(with request: URLRequest) -> Bool {
            guard let scheme = request.url?.scheme?.lowercased(),
                  ["http", "https", "ws", "wss"].contains(scheme) else { return false }
            requests.withLock { $0 += 1 }
            return true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private static func aiCapture(_ view: some View, rows: Int = 1) async throws -> NSBitmapImageRep {
        let size = CGSize(width: 1280, height: 728 * rows)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(\.displayScale, 2))
        window.contentView = host
        try await flush(host, delay: 200)
        let shells = descendants(host).compactMap { $0 as? NSVisualEffectView }
            .filter { $0.material == .hudWindow && $0.blendingMode == .behindWindow &&
                $0.bounds.size == CGSize(width: 560, height: 680) }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency &&
            !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            check(shells.count == 2 * rows, "AI shell count \(shells.count) for \(rows) rows")
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                check(shells.filter { $0.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance }.count == rows,
                      "AI native appearance \(appearance)")
            }
        }
        let bitmap = try OffscreenWindowRenderer.capture(window)
        check(bitmap.pixelsWide == 2560 && bitmap.pixelsHigh == 1456 * rows, "AI 1:1 @2x")
        precondition(!window.isVisible && !NSApp.isActive)
        return bitmap
    }

    private static func aiReplay(_ scheme: ColorScheme) async throws {
        let state = DSAIPreviewState(.messages)
        state.toggleReplay()
        let view = AgentView(model: scheme == .light ? state.light : state.dark)
            .frame(width: 560, height: 680)
            .background(DSColor.Background.grouped)
            .environment(\.colorScheme, scheme)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 680),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await flush(host)
        func first() -> ChatSelectableTextView? {
            descendants(host).compactMap { $0 as? ChatSelectableTextView }.first { $0.string.hasPrefix("周") && $0.string != DSAIFixtures.prompt }
        }
        guard let original = first() else { failures.append("missing AI reply text"); return }
        check(original.usesStreamingArrow, "AI streaming cursor")
        original.setSelectedRange(NSRange(location: 0, length: 1))
        let center = Int(original.convert(original.bounds, to: host).midY * 2)
        func gutter() -> [Int] {
            let bitmap = pixels(host)
            var channels = [Int]()
            for x in stride(from: 940, to: 1060, by: 5) {
                for y in (center - 3)...(center + 3) {
                    let c = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    channels += [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
                }
            }
            return channels
        }
        let baseline = gutter()
        var delta = 0
        while state.streaming {
            let prefix = state.reply
            state.advance()
            check(state.reply.hasPrefix(prefix), "reply prefix")
            try await flush(host, delay: 5)
            check(first() === original && original.selectedRange() == NSRange(location: 0, length: 1),
                  "AI selection at offset \(state.progress) in \(scheme)")
            check(original.usesStreamingArrow == state.streaming, "AI cursor at \(state.progress)")
            let frame = gutter()
            delta = max(delta, zip(baseline, frame).map { abs($0 - $1) }.max() ?? 0)
        }
        check(first() === original && original.selectedRange() == NSRange(location: 0, length: 1),
              "AI stable host and selection \(scheme)")
        check(!state.playing && delta == 0, "AI stream gutter \(scheme): \(delta)/255")
        print("AI replay \(scheme) \(state.progress) characters, blank channel delta \(delta)/255")
    }

    private static func aiComposerGrowth(_ scheme: ColorScheme, output: URL) async throws {
        let data = DSAIConversation(.window)
        let window = AgentWindowController.makeWindow(model: data)
        defer { window.close() }
        let shell = HeightSamples()
        let host = NSHostingView(rootView: Composer(model: data, showingReasoningMenu: .constant(false),
                                                    compactState: ComposerCompactState())
            .onGeometryChange(for: CGFloat.self) { $0.size.height - AgentLayout.composerBottomPadding }
                action: { shell.values.append($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom))
        let surface = AgentWindowController.makeSurface(host, size: window.contentLayoutRect.size)
        window.contentView = surface
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        try await flush(surface, delay: 500)
        guard let editor = data.composerCapabilityEditor.editor, let scroll = editor.enclosingScrollView,
              let shiftReturn = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift,
                  timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\r",
                  charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else {
            failures.append("missing AI growth fixture")
            return
        }
        window.makeFirstResponder(editor)
        let clip = scroll.contentView
        @MainActor final class Trace {
            var samples = [[CGFloat]]()
            var event = 0
        }
        let trace = Trace()
        let sample: @MainActor () -> Void = {
            trace.samples.append([CGFloat(trace.event), shell.values.last ?? 0, clip.bounds.height, editor.frame.height,
                            clip.bounds.minY, editor.visibleRect.minY, editor.textContainerOrigin.y])
        }
        // Include synchronous edits and every clip change, even between two display frames.
        let token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                           object: clip, queue: .main) { _ in
            MainActor.assumeIsolated { sample() }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        func advance(_ count: Int) async throws {
            trace.event += 1
            sample()
            for _ in 0..<count {
                surface.layoutSubtreeIfNeeded()
                sample()
                try await Task.sleep(for: .milliseconds(7))
            }
        }
        try await advance(2)
        for line in 1...11 {
            editor.insertText("第\(line)行", replacementRange: editor.selectedRange())
            try await advance(3)
            editor.setMarkedText("han", selectedRange: NSRange(location: 3, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            try await advance(3)
            editor.insertText("汉", replacementRange: editor.markedRange())
            try await advance(2)
            if line == 2 {
                for _ in 0..<36 {
                    editor.insertText("文", replacementRange: editor.selectedRange())
                    try await advance(1)
                }
                check(editor.naturalContentHeight() == 86, "AI natural wrap")
            }
            if line.isMultiple(of: 2) { editor.keyDown(with: shiftReturn) }
            else { editor.insertNewline(nil) }
            try await advance(line.isMultiple(of: 2) ? 3 : 42)
            check(editor.string.hasSuffix("\n") && !editor.isCompact, "AI trailing newline \(line)")
        }
        try await advance(45)
        let samples = trace.samples
        let rows = samples.map { $0.map { String(Double($0)) }.joined(separator: ",") }
        try (["event,shell,clip,document,offset,visibleY,textInset"] + rows).joined(separator: "\n")
            .write(to: output.appending(path: "growth-\(scheme).csv"), atomically: true, encoding: .utf8)
        func drop(_ values: [CGFloat]) -> CGFloat {
            zip(values, values.dropFirst()).reduce(0) { max($0, $1.0 - $1.1) }
        }
        let heights = [drop(shell.values), drop(samples.map { $0[2] }), drop(samples.map { $0[3] })]
        let offsets = [drop(samples.map { $0[4] }), drop(samples.map { $0[5] })]
        print("AI growth \(scheme) samples=\(samples.count) shellFrames=\(shell.values.count) maxDrop=\(heights) scrollDrop=\(offsets) final=\(samples.last!)")
        check(heights.allSatisfy { $0 == 0 } && offsets.allSatisfy { $0 == 0 }, "AI growth reversed")
        check(samples.allSatisfy { $0[6] == 7 && ($0[2] >= 200 || ($0[4] == 0 && $0[5] == 0)) },
              "AI early scroll or baseline shift")
        check(shell.values.first == 48 && shell.values.last == 260 && clip.bounds.height == 200 &&
              editor.frame.height == 336 && clip.bounds.minY > 110, "AI growth endpoints")
    }

    private static func aiComposerStates(_ scheme: ColorScheme, output: URL) async throws {
        let data = DSAIConversation(.window)
        let window = AgentWindowController.makeWindow(model: data)
        defer { window.close() }
        let state = ComposerCompactState()
        let host = NSHostingView(rootView: Composer(model: data, showingReasoningMenu: .constant(false), compactState: state)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom))
        let surface = AgentWindowController.makeSurface(host, size: window.contentLayoutRect.size)
        window.contentView = surface
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        try await flush(surface, delay: 500)
        guard let editor = data.composerCapabilityEditor.editor, let scroll = editor.enclosingScrollView,
              let layout = editor.layoutManager, let container = editor.textContainer,
              let indicator = scroll.subviews.compactMap({ $0 as? AppKitScrollIndicatorView }).first else {
            failures.append("missing AI editor or indicator")
            return
        }
        func replace(_ text: String) {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        }
        func capture(_ name: String, lines: Int, growingFrom: CGFloat? = nil, overflow: Bool = false) async throws {
            let label = "AI composer \(scheme) \(name)"
            let expected = min(CGFloat(36 + (lines - 1) * 25), 200)
            var intermediate = 0
            for _ in 0..<24 {
                try await flush(surface, delay: 16)
                check(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller, label + " native scroller")
                if !overflow || scroll.contentSize.height < ComposerTextView.maxEditorHeight {
                    check(indicator.isHidden, label + " early thumb")
                }
                if let growingFrom {
                    let clip = scroll.contentView.bounds
                    check(editor.frame.height <= clip.height && clip.minY == 0, label + " scrolling during growth")
                    if clip.height > growingFrom && clip.height < expected { intermediate += 1 }
                }
            }
            if growingFrom != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                check(intermediate > 0, label + " skipped height transition")
            }
            scroll.flashScrollers()
            try await flush(surface)
            let frame = surface.convert(scroll.bounds, from: scroll)
            let clip = scroll.contentView.bounds
            let document = editor.frame
            check(clip.height == expected && frame.height == expected, "\(label) height \(frame)")
            check(editor.textContainerInset == NSSize(width: 8, height: 7) && container.lineFragmentPadding == 0,
                  label + " text insets")
            let image = try OffscreenWindowRenderer.capture(window)
            try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: "input-\(name)-\(scheme)@2x.png"))
            // The last 8 pt are empty text padding, shared with the fading thumb.
            let bitmap = pixels(scroll)
            let thumbPixels = (0..<bitmap.pixelsHigh).filter { y in
                (bitmap.pixelsWide - 12..<bitmap.pixelsWide - 4).contains { x in
                    (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.01
                }
            }
            print("\(label) document=\(document.height) clip=\(clip.height) y=\(clip.minY) thumbRows=\(thumbPixels.count) intermediate=\(intermediate)")
            if overflow {
                check(!indicator.isHidden && !thumbPixels.isEmpty && document.height > clip.height, label + " missing overflow")
                editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
                try await flush(surface, delay: 300)
                let top = scroll.contentView.bounds.minY
                editor.scrollRangeToVisible(editor.selectedRange())
                try await flush(surface, delay: 300)
                let bottom = scroll.contentView.bounds.minY
                check(abs(top) <= 0.5 && bottom > top, "\(label) scroll offsets \(top) to \(bottom)")
            } else {
                check(indicator.isHidden && thumbPixels.isEmpty && document.height <= clip.height && clip.minY == 0,
                      label + " false overflow")
            }
            if lines == 1 {
                check(frame.midY == 32 && ComposerTextView.lineHeight / 2 + editor.textContainerOrigin.y == clip.midY,
                      label + " baseline")
                let ink = (0..<bitmap.pixelsHigh).filter { y in
                    (0..<bitmap.pixelsWide).contains { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.15 }
                }
                if let first = ink.first, let last = ink.last {
                    check(abs(first + last + 1 - bitmap.pixelsHigh) <= 4 && first >= 12 && last < bitmap.pixelsHigh - 12,
                          "\(label) ink \(first)...\(last)")
                } else { failures.append(label + " missing text") }
                if editor.isCompact {
                    check(!editor.shouldDrawInsertionPoint, label + " caret")
                    let columns = (0..<bitmap.pixelsWide).filter { x in
                        (0..<bitmap.pixelsHigh).contains { y in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.15 }
                    }
                    if let end = columns.last {
                        let dots = columns.filter { $0 > end - 22 && !columns.contains($0 - 1) }
                        check(dots.count == 3, "\(label) expected three dots, found \(dots)")
                    }
                }
            }
        }

        replace("帮我整理一下这三份资料")
        try await capture("single", lines: 1)
        let long = "帮我整理一下这三份资料，分别概括每份资料的主要观点，并按时间顺序列出其中的重要事件。"
        replace(long)
        try await capture("wrapped", lines: 2, growingFrom: 36)
        let selection = editor.selectedRange()
        state.collapse()
        try await capture("compact", lines: 1)
        let truncated = layout.truncatedGlyphRange(inLineFragmentForGlyphAt: 0)
        check(editor.isCompact && container.maximumNumberOfLines == 1 && container.lineBreakMode == .byTruncatingTail
              && truncated.location != NSNotFound && truncated.length > 0, "AI compact missing ellipsis")
        state.expand()
        try await capture("reopened", lines: 2)
        check(editor.string == long && editor.selectedRange() == selection && container.maximumNumberOfLines == 0,
              "AI compact changed draft or selection")
        replace("帮我整理一下这三份资料\n分别概括每份资料的主要观点")
        try await capture("two", lines: 2)
        editor.insertText("\n按时间顺序列出其中的重要事件", replacementRange: editor.selectedRange())
        try await capture("three", lines: 3, growingFrom: 61)
        state.collapse()
        try await capture("compact-newline", lines: 1)
        state.expand()
        try await flush(surface, delay: 400)
        replace((1...7).map { "第\($0)行" }.joined(separator: "\n"))
        try await capture("seven", lines: 7, growingFrom: 86)
        replace((1...10).map { "第\($0)行" }.joined(separator: "\n"))
        try await capture("ten", lines: 10, overflow: true)
        replace("回到单行")
        try await capture("reset", lines: 1)
    }

    private static func aiFirstSend(_ scheme: ColorScheme, output: URL) async throws {
        let data = DSAIConversation(.window)
        let window = AgentWindowController.makeWindow(model: data)
        // Unordered windows receive no system hover tracking.
        let host = NSHostingView(rootView: AgentView(model: data).environment(\.simulatedMoreHoverID, "summary"))
        window.contentView = AgentWindowController.makeSurface(host, size: window.contentLayoutRect.size)
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        defer { window.close() }
        guard let surface = window.contentView else { throw CocoaError(.fileReadUnknown) }
        try await flush(surface, delay: 2200)
        let children = descendants(surface)
        guard let editor = children.compactMap({ $0 as? ComposerTextView }).first,
              let scroll = editor.enclosingScrollView,
              let close = children.compactMap({ $0 as? GlassPointerButton }).last else {
            failures.append("missing AI chrome")
            return
        }
        func frame(_ view: NSView) -> CGRect { surface.convert(view.bounds, from: view) }
        func save(_ name: String) throws {
            let image = try OffscreenWindowRenderer.capture(window)
            try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: "\(name)-\(scheme)@2x.png"))
        }
        func buttonFrame(_ label: String) -> CGRect {
            guard let rect = hostedButton(L10n.text(label), in: surface)?.value(forKey: "accessibilityFrame") as? NSValue else {
                failures.append("missing AI button \(label)")
                return .zero
            }
            return surface.convert(window.convertFromScreen(rect.rectValue), from: nil)
        }
        let edge = GlassWindowLayout.edgeInset
        let height = LauncherAppMenuTriggerPlaceholder.size
        let top = surface.bounds.maxY - edge - height
        let menu = buttonFrame("菜单")
        let button = frame(close)
        check(menu == CGRect(x: edge, y: top, width: height, height: height), "AI menu \(menu)")
        let buttons = children.compactMap { $0 as? GlassPointerButton }.map { frame($0) }
        check(buttons.count == 2 && buttons.allSatisfy { $0.minY == top && $0.height == height && $0.width == 48 }
              && button.maxX == surface.bounds.maxX - edge, "AI header layout \(buttons)")
        let composer = CGRect(x: edge, y: edge, width: surface.bounds.width - 2 * edge, height: 48)
        let toolbar = composer.insetBy(dx: 6, dy: 6)
        let add = children.compactMap { $0 as? SettingsMoreMenuAnchorView }.first.map(frame)
        check(add == CGRect(x: toolbar.minX, y: toolbar.minY, width: 36, height: 36), "AI add \(String(describing: add))")
        func checkPrimary(_ label: String) {
            let action = buttonFrame(label)
            check(action == CGRect(x: toolbar.maxX - 36, y: toolbar.minY, width: 36, height: 36), "AI \(label) \(action)")
            let dx = action.midX - (composer.maxX - AgentLayout.composerCornerRadius)
            let dy = action.midY - composer.midY
            check(dx == 0 && dy == 0, "AI button and composer end cap centers")
            print("AI \(scheme) \(label) \(action), capsule center delta (\(dx), \(dy))")
        }
        checkPrimary("语音输入")
        let before = frame(scroll)
        check(before.midY == edge + AgentLayout.singleLineComposerHeight / 2, "AI composer bottom \(before)")
        try save("empty")
        let sites = ["zh.wikipedia.org", "香港01", "opentherank.com"]
        let links = sites.enumerated().map { index, site in
            let url = URL(string: "https://example.invalid/ai/\(index)")!
            ChatLinkService.shared.seed(url: url, title: nil, siteName: site, markCompleted: true)
            return "[\(index + 1)](\(url.absoluteString))"
        }
        let question = "帮我整理一下这三份资料"
        data.draft = question
        try await flush(surface, delay: 350)
        checkPrimary("发送消息")
        check(frame(scroll).minY == before.minY, "AI draft moved composer")
        data.onReplay = { [weak data] in
            data?.items = [.init(id: "query", kind: .user, text: question)]
        }
        data.send()
        for _ in 0..<20 {
            try await flush(surface, delay: 16)
            check(scroll.window === window && frame(scroll).minY == before.minY, "AI first send moved composer")
        }
        check(data.items.count == 1, "first send missing")
        data.items.append(.init(id: "summary", kind: .assistant, text: """
        可以按**背景、报道和数据**分成三组。

        先看百科条目，梳理事件的时间线。\(links[0])

        再对照本地报道，补充当事人的说法。\(links[1])

        最后核对排名和统计口径。\(links[2])
        """))
        data.items.append(.init(id: "follow", kind: .user, text: "先从哪一份开始？"))
        data.items.append(.init(id: "answer", kind: .assistant, text: "建议先看时间线，再把报道和数据放到对应的日期下。"))
        try await flush(surface, delay: 600)
        let textViews = descendants(surface).compactMap { $0 as? ChatSelectableTextView }
        let badges = textViews.compactMap { $0 as? ChatSourceTextView }.filter(\.hasSourceBadges)
        check(badges.count == sites.count, "missing AI citations \(badges.count)")
        for badge in badges {
            let index = badge.string.utf16.count - 1
            guard index >= 0, let storage = badge.textStorage,
                  let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment,
                  let size = attachment.attachmentCell?.cellSize(),
                  let anchor = badge.sourceAnchor(at: index) else {
                failures.append("missing native source attachment")
                continue
            }
            let rect = window.convertFromScreen(anchor)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            guard let hit = badge.source(at: point), hit.sources.count == 1, let url = hit.sources.first else {
                failures.append("missing citation target")
                continue
            }
            var opened = [URL]()
            let original = badge.openLinkHandler
            badge.openLinkHandler = { opened.append($0); return true }
            defer { badge.openLinkHandler = original }
            check(badge.textView(badge, clickedOnLink: url, at: index) && opened == [url], "citation click")
            check(size.height == DSAISizing.citationHeight && badge.sourceAnchor(at: index) == anchor,
                  "citation geometry changed on action")
            print("AI \(scheme) citation \(size) r=\(DSRadius.AI.citation) at \(rect)")
        }
        let inset = AgentLayout.messageHorizontalInset
        let left = textViews.map { frame($0).minX }.min() ?? 0
        let right = textViews.map { frame($0).maxX }.max() ?? 0
        let margins = [left - inset, surface.bounds.width - right - inset]
        check(margins.allSatisfy { abs($0 - DSAISizing.messagePadding) < 1 }, "AI margins \(margins)")
        let delta = frame(scroll).minY - before.minY
        check(delta == 0 && scroll.window === window, "AI composer changed after reply")
        print("AI \(scheme) header \(button), editor \(before), Δy=\(delta), margins=\(margins), tags=\(badges.count)")
        let actions = ["贴表情", "回复消息", "更多操作"].map(buttonFrame)
        check(actions.allSatisfy { $0.size == CGSize(width: 28, height: 28) }, "AI message actions \(actions)")
        print("AI \(scheme) message actions \(actions)")
        // Scroll a real conversation away from its end so the production overlay
        // appears above the composer alongside the citation and hover samples.
        data.items.append(.init(id: "details", kind: .user, text: "可以给我一份核对清单吗？"))
        data.items.append(.init(id: "checklist", kind: .assistant, text: """
        1. 记录每份资料的发布日期和更新时间。
        2. 对照报道中的人物、地点和事件。
        3. 标记不同来源之间有出入的说法。
        4. 核对数据的统计范围和样本量。
        5. 给每条结论附上对应的原文链接。
        """))
        data.items.append(.init(id: "dates", kind: .user, text: "发布日期和事件日期不一致时怎么排？"))
        data.items.append(.init(id: "timeline", kind: .assistant, text: "先按事件发生的日期排序，另列一栏记录报道时间。"))
        try await flush(surface, delay: 1000)
        guard let transcript = descendants(surface).compactMap({ $0 as? NSScrollView })
            .first(where: { $0.contentSize.height > 200 }) else {
            failures.append("missing AI transcript")
            return
        }
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: transcript)
        transcript.contentView.scroll(to: .zero)
        transcript.reflectScrolledClipView(transcript.contentView)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: transcript)
        try await flush(surface, delay: 650)
        let arrow = buttonFrame("回到底部")
        check(arrow.size == CGSize(width: 32, height: 32) && arrow.midX == surface.bounds.midX &&
              arrow.minY == composer.maxY + 8, "AI return button \(arrow)")
        print("AI \(scheme) return button \(arrow)")
        try save("chat")
    }

    private static func aiNavigation() async throws {
        let probe = DSActionProbe()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: DSStorybook(tab: .ai).environment(\.dsActionProbe, probe))
        window.contentView = host
        try await flush(host, delay: 120)
        for name in DSAIScene.allCases.map(\.rawValue) + ["Light", "Dark", "Split", "switch:Metrics", "switch:Liquid Glass"] {
            guard let action = probe.actions[name] else { failures.append("AI missing " + name); continue }
            action()
            try await flush(host, delay: 100)
            let panes = descendants(host).filter { $0 is NSHostingView<AnyView> && $0.bounds.size == CGSize(width: 560, height: 680) }
            check(panes.count == (["Light", "Dark"].contains(name) ? 1 : 2), "AI pane count \(panes.count) at \(name)")
            for pane in panes {
                let rect = pane.convert(pane.bounds, to: host)
                check(host.bounds.contains(rect) && pane.visibleRect.height >= 679.5, "AI clipped \(name) \(rect)")
            }
        }
    }

    private static func aiFixtureActions() async {
        let model = DSAIConversation(.composer)
        let choices = model.modelChoices(in: model.modelCatalog)
        guard let active = model.modelCatalog.activeProfile,
              let low = active.configuration.availableEfforts.first,
              let next = choices.first(where: { $0.choiceID != active.choiceID }) else {
            failures.append("missing offline choices")
            return
        }
        model.reasoningEffort = low
        check(model.reasoningEffort == low && model.effortFeedback.direction == -1, "offline effort")
        await model.switchModel(to: next.id, name: next.configuration.modelName)
        check(model.modelCatalog.activeProfile?.choiceID == next.choiceID, "offline model switch")
        let before = model.quotes.count + model.attachments.count
        for quote in model.quotes { model.removeQuote(quote.id) }
        for image in model.attachments { model.removeAttachment(image) }
        check(before == 2 && model.quotes.isEmpty && model.attachments.isEmpty, "composer removals")
        let cards = DSAIConversation(.cards)
        if let request = cards.approvalRequests.first {
            cards.resolveConfirmation(request.id, decision: .rejected)
        } else { failures.append("missing approval") }
        check(cards.approvalRequests.isEmpty, "offline approval")
        let form = DSAIConversation(.cards, alternate: true)
        check(form.formIsActive("form") && form.submitForm("form") && !form.submitForm("form"), "offline form")
    }

    // Invoke the SwiftUI button in the hidden host. Do not synthesize system
    // input or publish the window to the WindowServer.
    private static func hostedButton(_ label: String, in view: NSView) -> NSObject? {
        var visited = Set<ObjectIdentifier>()
        func find(_ node: NSObject) -> NSObject? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            func read(_ selector: Selector) -> AnyObject? {
                guard node.responds(to: selector) else { return nil }
                return node.perform(selector)?.takeUnretainedValue()
            }
            if read(#selector(NSAccessibilityProtocol.accessibilityLabel)) as? String == label,
               read(#selector(NSAccessibilityProtocol.accessibilityRole)) as? String == NSAccessibility.Role.button.rawValue {
                return node
            }
            for child in read(#selector(NSAccessibilityProtocol.accessibilityChildren)) as? [NSObject] ?? [] {
                if let result = find(child) { return result }
            }
            for child in (node as? NSView)?.subviews ?? [] {
                if let result = find(child) { return result }
            }
            return nil
        }
        return find(view)
    }

    private static func aiComparison(_ scene: DSAIScene, name: String, alternate: Bool = false,
                                     open: Bool = false, output: URL) async throws {
        let probe = DSActionProbe()
        let gallery = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 820),
                               styleMask: .borderless, backing: .buffered, defer: false)
        gallery.isReleasedWhenClosed = false
        defer { gallery.close() }
        let host = NSHostingView(rootView: DSStorybook(tab: .ai).environment(\.dsActionProbe, probe))
        gallery.contentView = host
        try await flush(host)
        probe.actions[scene.rawValue]?()
        try await flush(host)
        func press(_ label: String, in view: NSView) {
            guard let target = hostedButton(label, in: view) else { failures.append("missing " + label); return }
            check((target as AnyObject).accessibilityPerformPress?() == true, "press " + label)
        }
        if alternate {
            press("文件与表单", in: host)
            try await flush(host)
        }
        let size = CGSize(width: 560, height: 680)
        let surfaces = descendants(host).compactMap { $0 as? FrostedSurfaceContainerView }
        guard surfaces.count == 2 else { failures.append("missing gallery surface " + name); return }
        // Capture the entire hierarchy before CARenderer takes ownership of individual pane layers.
        if scene == .messages {
            try await flush(host, delay: 350)
            let shot = try OffscreenWindowRenderer.capture(gallery)
            try shot.representation(using: .png, properties: [:])!.write(to: output.appending(path: "ai-storybook@2x.png"))
        }
        var pairs = [CGImage]()
        var choices = [CGImage]()
        for scheme in [ColorScheme.light, .dark] {
            let appearance: NSAppearance.Name = scheme == .dark ? .darkAqua : .aqua
            let data = DSAIConversation(scene, alternate: alternate)
            let window = AgentWindowController.makeWindow(model: data)
            window.appearance = NSAppearance(named: appearance)
            defer { window.close() }
            guard let reference = window.contentView as? FrostedSurfaceContainerView,
                  let pane = surfaces.first(where: {
                      $0.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance
                  }) else { failures.append("missing native pane " + name); return }
            check(window.hasShadow && window.frame.size == size && data.runtime == nil, "AgentWindow contract")
            for surface in [reference, pane] {
                check(surface.bounds.size == size && surface.layer?.cornerRadius == DSRadius.window &&
                      surface.layer?.cornerCurve == .circular, "AI corners " + name)
                try await flush(surface, delay: 160)
                let children = descendants(surface)
                check(children.contains { $0 is ComposerTextView }, "missing production editor " + name)
                if scene == .rich {
                    let texts = children.compactMap { ($0 as? ChatSelectableTextView)?.string }
                    check(texts.contains { $0.contains("events.filter") }, "missing TextKit code")
                    // Fitting tables have no scroll observer. Validate distinct TextKit cells.
                    check(["事项", "开始时间", "时长", "14:00", "30 min"].allSatisfy(texts.contains),
                          "missing native table cells \(texts)")
                }
                if open {
                    check(hostedButton("模型", in: surface) == nil, "menu opened without trigger")
                    press("思考强度", in: surface)
                    try await flush(surface, delay: 450)
                    check(hostedButton("模型", in: surface) != nil, "morph did not expand")
                }
            }
            if scene == .window { try await flush(reference, delay: 2000) }
            let a = try OffscreenWindowRenderer.capture(window)
            let b = try OffscreenWindowRenderer.capture(gallery, surface: pane)
            for image in [a, b] {
                check(image.pixelsWide == 1120 && image.pixelsHigh == 1360, "AI @2x " + name)
                pairs.append(image.cgImage!)
            }
            let lhs = descendants(reference).compactMap { $0 as? ChatSelectableTextView }
            let rhs = descendants(pane).compactMap { $0 as? ChatSelectableTextView }
            check(lhs.map(\.string) == rhs.map(\.string), "native text mismatch " + name)
            for (x, y) in zip(lhs, rhs) {
                let left = reference.convert(x.bounds, from: x)
                let right = pane.convert(y.bounds, from: y)
                check(left.equalTo(right), "text layout \(name) \(left) vs \(right)")
            }
            print("AI comparison \(name) \(scheme) native blocks=\(lhs.count)")
            if open {
                var searchFrames = [CGRect]()
                for surface in [reference, pane] {
                    press("模型", in: surface)
                    try await flush(surface, delay: 450)
                    // Hidden windows have no display link. Commit the first layout
                    // before waiting for both sets of animated rows to settle.
                    surface.displayIfNeeded()
                    CATransaction.flush()
                }
                for surface in [reference, pane] {
                    try await flush(surface, delay: 600)
                    if let field = descendants(surface).first(where: { $0 is NSTextField }) {
                        searchFrames.append(surface.convert(field.bounds, from: field))
                    } else {
                        failures.append("model search did not expand")
                    }
                    guard let owner = surface.window else { throw CocoaError(.fileReadUnknown) }
                    let list = try OffscreenWindowRenderer.capture(owner, surface: surface)
                    choices.append(list.cgImage!)
                    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: owner)
                    try await flush(surface)
                    check(hostedButton("模型", in: surface) == nil, "morph did not dismiss")
                }
                check(searchFrames.count == 2 && searchFrames[0] == searchFrames[1],
                      "model search layout mismatch \(searchFrames)")
            }
        }
        try writeComparisons(pairs, name: name, output: output)
        if open { try writeComparisons(choices, name: "10-models", output: output) }
    }

    private static func writeComparisons(_ pairs: [CGImage], name: String, output: URL) throws {
        guard pairs.count == 4 else { throw CocoaError(.fileWriteUnknown) }
        guard let canvas = CGContext(data: nil, width: 2240, height: 2720, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for (i, image) in pairs.enumerated() {
            canvas.draw(image, in: CGRect(x: i % 2 * 1120, y: (1 - i / 2) * 1360, width: 1120, height: 1360))
        }
        let result = NSBitmapImageRep(cgImage: canvas.makeImage()!)
        result.size = NSSize(width: 1120, height: 1360)
        try result.representation(using: .png, properties: [:])!.write(to: output.appending(path: name + "@2x.png"))
    }

    private static func aiGallery(output: URL) async throws {
        precondition(Keychain().isIsolated && Keychain.systemOperationCount == 0)
        precondition(URLProtocol.registerClass(NetworkTrap.self))
        defer { URLProtocol.unregisterClass(NetworkTrap.self) }
        let minimum = CGSize(width: 340, height: 320)
        let top = AppMenuPlacement.topLeading.frame(anchor: CGRect(x: 8, y: 8, width: 36, height: 36),
                                                    in: minimum, listHeight: 800, preferredWidth: AppMenuWidth.compact)
        let bottom = AppMenuPlacement.bottomLeading.frame(anchor: CGRect(x: 8, y: 276, width: 36, height: 36),
                                                          in: minimum, listHeight: 800, preferredWidth: AppMenuWidth.compact)
        let clamped = AppMenuPlacement.topLeading.frame(anchor: CGRect(x: 8, y: 8, width: 36, height: 36),
                                                        in: minimum, listHeight: 800, preferredWidth: 380)
        check(top == CGRect(x: 8, y: 8, width: 256, height: 280) && bottom == top.offsetBy(dx: 0, dy: 24)
              && clamped.width == 324 && LauncherLayout.searchableActionsMenuWidth == 350
              && LauncherMorphingAppMenu.cornerRadius == 14 && AgentMenuLayout.rowHeight == 36
              && AgentMenuLayout.padding == 6, "Application menu placement and row metrics")
        let glass = SurfaceCompatibility.state.liquidGlassEnabled
        check(DSStorybook.Tab.allCases.map(\.rawValue) == ["Tokens", "Settings", "Launcher", "AI", "Dialogs"], "gallery navigation")
        check(DSAIScene.allCases.count == 7 && DSRadius.window == LauncherLayout.shellCornerRadius &&
              AgentLayout.radius == DSRadius.window && DSRadius.window == 24 &&
              AgentLayout.headerControlSize == LauncherAppMenuTriggerPlaceholder.size && AgentLayout.headerControlSize == 36 &&
              DSAISizing.chromeInset == GlassWindowLayout.edgeInset && DSAISizing.chromeInset == 8 &&
              AgentLayout.singleLineComposerHeight == 48 && AgentLayout.composerButtonSize == 36 &&
              AgentLayout.composerCornerRadius == 24 && AgentLayout.composerToolbarInset == 6 &&
              AgentLayout.composerButtonRadius == AgentLayout.composerButtonSize / 2 &&
              AgentLayout.composerButtonRadius == AgentLayout.composerCornerRadius - AgentLayout.composerToolbarInset &&
              DSRadius.AI.sideAction == 8 && DSAISizing.returnToBottom == 32 &&
              AgentLayout.composerBottomPadding == DSAISizing.chromeInset &&
              DSAISizing.messagePadding == 20 && AgentLayout.defaultContentWidth == DSAISizing.column &&
              AgentLayout.assistantBubbleMaxWidth + DSAISizing.assistantRail + DSSpacing.sm == DSAISizing.column &&
              AgentLayout.userBubbleMaxWidth + DSAISizing.userRail + DSSpacing.sm == DSAISizing.column, "AI geometry")
        await aiFixtureActions()
        for scheme in [ColorScheme.light, .dark] {
            try await aiFirstSend(scheme, output: output)
            try await aiComposerStates(scheme, output: output)
            try await aiComposerGrowth(scheme, output: output)
        }
        try await aiNavigation()
        for scene in DSAIScene.allCases {
            let state = DSAIPreviewState(scene)
            _ = try await aiCapture(DSAIPanes(state: state, metrics: true).environment(\.dsGlassOverride, false))
            print("AI Split \(scene.rawValue) 560×680 × 2")
        }
        for scheme in [ColorScheme.light, .dark] { try await aiReplay(scheme) }
        check(DSAIFixtures.photo != nil, "bundled sample image")
        check(ChatReplyContent.resolve(DSAIFixtures.form).form != nil, "invalid sample form")
        try await aiComparison(.window, name: "01-welcome", output: output)
        try await aiComparison(.messages, name: "02-messages", output: output)
        try await aiComparison(.composer, name: "03-composer", output: output)
        try await aiComparison(.composer, name: "04-morph", open: true, output: output)
        try await aiComparison(.rich, name: "05-markdown", output: output)
        try await aiComparison(.sources, name: "06-image", output: output)
        try await aiComparison(.cards, name: "07-approval", output: output)
        try await aiComparison(.cards, name: "08-file-form", alternate: true, output: output)
        try await aiComparison(.wait, name: "09-wait", output: output)
        check(glass == SurfaceCompatibility.state.liquidGlassEnabled, "AI altered global glass")
        precondition(NetworkTrap.requests.withLock { $0 } == 0 && Keychain.systemOperationCount == 0)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("AI network requests=0, system credential operations=0, isActive=false")
    }

    private static func dialogRisks() async throws {
        let highImpact: [SystemActionID] = [.shutDown, .restart, .logOut, .restartFrontmostApp, .quitAllApps,
                                           .quitOtherApps, .emptyTrash, .clearDownloads, .cleanXcodeCache, .ejectDisks, .sleep]
        for id in highImpact + [.darkMode] {
            let alert = AppDialog.systemActionConfirmation(SystemActionCatalog.action(for: id))
            let buttons = AppDialogPresenter.makeButtonSpecs(from: alert.buttons) { _ in }
            check(buttons[0].role == .prominent && buttons[0].isDestructive == (id != .darkMode) &&
                  buttons[0].keyEquivalent.isEmpty == (id != .darkMode) &&
                  buttons[1].role == .cancel && !buttons[1].isDestructive, "System action risk \(id)")
        }
        func risk(_ tool: String, fresh: Bool = false, changes: [String] = []) -> NSAlert.ConfirmationRisk {
            ConfirmationCenter.confirmationRisk(for: ConfirmationRequest(requestID: "test", tool: tool,
                target: "", changes: changes, argumentsDigest: "", origin: .mcp(instanceID: "test"),
                requiresFreshApproval: fresh))
        }
        check(risk("system_actions_confirm_run") == .destructive &&
              risk("system_actions_toggle", fresh: true) == .destructive &&
              risk("asky_open", fresh: true, changes: ["asky://system-action/empty-trash"]) == .destructive &&
              risk("calendar_delete_event") == .destructive, "Destructive MCP approvals")
        check(risk("system_actions_toggle") == .ordinary && risk("calendar_create_event") == .ordinary &&
              risk("asky_open", fresh: true, changes: ["asky://command/screenshot"]) == .ordinary,
              "Ordinary approvals stay neutral")

        let quit = QuitAskyCommand.makeAlert()
        let specs = AppDialogPresenter.makeButtonSpecs(from: quit.buttons) { _ in }
        let backup = AskyConfigurationBackup(appVersion: "1", appSettings: BackupAppSettings(from: AppSettings()),
            preferences: SettingsPreferences(), snippets: [], modelProfiles: BackupModelProfileCatalog())
        let preview = ConfigurationImportPreview(sourceFileName: "Settings.json", backup: backup,
            summaryItems: [.init(id: .general, detail: "")], languageWillChange: false)
        for scheme in [ColorScheme.light, .dark] {
            func verify(_ view: some View, _ label: String, warning: Bool) async throws {
                let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 560),
                    styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let host = NSHostingView(rootView: view.fixedSize().frame(width: 640, height: 560)
                    .environment(\.colorScheme, scheme).environment(\.displayScale, 2))
                window.contentView = host
                try await flush(host)
                let image = try OffscreenWindowRenderer.capture(window)
                let buttons = descendants(host).compactMap { $0 as? FormButtonAnchor.Anchor }
                    .map { $0.convert($0.bounds, to: host) }.sorted { $0.midX < $1.midX }
                guard buttons.count == 2 else { check(false, "Missing buttons \(label)"); return }
                for (index, rect) in buttons.enumerated() {
                    let y = Int((host.isFlipped ? rect.midY : host.bounds.height - rect.midY) * 2)
                    let fill = image.colorAt(x: Int(rect.minX * 2) + 10, y: y)!
                    let red = fill.redComponent - fill.greenComponent
                    check((red > 0.035) == (warning && index == 1), "\(scheme) \(label) button \(index) fill \(fill)")
                    if warning && index == 1 {
                        let ink = (Int(rect.minX * 2)..<Int(rect.maxX * 2)).contains { x in
                            guard let pixel = image.colorAt(x: x, y: y) else { return false }
                            return pixel.redComponent - pixel.greenComponent > 0.25
                        }
                        check(ink, "\(scheme) \(label) warning text")
                    }
                }
            }
            try await verify(DSConfirmDialog(title: quit.messageText, message: quit.informativeText,
                buttons: specs, surface: .settings), "Quit Asky", warning: true)
            try await verify(DSPermissionDialog(domain: .system(.screenRecording), reason: "",
                step: .restart, surface: .settings, proceed: {}, close: {}), "Restart Asky", warning: true)
            for mode in ConfigurationImportMode.allCases {
                try await verify(ConfigurationImportConfirmDialog(preview: preview, mode: .constant(mode),
                    selection: .constant([.general]), onConfirm: {}, close: {}), "Backup \(mode)", warning: mode == .replace)
            }
        }
        print("Dialogs system actions, MCP, Quit Asky and replace/merge button fills in both appearances")
    }

    private static func dialogHosts() async throws {
        let presenter = AppDialogPresenter.shared
        let window = SettingsEditingWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 410),
                                           styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let root = window.contentView!
        let field = NSTextField(frame: NSRect(x: 30, y: 30, width: 240, height: 32))
        root.addSubview(field)
        presenter.offscreenOwner = window
        defer { presenter.offscreenOwner = nil; window.close() }
        func press(_ key: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: key)!
            NSApp.sendEvent(event)
        }
        func ready() async throws -> AppDialogOverlay {
            for _ in 0..<50 {
                try await flush(root, delay: 20)
                if let overlay = presenter.activeOverlay(in: window), overlay.buttonCount > 0 {
                    precondition(window.attachedSheet == nil && !window.isVisible && !NSApp.isActive)
                    return overlay
                }
            }
            throw CocoaError(.featureUnsupported)
        }

        precondition(window.makeFirstResponder(field))
        let link = AppDialog.make()
        link.messageText = "Link"
        link.informativeText = String(repeating: "Long URL and risk details\n", count: 30)
        link.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        link.addDeliberateButton("Run once")
        link.addDeliberateButton("Always allow")
        let request = Task { await presenter.present(link, for: window) }
        let overlay = try await ready()
        try await flush(root, delay: 300)
        check(overlay.buttonCount == 3, "Three actions")
        let grants = AppDialogPresenter.makeButtonSpecs(from: link.buttons) { _ in }
        check(grants.allSatisfy { !$0.isDestructive }, "Permanent grants remain neutral")
        let scrolls = descendants(overlay).compactMap { $0 as? NSScrollView }
        check(scrolls.count == 1, "Only the detail card should scroll")
        if let scroll = scrolls.first, let document = scroll.documentView {
            let viewport = scroll.contentView.bounds
            check(viewport.width == 252 && viewport.height == 110 &&
                  document.frame.height > viewport.height && document.frame.width <= viewport.width,
                  "Detail viewport \(viewport) document \(document.frame)")
            let button = overlay.button(at: 0)!
            let before = button.convert(button.bounds, to: nil)
            let heading = scroll.convert(scroll.bounds, to: nil).maxY
            let target = ScrollIndicatorTarget()
            target.attach(scroll)
            target.scroll(toProgress: 1, axis: .vertical)
            try await flush(root)
            check(scroll.contentView.bounds.minY != viewport.minY && heading == scroll.convert(scroll.bounds, to: nil).maxY
                  && before == button.convert(button.bounds, to: nil),
                  "Scrolling moves only the detail rows")
            print("Detail viewport \(viewport), document \(document.frame), end \(scroll.contentView.bounds)")
        }
        press(36)
        press(76)
        check(presenter.activeOverlay(in: window) === overlay, "Return must not approve external links")
        press(48)
        check(window.firstResponder === overlay.button(at: 2), "Tab starts at the top action")
        press(48, .shift)
        check(window.firstResponder === overlay.button(at: 0), "Reverse Tab wraps to Cancel")
        press(48)
        press(48)
        press(76)
        overlay.button(at: 2)?.performClick(nil)
        let chosen = await request.value
        check(chosen == .alertSecondButtonReturn, "Focused Run Once wins and resolves only once")
        check(field.currentEditor() === window.firstResponder || window.firstResponder === field, "Restore field editor")

        let options = AppDialog.make()
        options.messageText = "Recover"
        options.addDeliberateButton("Rebuild")
        options.addDeliberateButton("Reveal")
        options.addDeliberateButton("Export")
        options.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let recovery = Task { await presenter.present(options, for: window) }
        let choices = try await ready()
        try await flush(root, delay: 300)
        let positions = (0..<4).compactMap { index -> CGRect? in
            guard let button = choices.button(at: index) else { return nil }
            return button.convert(button.bounds, to: nil)
        }
        check(positions.count == 4 && positions.allSatisfy { $0.width == 252 } &&
              zip(positions, positions.dropFirst()).allSatisfy { $0.minY - $1.maxY == 8 },
              "Four actions keep their original indices in a full-width stack")
        press(36)
        choices.button(at: 2)?.performClick(nil)
        let exported = await recovery.value
        check(exported == .alertThirdButtonReturn, "Recovery ignores bare Return and preserves selection")

        let alert = QuitAskyCommand.makeAlert()
        let first = Task { await presenter.present(alert, for: window) }
        _ = try await ready()
        press(36, repeatKey: true)
        press(36)
        press(76)
        press(53)
        let cancelled = await first.value
        check(cancelled == .alertSecondButtonReturn, "Quit ignores Return and keypad Enter until focused, Escape cancels")
        let second = Task { await presenter.present(alert, for: window) }
        let quit = try await ready()
        quit.button(at: 0)?.performClick(nil)
        let confirmed = await second.value
        check(confirmed == .alertFirstButtonReturn, "Explicit Quit confirmation")
        let ordinary = AppDialog.make()
        ordinary.addButton(withTitle: "OK").keyEquivalent = "\r"
        let accepted = Task { await presenter.present(ordinary, for: window) }
        _ = try await ready()
        press(76)
        check(await accepted.value == .alertFirstButtonReturn, "Ordinary keypad Enter")
        let previous = AppDialog.presenter
        AppDialog.presenter = presenter
        defer { AppDialog.presenter = previous }
        let editor = NSTextView(frame: NSRect(x: 20, y: 90, width: 270, height: 90))
        root.addSubview(editor)
        editor.string = "Edit this link"
        let selection = NSRange(location: 5, length: 4)
        editor.textStorage?.addAttribute(.link, value: "https://example.invalid", range: selection)
        window.makeFirstResponder(editor)
        editor.setSelectedRange(selection)
        RichTextFormatting.perform(.link, in: editor, scheme: .light)
        let form = try await ready()
        try await flush(root, delay: 250)
        guard let input = descendants(form).compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }),
              let route = descendants(form).compactMap({ $0 as? DSDialogKeyboard.Route }).first else {
            throw CocoaError(.featureUnsupported)
        }
        check(input.stringValue == "https://example.invalid", "Link prefill")
        check(route.bounds.width == 312 && input.bounds.width >= route.bounds.width - 52,
              "Single field has no leading label slot")
        check(input.currentEditor() === window.firstResponder, "Link autofocus")
        if let ime = input.currentEditor() as? NSTextView {
            ime.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                              replacementRange: NSRange(location: NSNotFound, length: 0))
            let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: 53)!
            check(ime.hasMarkedText() && !route.handle(escape), "IME receives Escape before dialog")
            ime.unmarkText()
        } else { failures.append("Missing native field editor") }
        press(53)
        try await flush(root, delay: 300)
        check(editor.selectedRange() == selection && RichTextFormatting.style(in: editor).link == "https://example.invalid",
              "Link cancellation must preserve selection and value")
        check(window.firstResponder === editor, "Link responder restored")

        var saves = 0
        let settings = SettingsDialogOverlay(content: AnyView(DSFormDialog(title: "Edit", width: 480,
            primaryTitle: "Save", primaryAction: { saves += 1 }, cancelTitle: "Cancel", close: {}) {
                DSSectionCard {
                    DSCell(title: "Name") { DSInput(text: .constant(""), placeholder: "Name") }
                    DSCell(title: "URL") { DSInput(text: .constant(""), placeholder: "URL") }
                }
            }))
        settings.frame = root.bounds
        root.addSubview(settings)
        try await flush(settings)
        window.makeFirstResponder(settings)
        press(36)
        check(saves == 0, "Form cannot submit with unmodified Return")
        press(36, .command)
        press(36, .command, repeatKey: true)
        check(saves == 1, "Command-Return submits once")
        settings.removeFromSuperview()

        let compact = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 150),
                               styleMask: .borderless, backing: .buffered, defer: false)
        compact.isReleasedWhenClosed = false
        presenter.offscreenOwner = compact
        let fallback = AppDialog.make()
        fallback.messageText = "Info"
        let detached = Task { await presenter.present(fallback, for: compact) }
        for _ in 0..<30 where presenter.offscreenPanel == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        check(presenter.offscreenPanel?.isVisible == false && !NSApp.isActive, "Standalone panel stays unordered")
        check(presenter.offscreenPanel?.frame.width == 284, "Standalone alert uses compact width")
        if let panel = presenter.offscreenPanel, let root = panel.contentView {
            try await flush(root)
            let buttons = descendants(root).compactMap { $0 as? FormButtonAnchor.Anchor }
            check(buttons.count == 1 && buttons.first?.bounds.width == 252 && panel.frame.height < 200,
                  "Single compact action fills alert width \(panel.frame)")
        }
        presenter.dismiss(fallback)
        let dismissed = await detached.value
        check(dismissed == .abort && presenter.offscreenPanel == nil, "Standalone programmatic dismissal")
        compact.close()
        presenter.offscreenOwner = window

        let deletion = AppDialog.make()
        deletion.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        deletion.addDeliberateButton("Delete", risk: .destructive).isEnabled = false
        let specs = AppDialogPresenter.makeButtonSpecs(from: deletion.buttons) { _ in }
        check(!specs[0].isDestructive && specs[1].isDestructive && specs[1].keyEquivalent.isEmpty,
              "Only the destructive primary gets warning colors and no default Return")
        let third = Task { await presenter.present(deletion, for: window) }
        let guarded = try await ready()
        press(36)
        guarded.button(at: 1)?.performClick(nil)
        window.close()
        let closed = await third.value
        check(closed == .alertFirstButtonReturn && !presenter.isPresenting(in: window), "Parent close cancels disabled deletion")
        print("Dialogs hosts, URL prefill, selection, focus, Tab, Escape, IME, repeat, keypad, parent close and one-shot completion")
    }

    private static func compactPermissionDialog() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = PermissionAuthorizationWindow.dockedFrame(
            settings: CGRect(x: 180, y: 120, width: 740, height: 600), visible: screen, height: 320)
        check(frame == CGRect(x: 180, y: 400, width: 300, height: 320), "Keep permission list accessible")
        let model = PermissionAuthorizationModel(permission: .screenRecording)
        model.docked = true
        model.preparing = false
        model.needsRelaunch = true
        var results: [Bool] = []
        var restarts = 0
        var retries = 0
        let compact = DSPermissionDialog.Compact(model: model, canDrag: true, simulateDrop: true,
            close: {}, reopenSettings: { retries += 1 }, relaunch: { restarts += 1 }, dropEnded: { accepted in
                model.cardAbsent = accepted
                results.append(accepted)
            })
        let host = NSHostingView(rootView: compact.environment(\.dsGlassOverride, false))
        window.contentView = host
        try await flush(host)
        guard let card = descendants(host).compactMap({ $0 as? PermissionCardHostingView }).first else {
            throw CocoaError(.featureUnsupported)
        }
        check(card.simulateDrop && card.rootView.glassOverride == false, "Drag preview isolated with glass off")
        card.beginCardDrag()
        check(model.cardAbsent && card.alphaValue == 0, "Drag source hidden during drag")
        card.finishCardDrag(operation: [])
        check(!model.cardAbsent && card.alphaValue == 1 && results == [false], "Cancelled drag restores source")
        card.beginCardDrag()
        card.finishCardDrag(operation: .copy)
        check(model.cardAbsent && card.alphaValue == 0 && results == [false, true], "Accepted drag hides source")
        try await flush(host)
        let restart = hostedButton(L10n.text("重新启动 Asky"), in: host)
        let route = descendants(host).compactMap { $0 as? DSDialogKeyboard.Route }.first
        check(route?.primary?.isDestructive == true, "Compact restart warning")
        check((restart as AnyObject?)?.accessibilityPerformPress?() == true && restarts == 1, "Offline restart")
        model.message = "Offline permission error"
        try await flush(host)
        let retry = hostedButton(L10n.text("打开系统设置"), in: host)
        check((retry as AnyObject?)?.accessibilityPerformPress?() == true && retries == 1 && restarts == 1,
              "Permission recovery retries settings instead of relaunching")
        print("Dialogs compact drag, cancellation, accepted drop, simulated restart and error recovery")
    }

    // Exclude the gallery's variant selector outside the two production forms.
    private static func dialogFields(in host: NSView) -> [NSView] {
        let views = descendants(host)
        let cards = views.compactMap { $0 as? DSDialogKeyboard.Route }.map { $0.convert($0.bounds, to: host) }
        return views.filter { view in
            guard view is SettingsChoiceAnchorView || (view as? NSTextField)?.isEditable == true else { return false }
            return cards.contains { $0.contains(view.convert(view.bounds, to: host)) }
        }
    }

    // Compare painted pixels, since the inline select has a larger hit target than its glyph.
    private static func checkDialogEdges(_ image: NSBitmapImageRep, in host: NSView) {
        let scale = CGFloat(image.pixelsWide) / host.bounds.width
        let rows = dialogFields(in: host)
        check(rows.count == 8, "Three select rows and one input in each pane")
        for row in rows {
            let rect = row.convert(row.bounds, to: host)
            let center = host.bounds.width * (rect.midX < host.bounds.midX ? 0.25 : 0.75)
            let cardEdge = center + SettingsMetrics.dialogWidthStandard / 2 - DSSpacing.xl
            let y = Int(((host.isFlipped ? rect.midY : host.bounds.height - rect.midY) * scale).rounded())
            let edge = Int((cardEdge * scale).rounded())
            let background = image.colorAt(x: edge - 10, y: y)!.redComponent
            let last = (edge - 80 ... edge - 5).last { x in
                (y - 6 ... y + 6).contains { line in
                    abs(image.colorAt(x: x, y: line)!.redComponent - background) > 0.012
                }
            }
            let inset = CGFloat(edge - (last ?? edge) - 1) / scale
            check(inset == DSSpacing.lg, "Dialog accessory visible trailing inset \(inset)")
            print("Dialog accessory at \(rect.midX) inset=\(inset)")
        }
    }

    private static func checkShortcutButtons() {
        let insets = DSSpacing.shortcutInsets(height: DSButton.Style.dialogSubmit.height, capsule: false)
        check(insets.leading == 12 && insets.trailing == 6, "Submit button text and shortcut insets")
        for scheme in [ColorScheme.light, .dark] {
            for shortcut in [DSDialogShortcut.enter, .commandReturn] {
                func button(_ loading: Bool?) -> NSBitmapImageRep {
                    bitmap(DSButton(title: "Create Command", style: .dialogSubmit, loading: loading,
                                    activityVisible: loading, dialogShortcut: shortcut) {}.fixedSize(), scheme)
                }
                let sample = button(false)
                let width = sample.pixelsWide
                check(width == button(nil).pixelsWide && width == button(true).pixelsWide,
                      "Async reservation must not shift the shortcut")
                let title = bitmap(DSLabel("Create Command").dsTextStyle(.button).fixedSize(), scheme)
                let keys = bitmap(DSKeycaps(shortcut: shortcut.keys!), scheme)
                check(abs(width - title.pixelsWide - keys.pixelsWide - 55) <= 1, "12 + 9.5 + 6 pt at 2x")
                let mid = sample.pixelsHigh / 2
                let edge = sample.colorAt(x: width - 13, y: mid)!.alphaComponent
                let gap = sample.colorAt(x: width - 10, y: mid)!.alphaComponent
                check(edge - gap > 0.08, "Right keycap stroke must end 6 pt from the button edge")
            }
        }
    }

    private static func checkDialogButtonRadii() {
        let form: [DSButton.Style] = [.dialogSubmit, .dialogCancel]
        let alert: [DSButton.Style] = [.alertPrimary, .alertSecondary, .alertDestructive]
        for style in form + alert {
            check(style.height == 32 && style.radius == 8, "Dialog action \(style) must be 32 pt with 8 pt corners")
        }
        for action in form {
            for other in alert {
                let delta = abs(action.radius - other.radius)
                check(delta == 0, "DSFormDialog \(action) vs DSAlertDialog \(other) Δradius=\(delta)")
            }
        }
        print("Dialog button radii form=\(form.map(\.radius)) alert=\(alert.map(\.radius))")
    }

    private static func checkCommandName(_ frames: [String: [CGRect]]) {
        let fields = frames["field", default: []].filter { !$0.isEmpty }
        check(fields.count >= 2, "Command Name field in both appearances")
        for field in fields {
            guard let row = frames["cell"]?.last(where: { $0.contains(field) }),
                  let card = frames["card"]?.last(where: { $0.contains(row) }),
                  let title = frames["title"]?.last(where: { row.contains($0) }) else {
                check(false, "Missing Command Name row, card or title for \(field)")
                continue
            }
            let top = field.minY - row.minY, bottom = row.maxY - field.maxY
            let leading = title.minX - card.minX, trailing = card.maxX - field.maxX
            let metrics = "Command Name row=\(row.height) field=\(field.height) top=\(top) bottom=\(bottom) leading=\(leading) trailing=\(trailing)"
            check(row.height == 46 && field.height == 26 && top == bottom && leading == 16 && trailing == 16, metrics)
            print(metrics)
        }
    }

    private static func dialogs(output: URL) async throws {
        precondition(URLProtocol.registerClass(NetworkTrap.self))
        defer { URLProtocol.unregisterClass(NetworkTrap.self) }
        checkDialogButtonRadii()
        checkShortcutButtons()
        try await dialogRisks()
        try await dialogHosts()
        try await compactPermissionDialog()
        let names: [DSDialogGallery.Scene: String] = [.confirm: "01-dialogs-confirm", .permission: "02-dialogs-permission",
                                                     .form: "03-dialogs-form", .multiple: "04-dialogs-multi-action",
                                                     .input: "05-dialogs-input", .delete: "06-dialogs-delete"]
        for scene in DSDialogGallery.Scene.allCases {
            for glass in [false, true] {
                let size = NSSize(width: 1220, height: scene == .multiple ? 616 : 552)
                var frames: [String: [CGRect]] = [:]
                if scene == .form {
                    DSSettingsMeasurement.record = { role, frame in frames[role, default: []].append(frame) }
                }
                defer { DSSettingsMeasurement.record = nil }
                let window = SettingsEditingWindow(contentRect: NSRect(origin: .zero, size: size),
                    styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let host = NSHostingView(rootView: DSDialogGallery(appearance: .split, exporting: true, scene: scene)
                    .frame(width: size.width, height: size.height)
                    .environment(\.dsGlassOverride, glass).environment(\.displayScale, 2))
                window.contentView = host
                try await flush(host, delay: 250)
                let routes = descendants(host).compactMap { $0 as? DSDialogKeyboard.Route }
                check(routes.count == 2 && routes.filter { $0.close != nil }.count == 1, "Scoped split keyboard \(scene)")
                if scene == .confirm {
                    let cards = descendants(host).compactMap { $0 as? NSScrollView }
                    check(cards.count == 2 && cards.allSatisfy { $0.bounds.height == DSSizing.alertDetailLimit &&
                            $0.bounds.width == 252 }, "Both approval queues scroll inside the 252 × 132 card")
                }
                if scene == .form {
                    checkCommandName(frames)
                    check(dialogFields(in: host).filter { $0 is SettingsChoiceAnchorView }.count == 6, "Three selects per form")
                } else {
                    let width: CGFloat = scene == .input ? 312 : scene == .permission ? 300 : 284
                    let anchors = descendants(host).compactMap { $0 as? FormButtonAnchor.Anchor }
                    for route in routes {
                        let bounds = route.convert(route.bounds, to: nil)
                        let buttons = anchors.map { $0.convert($0.bounds, to: nil) }
                            .filter { bounds.contains(NSPoint(x: $0.midX, y: $0.midY)) }
                            .sorted { $0.midY > $1.midY }
                        let stacked = scene == .multiple
                        let count = stacked ? 3 : 2
                        check(bounds.minY >= DSSpacing.xxl, "Entire alert must fit the export \(bounds)")
                        check(bounds.width == width && buttons.count == count, "Compact alert \(scene) \(bounds) \(buttons)")
                        let buttonWidth = stacked ? width - 32 : (width - 40) / 2
                        check(buttons.allSatisfy { $0.width == buttonWidth && $0.height == 32 },
                              "Full-width or equal-width actions \(scene) \(buttons)")
                        if stacked {
                            check(zip(buttons, buttons.dropFirst()).allSatisfy { $0.minY - $1.maxY == 8 },
                                  "Stack spacing")
                        } else if let left = buttons.min(by: { $0.minX < $1.minX }),
                                  let right = buttons.max(by: { $0.minX < $1.minX }) {
                            check(left.midY == right.midY && right.minX - left.maxX == 8, "Inline actions")
                        }
                        print("Alert \(scene.rawValue) glass=\(glass) bounds=\(bounds) buttons=\(buttons)")
                    }
                }
                if let name = names[scene], glass {
                    let bitmap = try OffscreenWindowRenderer.capture(window)
                    if scene == .form { checkDialogEdges(bitmap, in: host) }
                    check(bitmap.pixelsWide == 2440 && bitmap.pixelsHigh == Int(size.height * 2), "Dialogs @2x")
                    try bitmap.representation(using: .png, properties: [:])!.write(
                        to: output.appending(path: name + "-split@2x.png"))
                }
            }
        }
        precondition(NetworkTrap.requests.withLock { $0 } == 0 && Keychain.systemOperationCount == 0)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("Dialogs Split, glass on/off, network=0, system credential operations=0, isActive=false")
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        precondition(!NSApp.isActive && Keychain().isIsolated)
        let dialogsOnly = CommandLine.arguments.contains("--dialogs-only")
        if !dialogsOnly { try await galleryTeardown() }
        let output = URL(filePath: ProcessInfo.processInfo.environment["ASKY_DS_IMAGES"] ?? "build/Storybook")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        NSApp.finishLaunching()
        precondition(NSApp.activationPolicy() == .prohibited && !NSApp.isActive)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(getpid()), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        try await dialogs(output: output)
        if dialogsOnly {
            reportFailures()
            print("PASS Dialogs")
            return
        }
        try await aiGallery(output: output)
        var paths = [NSBitmapImageRep]()
        for scheme in [ColorScheme.light, .dark] {
            formLabelInk(scheme)
            typography(scheme)
            tagBaselines(scheme)
            controls(scheme)
            try await fieldPixels(scheme)
            try await aliasPixels(scheme, grouped: false)
            try await aliasPixels(scheme, grouped: true)
            try await interactions(scheme)
            paths.append(try await insertionPoint(scheme))
            try await selections(scheme)
        }
        check(StorybookWindow.handles(URL(string: "asky://design-system")!), "URL")
        check(!StorybookWindow.handles(URL(string: "asky://design-system?x")!), "URL arguments")
        for query in ["Design System", "Design", "system", "StoryBook", "设计系统", "设计系统画廊", "画廊", "tokens"] {
            check(StorybookWindow.matches(query), "Launcher: " + query)
        }
        check(!StorybookWindow.matches("") && !StorybookWindow.matches("unrelated"), "Unrelated queries")
        check(StorybookWindow.launcherResult.subtitle.contains("⌃⌥⌘D"), "Shortcut hint")
        let item = StorybookWindow.menuItem()
        check(item.keyEquivalent == "d" && item.keyEquivalentModifierMask == [.command, .control, .option], "shortcut")
        let gallery = StorybookWindow.shared
        UserDefaults.standard.set(true, forKey: StorybookWindow.key)
        gallery.onOpenChange = { _ in preconditionFailure("Prewarming must leave Dock visibility alone") }
        gallery.restore()
        guard let panel = gallery.window else { preconditionFailure("Missing gallery") }
        check(!panel.isVisible && !panel.isKeyWindow && !NSApp.isActive, "Silent restore")
        check(panel.collectionBehavior == [.moveToActiveSpace, .fullScreenAuxiliary], "Active Space")
        check(WindowPresentation.shared.reopenTarget(in: NSApp) == nil, "Prewarm is not a Dock target")
        gallery.onOpenChange = nil
        panel.close()
        check(gallery.window == nil && !UserDefaults.standard.bool(forKey: StorybookWindow.key), "Close")
        let focus = bitmap(HStack(spacing: 0) {
            ForEach(paths.indices, id: \.self) { Image(decorative: paths[$0].cgImage!, scale: 2) }
        }, .light)
        try focus.representation(using: .png, properties: [:])!.write(to: output.appending(path: "06-storybook-path-focus@2x.png"))
        try await launcher(output: output)
        try await exportRecorder(output: output)
        try await export(.tokens, metrics: false, name: "01-storybook-tokens-split", output: output)
        try await export(.settings, metrics: false, name: "02-storybook-components-split", output: output)
        try await export(.settings, metrics: true, name: "03-storybook-centerline-ruler", output: output)
        try await export(.settings, settingsPage: .blocks, metrics: false, name: "04-storybook-blocks-templates-split", output: output)
        precondition(!NSApp.isActive && Keychain.systemOperationCount == 0)
        reportFailures()
        print("PASS Design System, isActive=false, system credential operations=0")
    }

    private static func reportFailures() {
        guard failures.isEmpty else {
            failures.forEach { print("FAIL: " + $0) }
            exit(1)
        }
    }
}
