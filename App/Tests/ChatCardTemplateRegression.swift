import AppKit
import Contracts
import SwiftUI
import ToolService

extension AgentReplyRegression {
    static func chatCardTemplateRegression() async throws {
        precondition(NSApp.activationPolicy() == .prohibited)
        for above in [false, true] {
            for below in [false, true] {
                let group = ChatBubbleGrouping(connectsAbove: above, connectsBelow: below)
                for side in [ChatBubbleSide.leading, .trailing] {
                    let radii = ChatCardTokens.bubbleShape(for: group, side: side).cornerRadii
                    precondition(radii.topLeading == (above && side == .leading ? 6 : 24))
                    precondition(radii.bottomLeading == (below && side == .leading ? 6 : 24))
                    precondition(radii.topTrailing == (above && side == .trailing ? 6 : 24))
                    precondition(radii.bottomTrailing == (below && side == .trailing ? 6 : 24))
                    let form = ChatCardReplySurface(group, structured: true)
                    precondition(form.shape.cornerRadii == ChatCardTokens.cornerRadii(for: group))
                }
            }
        }
        let header = ChatCardHeader(title: .plain("标题"))
        let item = ChatCardAction(title: "确认", identifier: "confirm") {}
        let footer = ChatCardFooter.passive(.single(item))
        precondition(ChatCardFooter.none.buttons.isEmpty && footer.buttons.map(\.role) == [.secondary])
        for pair in [ChatCardPassiveFooter.stacked(item, item), .inlinePair(item, item)] {
            precondition(ChatCardFooter.passive(pair).buttons.map(\.role) == [.secondary, .secondary])
        }
        for count in 0...2 {
            let other = Array(repeating: item, count: count)
            let decision = ChatCardFooter.decision(primary: item, secondary: other)
            precondition(decision.buttons.map(\.role) == [.primary] + Array(repeating: .secondary, count: count))
        }
        precondition(ChatCardTitle.plain(" ¿修改！日程? · 工作。 .？").text == "修改日程 工作")
        precondition(ChatCardTitle.fileName("项目 · 纪要!？.md").text == "项目 纪要.md")
        precondition(ChatCardTitle.fileName(".env.production").text == ".env.production")
        precondition(ChatCardBodyStyle.allCases.count == 5)
        precondition(ChatCardBodyStyle.previewStops.map(\.location) == [0.54, 0.74, 0.90, 1])
        let icons: [ChatCardHeaderIconAction] = [
            .copy(text: "原文", accessibilityLabel: "复制"), .expand(action: {}, accessibilityLabel: "预览"),
            .revealInFinder(action: {}, accessibilityLabel: "访达中显示")
        ]
        for count in 1...3 {
            let bar = ChatCardHeaderTrailing.iconActions(Array(icons.prefix(count)))
            precondition(NSHostingView(rootView: bar).fittingSize.width == CGFloat(30 * count - 6))
        }
        let headerOnly = ChatCardShell(identifier: "empty") { header }
        let withBody = ChatCardShell(identifier: "body") { header } content: {
            Color.clear.frame(height: 30)
        }
        let withFooter = ChatCardShell(identifier: "footer") { header } footer: { footer }
        let full = ChatCardShell(identifier: "full") { header } content: {
            Color.clear.frame(height: 30)
        } footer: { footer }
        precondition(ChatCardActionRole.allCases == [.primary, .secondary])
        // The last visible slot always ends 16 pt above the bottom edge.
        precondition(ChatCardTokens.bottomPadding == 16)
        precondition(NSHostingView(rootView: headerOnly).fittingSize.height == 54)
        precondition(NSHostingView(rootView: withBody).fittingSize.height == 108)
        precondition(NSHostingView(rootView: withFooter).fittingSize.height == 106)
        precondition(NSHostingView(rootView: full).fittingSize.height == 168)

        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "产品设计评审纪要.md")
        let notes = """
        # 产品设计评审
        ## 本周进展
        - 完成搜索面板的键盘导航
        - 调整浅色与深色模式的对比度
        - 整理下一轮可用性测试清单

        下次评审将重点讨论快捷指令和搜索体验。
        """
        try notes.write(to: file, atomically: true, encoding: .utf8)
        let preview = await GeneratedFilePreviewCache.shared.loadPreview(for: file, fileExtension: "md")
        precondition(preview.hasVisualStage)
        let url = URL(string: "https://asky.work/")!
        let cover = url.appending(path: "launcher.png")
        let image = NSImage(contentsOfFile: "docs/assets/launcher.png")!
        ChatLinkCard.storeCoverBitmap(image, for: cover)
        ChatLinkService.shared.seed(url: url, title: "Asky 快速搜索与 AI 助手", siteName: "Asky",
                                    image: cover, markCompleted: true)

