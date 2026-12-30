#if DEBUG
import SwiftUI
import Contracts
import LocalStore
import Router

enum DSLauncherScene: String, CaseIterable {
    case window = "整窗预览", commands = "搜索与列表", detail = "详情与网格"
    case answers = "计算与换算", actions = "动作面板", forms = "表单", states = "反馈与空态"
}

/// Only value data crosses the split. Focus, hover, menu anchors and scroll positions stay local.
@MainActor @Observable
final class DSLauncherSamples {
    var query = ""
    var command = 0
    var compact = false
    var menuQuery = ""
    var menuIndex = 0
    var document = 0
    var tile = 1
    var symbol = "link"
    var answer = 0
    var values = ["name": "林知远", "category": "设计", "date": "2026-12-30",
                  "path": "~/Documents/Asky/工作区/产品设计/设计评审/2026/十二月/交互说明.md",
                  "pinned": "true", "notes": "周五下午三点，讨论新版搜索与快捷操作。"]
    var actionQuery = ""
    var actionIndex = 0

    struct Command: Identifiable {
        let title: String
        let subtitle: String
        let kind: String
        let alias: String
        var id: String { kind }
        var result: SearchResult {
            SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: kind),
                         title: title, subtitle: subtitle, actions: [.open])
        }
    }

    static let commands: [Command] = [
        .init(title: "搜索文件", subtitle: "文件与文件夹", kind: "files", alias: "ff"),
        .init(title: "搜索日历", subtitle: "日程", kind: "calendar-search", alias: "cal"),
        .init(title: "搜索联系人", subtitle: "通讯录", kind: "contacts", alias: "people"),
        .init(title: "搜索备忘录", subtitle: "笔记", kind: "notepad-search", alias: "notes"),
        .init(title: "搜索浏览器历史记录", subtitle: "浏览器", kind: "browserHistory", alias: "web"),
        .init(title: "搜索文本片段", subtitle: "文本片段", kind: "snippets", alias: "snip"),
        .init(title: "搜索脚本命令", subtitle: "脚本", kind: "script-search", alias: "run")
    ]

    var results: [Command] {
        Self.commands.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || $0.alias.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query) }
    }

    func move(_ delta: Int) {
        guard let next = MenuSelectionNavigation.clampedIndex(current: command, count: results.count, delta: delta),
              next != command else { return }
        command = next
    }
}

struct DSLauncherGallery: View {
    @Bindable var samples: DSLauncherSamples
    let scenes: [DSLauncherScene]

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xxl) {
            ForEach(scenes, id: \.self) { scene in
                VStack(alignment: .leading, spacing: DSSpacing.md) {
                    DSLabel(scene.rawValue).dsTextStyle(.pageTitle)
                    switch scene {
                    case .window: DSLauncherWindowSample(samples: samples)
                    case .commands: DSLauncherSearchSample(samples: samples)
                    case .detail: DSLauncherDetailSample(samples: samples)
                    case .answers: DSLauncherAnswersSample(samples: samples)
                    case .actions: DSLauncherWindowSample(samples: samples, showActions: true)
                    case .forms: DSLauncherFormsSample(samples: samples)
                    case .states: DSLauncherStatesSample(samples: samples)
                    }
                }
            }
        }
        .foregroundStyle(DSColor.Text.primary)
    }
}

/// Use the panel's own AppKit substrate behind the same clipped SwiftUI content.
/// This host never orders a window or changes the app-wide material preference.
private struct LauncherGallerySurface: NSViewRepresentable {
    let assemble: (NSView) -> NSView
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> NSView {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: DSLauncherSizing.width, height: DSLauncherSizing.expanded))
        let surface = assemble(content)
        WindowSurface.updateCorners(of: surface, radius: DSRadius.launcherWindow, circular: true)
        return surface
    }

    func updateNSView(_ view: NSView, context: Context) {
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    }
}

extension EnvironmentValues {
    @Entry var launcherSampleHover = true
}

struct LauncherGalleryWindow<Content: View>: View {
    @Bindable var samples: DSLauncherSamples
    var height = DSLauncherSizing.expanded
    var showActions = false
    var supportsActions = false
    var contact: SearchResult? = nil
    @ViewBuilder let content: Content
    @Environment(\.dsGlassOverride) private var override
    @State private var toggled = false
    @State private var appMenu = false
    @State private var navigation = MoreActionsNavigation()
    private var presented: Bool { canPresentActions && showActions != toggled && !appMenu }

