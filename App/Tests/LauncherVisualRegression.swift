import AppKit
import Carbon.HIToolbox
import Contracts
import CoreText
import DirectActions
import LocalStore
import Router
import SwiftUI
import Theme

/// Reuse the signed build's views and the script browser's unordered 2x renderer.
extension ScriptCommandsRegression {
    static func launcherVisuals(_ app: AppModel) async throws {
        let output = URL(filePath: ProcessInfo.processInfo.environment["ASKY_SCRIPT_IMAGES"]!)
        let font = AnswerPairView.valueFont
        let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
        precondition(font.fontName == "DINish-Bold" && font.pointSize == 36)
        precondition(url?.lastPathComponent == "DINish-Bold.ttf" && UsageNumbers.countFont.pointSize == 42)
        for icon in ["magnifyingglass", "arrow.right"] {
            precondition(MingCute.hasSymbol(icon) && MingCute.image(icon).isTemplate)
        }
        app.preferences.snippetsEnabled = true
        app.preferences.useNumberGroupingSeparator = false
        var cards: [NSBitmapImageRep] = []
        var browsers: [NSBitmapImageRep] = []
        var galleries: [NSBitmapImageRep] = []
        print("Font", font.fontName, font.pointSize)
        for scheme in [ColorScheme.light, .dark] {
            NSApp.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
            galleries.append(try await illustrationGallery(scheme))
            try await measureKeys(scheme)
            cards.append(try await answers(app, scheme))
            browsers.append(try await emptyBrowsers(app, scheme))
        }
        try save([galleries], to: output.appending(path: "empty-state-illustrations-gallery-light-dark@2x.png"))
        try save([cards], to: output.appending(path: "calc-dinish-hero-card-light-dark@2x.png"))
        try save([browsers], to: output.appending(path: "keycaps-and-empty-create-light-dark@2x.png"))
        try createChecks(app)
    }