        var decisions: [ConfirmationDecision] = []
        var actions: [String] = []
        var visibleLinks = Set<String>()
        func approval(_ id: String, deleting: Bool) -> ConfirmationRequest {
            ConfirmationRequest(id: id, requestID: id, tool: deleting ? "calendar_delete_event" : "notes_create",
                                target: deleting ? "日程「产品设计评审」" : "文件夹「项目」",
                                changes: deleting ? ["删除 2026-12-28T06:00:00Z 的这次日程"] : ["新建「产品设计评审」"],
                                argumentsDigest: "fixture", origin: .agent(sessionID: "cards"))
        }
        func fileCard(_ id: String, at path: URL) -> some View {
            ChatGeneratedFileCard(
                card: GeneratedFileCard(id: id, fileName: path.lastPathComponent, path: path.path, byteSize: notes.utf8.count),
                onPreview: { actions.append("preview") }, onSave: { actions.append("save") },
                onCopy: { actions.append("copy") }, onOpenExternal: { actions.append("open") },
                onRevealInFinder: { actions.append("reveal") }
            )
        }
        func row(_ scheme: ColorScheme) -> some View {
            let id = scheme == .light ? "light" : "dark"
            let result = ToolResultCard(
                id: id, kind: .calendarSchedule, source: .calendar, categoryTitle: "日历日程", headline: "",
                rows: [
                    .init(title: "产品设计评审", badge: "14:00 – 15:00", dateLabel: "12月28日 周一"),
                    .init(title: "研发周会", badge: "16:00 – 16:30", dateLabel: "12月28日 周一")
                ],
                action: .init(kind: .openCalendar, label: "查看日历")
            )
            return HStack(alignment: .top, spacing: 20) {
                ChatApprovalCardView(request: approval(id, deleting: false), remaining: 1) { decisions.append($0) }
                    .frame(width: 360)
                ToolResultCardView(card: result, onAction: { actions.append($0.kind.rawValue) })
                    .frame(width: 360)
                fileCard(id, at: file)
                ChatLinkCard(url: url, allowsCopy: true, messageID: id, onVisibilityChange: { shown in
                    if shown { visibleLinks.insert(id) }
                })
            }
            .padding(28)
            .background(SolidWindowPalette.windowBackground(scheme))
            .environment(\.colorScheme, scheme)
        }
        let showcase = VStack(spacing: 0) {
            row(.light)
            row(.dark)
        }
        let host = NSHostingView(rootView: showcase.environment(\.chatCardTestMarkers, true))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        precondition(!window.isVisible && !NSApp.isActive && visibleLinks == ["light", "dark"])
        precondition(host.bounds.width == 1516 && host.bounds.height >= 620)
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        // Check the rendered surface and both edges of the inset divider at any backing scale.
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func tone(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
            bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))!.usingColorSpace(.sRGB)!.redComponent
        }
        for offset in [CGFloat.zero, host.bounds.height / 2] {
            let background = tone(12, offset + 40)
            let surface = tone(208, offset + 40)
            precondition(offset == 0 ? background > surface : background < surface)
            for (x, y) in [(208, 79), (588, 79), (968, 77)] {
                let line = offset + CGFloat(y)
                precondition(abs(tone(CGFloat(x), line) - surface) > 0.01)
                for edge in [line - 1, line + 1] {
                    precondition(abs(tone(CGFloat(x), edge) - surface) < 0.01)
                }
            }
        }
        let path = ProcessInfo.processInfo.environment["ASKY_CARD_SHOWCASE"] ?? "build/ai-card-templates-showcase.png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(filePath: path), options: .atomic)

        for id in ["light", "dark"] {
            for prefix in ["chat-approval-card-", "tool-result-card-", "generated-file-card-",
                           "chat-link-card-", "chat-link-copy-"] {
                _ = cardElement(prefix + id, in: host)
            }
            let reveal = cardElement("generated-file-reveal-" + id, in: host).bounds
            let open = cardElement("generated-file-open-" + id, in: host).bounds
            precondition(reveal.width == open.width && open.width == 159 && open.height == 40)
        }
        for prefix in ["chat-approval-once-", "chat-approval-session-", "chat-approval-reject-",
                       "tool-result-action-", "generated-file-reveal-", "generated-file-open-"] {
            cardElement(prefix + "light", in: host).trigger?()
        }
        try await Task.sleep(for: .milliseconds(80))
        precondition(decisions == [.approved, .approvedForSession, .rejected])
        precondition(actions == ["openCalendar", "reveal", "open"])

        let field = ChatForm.Field(id: "name", type: .text, label: "标题", required: true, options: nil,
                                   allowCustom: nil, components: nil, defaultValue: nil)
        let form = ChatForm(title: nil, fields: [field], isComplete: true)
        let deleted = approval("delete", deleting: true)
        let model = ApprovalCardPresentation.build(for: deleted, title: "删除日程？", remaining: 0)
        precondition(model.headerTitle == "删除日程" && model.schedule?.title == "产品设计评审")
        let other = NSHostingView(rootView: VStack {
            ChatApprovalCardView(request: deleted) { decisions.append($0) }
            fileCard("missing", at: root.appending(path: "一个很长很长的已移除文件名.md"))
            ToolResultCardView(card: .init(id: "diff", kind: .note, source: .notes,
                                           categoryTitle: "备忘录", headline: "产品设计评审"),
                               diffContent: .init(before: "旧", after: "新"))
            ChatFormView(form: form, values: .constant([:]), active: true) { actions.append("submit") }
        }.frame(width: 360).environment(\.chatCardTestMarkers, true))
        window.contentView = other
        window.setContentSize(other.fittingSize)
        other.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        other.layoutSubtreeIfNeeded()
        precondition(findCardElement("chat-approval-session-delete", in: other) == nil)
        let delete = cardElement("chat-approval-once-delete", in: other)
        let frame = delete.convert(delete.bounds, to: other)
        let sample = other.bitmapImageRepForCachingDisplay(in: frame)!
        other.cacheDisplay(in: frame, to: sample)
        for x in stride(from: 0, to: sample.pixelsWide, by: 2) {
            let color = sample.colorAt(x: x, y: sample.pixelsHigh / 2)!.usingColorSpace(.sRGB)!
            precondition(color.redComponent - color.greenComponent < 0.1, "Delete must stay neutral")
        }
        delete.trigger?()
        precondition(cardElement("generated-file-card-missing", in: other).bounds.height == 54)
        precondition(findCardElement("generated-file-open-missing", in: other) == nil)
        precondition(cardElement("tool-result-diff-button-diff", in: other).trigger != nil)
        precondition(cardElement("chat-form-submit", in: other).trigger == nil)
        try await Task.sleep(for: .milliseconds(50))
        precondition(decisions.last == .approved)
        let ready = NSHostingView(rootView: ChatFormView(form: form, values: .constant(["name": ["项目"]]),
                                                         active: true) { actions.append("submit") }
            .frame(width: 360).environment(\.chatCardTestMarkers, true))
        window.contentView = ready
        ready.layoutSubtreeIfNeeded()
        cardElement("chat-form-submit", in: ready).trigger?()
        precondition(actions.last == "submit")
        verifyCardInsets(in: window)
        verifyHeaderActions(in: window)
        try await verifyPreviewClicks(file: file, root: root)
        try await verifyDiffCopy(in: window)
        precondition(!NSApp.isActive && !NSApp.windows.contains(where: \.isVisible))
        print("ChatCardTemplateRegression passed: geometry, accessibility identifiers, actions, missing file, light/dark \(path)")
    }

    /// Measure laid-out views, not glyph ink (which varies with the font and locale).
    private static func verifyCardInsets(in window: NSWindow) {
        func mount(_ view: some View, _ scheme: ColorScheme) -> NSView {
            let host = NSHostingView(rootView: view.frame(width: 360)
                .environment(\.colorScheme, scheme).environment(\.chatCardTestMarkers, true))
            window.contentView = host
            window.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible && host.isFlipped)
            return host
        }
        func frame(_ id: String, in host: NSView) -> CGRect {
            let marker = cardElement(id, in: host)
            return marker.convert(marker.bounds, to: host)
        }
        func verify(_ host: NSView, first: CGRect, last: CGRect, name: String) {
            let edges = [first.minY, last.minX, host.bounds.maxX - last.maxX, host.bounds.maxY - last.maxY]
            precondition(edges == [16, 16, 16, 16], "\(name) top/left/right/bottom \(edges)")
            print("Measured \(name) top/left/right/bottom \(edges)")
        }
        precondition(ChatFormMetrics.optionCornerRadius == 10 && ChatFormMetrics.controlCornerRadius == 10)
        precondition(ChatFormMetrics.submitCornerRadius == 10 && ChatFormMetrics.submitCornerStyle == .continuous)
        precondition(!ChatReplyContent.resolve("Plain text").usesCardSurface)
        precondition(ChatReplyContent.resolve("| Day | Time |\n| --- | --- |\n| Wed | 10 |").usesCardSurface)
        let fence = String(repeating: "\u{60}", count: 3)
        precondition(!ChatReplyContent.resolve("Inline \(fence)example\(fence)").usesCardSurface)
        precondition(ChatReplyContent.resolve("\(fence)mermaid\nA-->B\n\(fence)").usesCardSurface)
        for scheme in [ColorScheme.light, .dark] {
            for submit in [false, true] {
                let type = submit ? "multi" : "radio"
                let source = """
                \(fence)asky-form
                {"id":"day","type":"\(type)","label":"Day","options":["Mon","Tue"],"required":true}
                \(fence)
                """
                let reply = ChatReplyContent.resolve(source)
                precondition(reply.form != nil && reply.usesCardSurface && !reply.hasProse)
                let surface = ChatCardReplySurface(.solo, structured: reply.usesCardSurface)
                let host = mount(ChatReplyView(text: source, values: .constant(["day": ["Mon"]]), active: true)
                    .chatCardReply(surface, scheme: scheme), scheme)
                let label = frame("form-label-Day", in: host)
                func option(_ name: String) -> CGRect {
                    let marker = findMarker("chat-form-option-" + name, in: host)!
                    return marker.convert(marker.bounds, to: host)
                }
                let first = option("Mon")
                let second = option("Tue")
                precondition(label.minX == 16 && first.minY - label.maxY == 10 && second.minY - first.maxY == 8)
                precondition(first.width == 328 && first.height == 34 && second.width == first.width)
                let last = submit ? frame("chat-form-submit", in: host) : second
                precondition((findCardElement("chat-form-submit", in: host) != nil) == submit)
                if submit { precondition(last.minY - second.maxY == 16) }
                verify(host, first: label, last: last, name: "\(scheme) \(type)")

                if submit {
                    let intro = "Pick a day"
                    let mixed = """
                    \(intro)

                    \(fence)asky-form
                    {"id":"day","type":"multi","label":"Day","options":["Mon","Tue"],"required":true}
                    {"id":"place","type":"text","label":"Place"}
                    \(fence)
                    """
                    let reply = ChatReplyContent.resolve(mixed)
                    precondition(reply.hasProse && reply.usesCardSurface)
                    let introHeight = mount(ChatMarkdownView(text: intro, isStreaming: false), scheme).bounds.height
                    let combined = mount(ChatReplyView(text: mixed, values: .constant([:]), active: true)
                        .chatCardReply(.init(.solo, structured: reply.usesCardSurface), scheme: scheme), scheme)
                    let label = frame("form-label-Day", in: combined)
                    precondition(label.minY == 16 + introHeight + 14 && label.minX == 16)
                    let lastOption = findMarker("chat-form-option-Tue", in: combined)!
                    let previous = lastOption.convert(lastOption.bounds, to: combined)
                    precondition(frame("form-label-Place", in: combined).minY - previous.maxY == 16)
                    let submit = frame("chat-form-submit", in: combined)
                    precondition(combined.bounds.maxY - submit.maxY == 16)
                }

                let card = ChatCardShell(identifier: "sample") {
                    ChatCardHeader(title: .plain("Sample"), icon: .dataSource(.calendar))
                } content: {
                    Color.clear.frame(height: 30).chatCardMeasurement("detail")
                } footer: {
                    submit ? .passive(.single(.init(title: "Open", identifier: "open") {})) : .none
                }
                let shell = mount(card, scheme)
                verify(shell, first: frame("sample-header", in: shell),
                       last: frame(submit ? "open" : "detail", in: shell), name: "\(scheme) footer=\(submit)")
            }
        }
    }

    private static func verifyPreviewClicks(file: URL, root: URL) async throws {
        let preview = ContentPreviewWindow.shared
        let window = AgentWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
                                 styleMask: .borderless, backing: .buffered, defer: false)
        window.acceptsMouseMovedEvents = true
        defer { window.contentView = nil }
        func check(_ content: some View, id: String, title: String) async throws {
            let host = NSHostingView(rootView: content.environment(\.chatCardTestMarkers, true))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let control = cardElement(id, in: host)
            let point = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: nil)
            window.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
            try await Task.sleep(for: .milliseconds(100))
            let y = NSEvent.keyEvent(with: .keyDown, location: point, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "y",
                charactersIgnoringModifiers: "y", isARepeat: false, keyCode: 16)!
            precondition(!window.performKeyEquivalent(with: y))
            window.sendEvent(y)
            precondition(preview.window == nil && !ContentPreviewWindow.quick.isShowing(from: window))
            control.trigger?()
            precondition(preview.window?.title == title, "Expected click to preview \(title)")
            preview.window?.close()
            preview.window = nil
        }
        let image = URL(filePath: "docs/assets/launcher.png")
        let photo = try ComposerAttachmentService.importFile(image, into: root).reference
        let document = try ComposerAttachmentService.importFile(file, into: root).reference
        let deck = SentAttachmentDeck(attachments: [photo, document], pastedTexts: [])
        try await check(deck, id: "attachment-preview-" + photo.id, title: image.lastPathComponent)
        try await check(deck, id: "attachment-preview-" + document.id, title: file.lastPathComponent)
        let tray = ComposerMediaTray(attachments: [document], thumbnails: [:], pastedTexts: [],
            onPreviewImage: { _ in }, hover: ComposerAttachmentHover(), onRemoveAttachment: { _ in },
            onRemovePastedText: { _ in }, onExpandPastedText: { _ in })
        try await check(tray, id: "attachment-preview-" + document.id, title: file.lastPathComponent)
        let expand = ChatCardHeaderIconAction.expand(action: {
            preview.showCode(text: "print(42)", language: nil, title: "Swift")
        }, accessibilityLabel: L10n.text("预览"))
        try await check(ChatRichBlockActionBar(actions: [expand]), id: "chat-rich-preview", title: "Swift")
        print("Offscreen chat attachments and rich blocks open on click only")
    }

    private static func verifyHeaderActions(in window: NSWindow) {
        var invocations: [String] = []
        let bar = ChatCardHeaderTrailing.iconActions([
            .expand(action: { invocations.append("expand") }, accessibilityLabel: "预览"),
            .revealInFinder(action: { invocations.append("finder") }, accessibilityLabel: "访达中显示"),
            .action(symbol: "delete-3", accessibilityLabel: "删除") { invocations.append("delete") }
        ]).environment(\.chatCardTestMarkers, true)
        let host = NSHostingView(rootView: bar)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        for id in ["preview", "folder", "delete-3"] {
            cardElement("chat-rich-" + id, in: host).trigger?()
        }
        precondition(invocations == ["expand", "finder", "delete"])
        let preview = NSHostingView(rootView: bar.environment(\.chatIsInsidePreviewModal, true))
        window.contentView = preview
        window.setContentSize(preview.fittingSize)
        preview.layoutSubtreeIfNeeded()
        precondition(preview.fittingSize.width == 54 && findCardElement("chat-rich-preview", in: preview) == nil)
    }

    private static func verifyDiffCopy(in window: NSWindow) async throws {
        for after in ["新内容", "第一行\n第二行\n"] {
            var writes = [String]()
            var toasts = 0
            let diff = ChatCardDiffView(title: "比较", diffContent: .init(before: "原文", after: after)) { text in
                writes.append(text)
                return writes.count > 1
            }
            let host = NSHostingView(rootView: diff
                .environment(\.chatRichCopyToastAction, { toasts += 1 })
                .environment(\.chatCardTestMarkers, true))
            window.contentView = host
            window.setContentSize(host.fittingSize)
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let button = cardElement("chat-rich-copy", in: host)
            precondition(button.bounds.size == NSSize(width: 24, height: 24))
            precondition(findCardElement("chat-rich-preview", in: host) == nil)
            let frame = button.convert(button.bounds, to: host)
            func icon() -> Data {
                host.layoutSubtreeIfNeeded()
                let image = host.bitmapImageRepForCachingDisplay(in: frame)!
                host.cacheDisplay(in: frame, to: image)
                return image.representation(using: .png, properties: [:])!
            }
            let initial = icon()
            button.trigger?()
            precondition(writes == [after] && toasts == 0)
            button.trigger?()
            try await Task.sleep(for: .milliseconds(100))
            precondition(writes == [after, after] && toasts == 1 && icon() != initial)
            try await Task.sleep(for: .milliseconds(950))
            precondition(icon() == initial)
        }
    }

    private static func cardElement(_ id: String, in view: NSView) -> ChatFormControlMarker.MarkerView {
        guard let element = findCardElement(id, in: view) else { preconditionFailure("Missing \(id)") }
        return element
    }

    private static func findCardElement(_ id: String, in view: NSView) -> ChatFormControlMarker.MarkerView? {
        findMarker("card-test-" + id, in: view)
    }

    private static func findMarker(_ id: String, in view: NSView) -> ChatFormControlMarker.MarkerView? {
        if let marker = view as? ChatFormControlMarker.MarkerView, marker.identifier?.rawValue == id { return marker }
        for child in view.subviews {
            if let found = findMarker(id, in: child) { return found }
        }
        return nil
    }
}