    private var canPresentActions: Bool { contact != nil || (supportsActions && !samples.results.isEmpty) }

    private var actions: [LauncherAction] {
        let filter = ActionMenuSearch(samples.actionQuery)
        if let contact {
            return ContactsLauncherDomain.contactActions(for: contact, create: nil, supportsFaceTimeAudio: false)
                .filter { filter.matches($0.localizedTitle) }
        }
        let results = samples.results
        guard results.indices.contains(samples.command) else { return [] }
        let item = results[samples.command]
        let id = item.kind
        guard let url = AskyCommandLink(.command, id).url else { return [] }
        let items: [LauncherAction] = [
            .init(title: "编辑快捷指令", icon: "edit-3", shortcut: nil, kind: .editCommand(id)),
            .init(title: "复制深层链接", icon: "copy", shortcut: LocalShortcutAction.copyCommandLink.defaultShortcut.label,
                  kind: .copyCommandLink(url), table: .localizable, group: .configure),
            .init(title: "置顶", icon: "pin", shortcut: nil,
                  kind: .togglePinInLauncher(.searchCommand, id, item.title), group: .configure),
            .init(title: "重置排序权重", icon: "arrow.counterclockwise", shortcut: nil,
                  kind: .resetLauncherRanking(.searchCommand, id), group: .configure),
            .init(title: "停用", icon: "forbid", shortcut: nil, kind: .disableCommand(id))
        ]
        return items.filter { filter.matches($0.localizedTitle) }
    }

    var body: some View {
        window(glass: override ?? WindowSurface.usesNativeGlass)
            .launcherMenus(enabled: true, presented: presented, menuActions: { actions }) { height, rows in
                DSLauncherActionPanel(presented: presented, focusSearch: !showActions, menuHeight: height, shortcut: LocalShortcutAction.launcherMore.defaultShortcut.label, actions: rows,
                                      query: $samples.actionQuery, selection: $samples.actionIndex, navigation: navigation,
                                      toggle: toggle, perform: { _ in dismiss() })
            } appMenu: { anchor in
                LauncherAppMenuOverlay(anchor: anchor, isPresented: $appMenu,
                                       actions: .init(settingsShortcut: "⌘ ,", openSettings: {}, openAbout: {},
                                                      openURL: { _ in }, quit: {}), onWillOpen: dismiss)
            }
            .frame(width: DSLauncherSizing.width, height: height, alignment: .top)
            .onKeyPress(keys: ["k"]) { key in
                guard canPresentActions, key.modifiers.contains(.command) else { return .ignored }
                toggle()
                return .handled
            }
            .onKeyPress(keys: [.downArrow, .upArrow]) { key in
                guard presented else { return .ignored }
                let delta = key.key == .downArrow ? 1 : -1
                if let next = MenuSelectionNavigation.clampedIndex(current: samples.actionIndex,
                                                                   count: actions.count, delta: delta),
                   next != samples.actionIndex {
                    samples.actionIndex = next
                    navigation.revealFromKeyboard(next)
                }
                return .handled
            }
            .onChange(of: samples.actionQuery) { samples.actionIndex = 0 }
            .onExitCommand {
                if appMenu || presented { dismiss() }
                else { samples.query = "" }
            }
    }

    private func window(glass: Bool) -> some View {
        DSLauncherShell(height: height) { content.environment(\.launcherSampleHover, !presented && !appMenu) }
            .background {
                LauncherGallerySurface { content in
                    let surface: NSView
                    if glass {
                        surface = WindowSurface.glassContentView(content, cornerRadius: DSRadius.launcherWindow)
                    } else {
                        let fallback = LegacySurfaceContainerView(frame: content.frame)
                        fallback.install(content, cornerRadius: DSRadius.launcherWindow)
                        surface = fallback
                    }
                    return surface
                }
                .id(glass).allowsHitTesting(false)
            }
    }

    private func toggle() {
        appMenu = false
        toggled.toggle()
        samples.actionQuery = ""
        samples.actionIndex = 0
    }

    private func dismiss() {
        appMenu = false
        toggled = showActions
    }
}
#endif