    private static func illustrationGallery(_ scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let samples: [(LauncherIllustration.Symbol, String)] = [
            (.search, L10n.text("无匹配结果")), (.scripts, L10n.text("暂无快捷脚本")),
            (.scriptHistory, L10n.text("暂无脚本运行历史")), (.snippets, L10n.text("暂无文本片段", table: .launcher)),
            (.quicklinks, L10n.text("暂无快速链接", table: .launcher)), (.clipboard, L10n.text("暂无剪贴板历史")),
            (.notepad, L10n.text("暂无笔记", table: .notepad)), (.calendar, L10n.text("暂无日程")),
            (.plugin, L10n.text("尚未安装插件", table: .plugins))
        ]
        precondition(samples.map { $0.0 } == LauncherIllustration.Symbol.allCases)
        let gallery = Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<3) { row in
                GridRow {
                    ForEach(0..<3) { column in
                        let sample = samples[row * 3 + column]
                        SearchEmptyState(title: sample.1, symbol: sample.0)
                            .frame(width: 192, height: 160)
                    }
                }
            }
        }.padding(16)
        let image = try await render(gallery, scheme)
        precondition(image.pixelsWide == 1216 && image.pixelsHigh == 1024)
        // The short layout must keep the label centered and discard the entire illustration.
        let compact = try await render(SearchEmptyState(title: samples[0].1).frame(width: 192, height: 72), scheme)
        func hasContent(_ range: Range<Int>) -> Bool {
            let background = compact.colorAt(x: 0, y: 0)!
            return range.contains { y in
                stride(from: 0, to: compact.pixelsWide, by: 2).contains { x in
                    compact.colorAt(x: x, y: y)! != background
                }
            }
        }
        precondition(!hasContent(0..<48) && hasContent(48..<96) && !hasContent(96..<144))
        print("PASS", scheme, "nine illustrations and compact title")
        return image
    }

    private static func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                         keyCode: UInt16(code))!
    }

    private static func answers(_ app: AppModel, _ scheme: ColorScheme) async throws -> NSBitmapImageRep {
        var copied: [String] = []
        let date = Date(timeIntervalSince1970: 1_798_444_800)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let local = format.string(from: date)
        var models: [LauncherModel] = []
        for (query, result) in [("(128+32)*24", "3840"), ("2.5 km in m", "2500"),
                                ("1798444800000", local), ("1798444800", local), (local, "1798444800")] {
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false,
                                      resultCopier: { copied.append($0); return true })
            model.query = query
            precondition(model.hasAnswerCard && model.selection == 0 && model.secondaryActions.count == 2)
            precondition(model.handleActionKey(key(kVK_Return)))
            precondition(copied.last == result && model.toast?.message == L10n.text("已复制"))
            print("Return", query, result)
            models.append(model)
        }
        precondition(copied.count == models.count)
        let probe = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
        for raw in ["1234", "123456", "1234567", "12345678", "946684800", "13800138000", "1798444800+1"] {
            probe.query = raw
            precondition(probe.timestampConversion == nil)
        }
        for filter in [LauncherFilter.calculator, .conversion] {
            probe.setFilter(filter, query: "1798444800")
            precondition(probe.selectedCalculationAnswer?.answer == local)
        }
        return try await render(VStack(spacing: 8) {
            ForEach(0..<3) { index in
                AnswerPairView(model: models[index], selected: true)
            }
        }.frame(width: LauncherLayout.toolbarWidth - 16).padding(16), scheme)
    }

    private static func createChecks(_ app: AppModel) throws {
        for (command, filter, query) in [("scr", LauncherFilter.scriptSearch, "Daily Report"),
                                         ("sn", .snippets, "Release notes"), ("ql", .quickLinks, "Team page"),
                                         ("ql", .quickLinks, "https://example.com/Docs?q=Ab"),
                                         ("ql", .quickLinks, "HTTP://example.org/Foo")] {
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
            model.onHide = { preconditionFailure("Browser dismissed") }
            model.inputText = command + " "
            precondition(model.filter == filter && model.emptyCreationQuery == nil)
            if filter == .scriptSearch {
                precondition(ScriptCommandBrowser(model: model).emptyTitle == L10n.text("暂无快捷脚本"))
            }
            model.inputText = "  " + query + "  "
            let input = model.inputText
            precondition(model.results.isEmpty && model.emptyCreationQuery == query)
            if filter == .scriptSearch {
                precondition(ScriptCommandBrowser(model: model).emptyTitle == L10n.text("无匹配结果"))
            }
            model.isSearching = true
            precondition(model.emptyCreationAction == nil)
            model.submit(.executeSelection)
            precondition(model.activeForm == nil)
            model.isSearching = false
            precondition(model.primaryLauncherAction?.shortcut == model.actionPreferences.shortcut(.execute).label)
            for save in [false, true] {
                if save { model.performLauncherAction(model.primaryLauncherAction!) }
                else { precondition(model.handleActionKey(key(kVK_Return))) }
                switch model.activeForm {
                case .script(let form):
                    precondition(!form.direct && form.draft.title == query && filter == .scriptSearch)
                    precondition(form.alias.isEmpty)
                    if save { form.draft.script = "echo OK" }
                case .snippet(let form):
                    precondition(!form.direct && form.draft.name == query && filter == .snippets)
                    precondition(form.draft.keyword.isEmpty)
                    if save { form.draft.content = "Snippet" }
                case .quicklink(let form):
                    precondition(!form.direct && form.isNew && filter == .quickLinks)
                    precondition(form.keyword.isEmpty)
                    let link = query.contains("://")
                    precondition(form.name == (link ? "" : query) && form.template == (link ? query : ""))
                    if save {
                        if link { form.name = query } else { form.template = "https://example.com" }
                    }
                default: preconditionFailure("Wrong form")
                }
                let event = save ? key(kVK_Return, .command) : key(kVK_Escape)
                precondition(model.activeForm?.handle(event, model: model) == true)
                precondition(model.activeForm == nil && model.filter == filter && model.inputText == input)
            }
            print("PASS", command, query, "Esc, prefill and save")
        }
    }

    private static func emptyBrowsers(_ app: AppModel, _ scheme: ColorScheme) async throws -> NSBitmapImageRep {
        let width = LauncherLayout.toolbarWidth
        let models = [LauncherFilter.scriptSearch, .snippets, .quickLinks].map { filter in
            let model = LauncherModel(app: app, searchProviders: [], chromeBookmarkAccessAllowed: false)
            model.setFilter(filter, query: filter == .scriptSearch ? "每日简报" : filter == .snippets ? "邮件签名" : "https://example.com/docs")
            precondition(model.emptyCreationAction != nil)
            return model
        }
        let state = LauncherPresentationState()
        state.isPresented = true
        state.hasExpanded = true
        state.maxShellHeight = 300
        let panel = VStack(spacing: 16) {
            HStack(spacing: 20) {
                HotKeyRecorder(label: "⌃⌥⇧⌘ A", allowsPlainKey: false) { _, _, _ in .accepted }
                Spacer()
                Button {} label: { LauncherActionLabel(title: "取消", shortcut: "Esc", tableName: "Localizable") }
                    .buttonStyle(LauncherActionButtonStyle())
                Button {} label: { LauncherActionLabel(title: "保存", shortcut: "⌘ ↩", tableName: "Localizable") }
                    .buttonStyle(LauncherActionButtonStyle())
                Spacer()
                MoreActionRowLabel(icon: .glyph("copy"), title: L10n.text("复制深层链接"), shortcut: "⇧⌘ C")
                    .frame(width: 238)
            }.padding(.horizontal, 16)
            HStack(spacing: 5) {
                ForEach(["⌘", "⇧", "⌥", "⌃", "↩", "⌫", "↑", "↓", "←", "→", "A", "B", "0", "9", "Esc"], id: \.self) {
                    KeycapBadge(key: $0, size: .standard)
                }
            }
            ForEach(models.indices, id: \.self) { index in
                LauncherView(model: models[index], presentation: state)
                    .frame(width: width, height: 300)
                    .background(SolidWindowPalette.settingsDialogBackground(scheme),
                                in: RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius))
            }
        }.frame(width: width).padding(18)
            .background(scheme == .light ? Color.black.opacity(0.045) : Color.clear)
        return try await render(panel, scheme)
    }

    private static func measureKeys(_ scheme: ColorScheme) async throws {
        let keys = ["⌘", "⇧", "⌥", "⌃", "↩", "⌫", "↑", "↓", "←", "→", "Esc"]
            + Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789").map(String.init)
        for size in KeycapBadge.Size.allCases {
            let row = HStack(spacing: 0) {
                ForEach(keys, id: \.self) { key in
                    KeycapBadge(key: key, size: size).frame(width: 48, height: 44)
                }
            }
            let image = try await render(row, scheme)
            precondition(image.pixelsHigh == 88 && image.pixelsWide == keys.count * 96)
            func intensity(_ x: Int, _ y: Int) -> CGFloat {
                image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!.greenComponent
            }
            var centers: [CGFloat] = []
            for (index, label) in keys.enumerated() {
                let x = index * 96 + 48
                let background = intensity(x, 0)
                let visible = (0..<88).filter { abs(intensity(x, $0) - background) > 0.02 }
                let cap = CGFloat(visible.first! + visible.last! + 1) / 4
                let ink = (0..<88).filter { y in
                    (x-22...x+22).contains { abs(intensity($0, y) - background) > 0.26 }
                }
                let center = CGFloat(ink.first! + ink.last! + 1) / 4
                precondition(abs(cap - 22) <= 0.5 && abs(center - cap) <= 1, "\(label) cap \(cap), ink \(center)")
                centers.append(center)
            }
            print("midY", scheme, size, "caps 22, ink", centers.min()!, centers.max()!, centers.prefix(12))
            precondition(centers.max()! - centers.min()! <= 1)
        }
    }
}
