#if DEBUG
import SwiftUI

private struct Entry: Identifiable {
    let id = UUID()
    let name: String
    var icon: String?
}

struct DSBlockGallery: View {
    var exporting = false
    @State private var folders = [Entry(name: "~/Documents"), Entry(name: "~/Developer"), Entry(name: "~/Desktop")]
    @State private var rules = [Entry(name: "node_modules"), Entry(name: "*.log"), Entry(name: ".git")]
    @State private var pattern = ""
    @State private var commands: [DSCommandTableBlock.Command] = [
        .init(id: "history", title: "Clipboard History", icon: .clipboard, alias: "cbbb", shortcut: "⌃⇧ V", instructions: ""),
        .init(id: "paste", title: "Paste Sequentially", icon: .clipboard, instructions: ""),
        .init(id: "reset", title: "Reset Paste Sequence", icon: .clipboard),
        .init(id: "apps", title: "Applications", icon: .applications, alias: "app", instructions: "")
    ]
    @State private var groups: [DSCommandTableBlock.Section] = [
        .init(id: "apps", title: "Applications", icon: .applications, children: [
            .init(id: "notes", title: "Notes", icon: .notepad, alias: "notes"),
            .init(id: "calendar", title: "Calendar", icon: .calendar)
        ]),
        .init(id: "extensions", title: "Extensions", icon: .plugins, children: [
            .init(id: "chat", title: "AI Chat", icon: .aiChat, alias: "ai", shortcut: "⌥ Space"),
            .init(id: "snippets", title: "Search Snippets", icon: .snippets, shortcut: "⌃⌥ N"),
            .init(id: "links", title: "Create Quicklink", icon: .quicklinkCreate, enabled: false)
        ], expanded: true),
        .init(id: "system", title: "System Settings", icon: .systemSettings, children: [
            .init(id: "appearance", title: "Appearance", icon: .systemSettings, enabled: false),
            .init(id: "keyboard", title: "Keyboard", icon: .shortcuts, enabled: false)
        ])
    ]
    private static let pool: [DSReorderableListBlock.Item] = [
        .init(id: "define", title: "Define Word", icon: .notepadSearch, category: "Dictionary"),
        .init(id: "snippets", title: "Search Snippets", icon: .snippets, category: "Snippets"),
        .init(id: "web", title: "Google Search", icon: .browserHistory, category: "Web Searches"),
        .init(id: "ai", title: "Quick AI", icon: .ai, category: "AI"),
        .init(id: "files", title: "Search Files", icon: .files, category: "File Search"),
        .init(id: "links", title: "Search Quicklinks", icon: .quickLinks, category: "Quicklinks")
    ]
    @State private var fallbacks = Array(pool.prefix(4))
    @State private var period = "All Time"
    @State private var metricTab = "Overview"
    @State private var columns = 3
    @State private var expanded = true
    private var metrics: [DSMetricOverviewBlock.Metric] {
        let recent = period == "Last 7 Days"
        if metricTab == "Activity" {
            return [.init(title: "Sessions", value: recent ? "12" : "186"),
                    .init(title: "Active Days", value: recent ? "5" : "62"),
                    .init(title: "Longest Streak", value: recent ? "3" : "14", unit: "days")]
        }
        return [.init(title: "WPM", value: recent ? "138" : "126"),
                .init(title: "Time Saved", value: recent ? "8" : "94", unit: "min"),
                .init(title: "Total Words", value: recent ? "984" : "12,804")]
    }
    @State private var requests: Set<String> = ["Local AI"]
    private let connections = [Entry(name: "Local AI", icon: "brain"), Entry(name: "Accessibility", icon: "lock"),
                               Entry(name: "Screen Recording", icon: "macwindow")]

    private func record(_ id: String, _: UInt32, _: UInt32, _ label: String) -> HotKeyApplyResult {
        let rows = commands + groups.flatMap(\.children)
        guard let other = rows.first(where: { $0.id != id && $0.shortcut == label }) else { return .accepted }
        return .rejected(String(format: NSLocalizedString("与「%@」冲突", comment: ""), other.title))
    }

    var body: some View {
        DSSettingsPreview()
        DSDialogPreview().padding(.vertical, DSSpacing.xxl).frame(maxWidth: .infinity)
        DSCompactListBlock(title: "Search Scopes", subtitle: "Folders included in file search.",
                                 items: folders, empty: "No folders") {
            DSButton(title: "Add Folder", style: .iconOnly, icon: "plus") {
                folders.append(Entry(name: "~/Projects/Workspace \(folders.count + 1)"))
            }
        } row: { item in
            DSCompactListRow(title: item.name, icon: "folder", remove: { folders.removeAll { $0.id == item.id } })
        }
        DSCompactListBlock(title: "Ignore Patterns", subtitle: "Exclude matching files and folders.",
                                 items: rules, empty: "No patterns") {
            DSInput(text: $pattern, placeholder: "Add pattern…", size: .compact) {
                let value = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, !rules.contains(where: { $0.name == value }) else { return }
                rules.append(Entry(name: value))
                pattern.removeAll()
            }.frame(width: DSSizing.ruleField)
        } row: { item in
            DSCompactListRow(title: item.name, remove: { rules.removeAll { $0.id == item.id } },
                             hovered: exporting && item.id == rules.first?.id)
        }
        DSCommandTableBlock(content: .module("Commands", $commands), hoveredShortcut: exporting ? "history" : nil,
                            initiallyExpanded: exporting ? ["apps"] : [], record: record)
        DSCommandTableBlock(content: .groups($groups), record: record)
        DSReorderableListBlock(title: "Fallback Commands", addTitle: "Add Fallback Command",
                               items: $fallbacks, candidates: Self.pool, hovered: exporting ? "define" : nil)
        DSVisualPickerBlock(title: "Window Mode", selection: $expanded,
                            options: [(false, "Compact"), (true, "Expanded")], inline: true) { large, selected in
            DSWindowThumbnail(large: large, selected: selected)
        }
        DSVisualPickerBlock(title: "Column Count", selection: $columns, options: (3...6).map { ($0, String($0)) }) {
            DSGridThumbnail(columns: $0, selected: $1)
        }
        DSMetricOverviewBlock(title: "Statistics", period: $period, periods: ["All Time", "Last 7 Days"],
                              tab: $metricTab, tabs: ["Overview", "Activity"], metrics: metrics)
        DSConnectionListBlock(heading: "Connections & permissions", items: connections, title: { $0.name }, icon: { $0.icon }) { item in
            HStack(spacing: DSSpacing.sm) {
                if requests.contains(item.name) { DSTag(title: "Connected", tone: .success) }
                DSButton(title: requests.contains(item.name) ? "Disconnect" : "Connect") {
                    if !requests.insert(item.name).inserted { requests.remove(item.name) }
                }
            }
        }
    }
}

struct DSDialogPreview: View {
    @State private var source = "Detect Language"
    @State private var target = "English"
    @State private var output = "Show in Asky"
    @State private var name = "Translate to English"
    @State private var savedName = "Translate to English"
    private let languages = ["English", "French", "Japanese"]

    var body: some View {
        DSSettingsDialogTemplate(
            title: "New Translate Command",
            width: SettingsMetrics.dialogWidthStandard, primaryTitle: "Create Command",
            primaryDisabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryAction: { savedName = name }, cancelTitle: "Cancel", close: { name = savedName }
        ) {
            DSSectionCard {
                DSCell(title: "Translate From", subtitle: "Language to translate from") {
                    DSSelect(selection: $source, options: (["Detect Language"] + languages).map { ($0, $0) })
                }
                DSCell(title: "Translate To", subtitle: "Language to translate to") {
                    DSSelect(selection: $target, options: languages.map { ($0, $0) })
                }
                DSCell(title: "Output Behavior", subtitle: "Where to put the translation") {
                    DSSelect(selection: $output, options: ["Show in Asky", "Copy to Clipboard"].map { ($0, $0) })
                }
            }
            DSSectionCard {
                DSCell(title: "Command Name") {
                    DSInput(text: $name, placeholder: "Command Name").frame(width: DSSizing.ruleField)
                }
            }
        }
    }
}

private struct DSWindowThumbnail: View {
    let large: Bool
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        LinearGradient(colors: selected ? [DSColor.Surface.tagSuccess, DSColor.Surface.brand(scheme), DSColor.Text.accent]
                                        : [DSColor.Border.default, DSColor.Text.quaternary, DSColor.Icon.primary],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    HStack(spacing: DSSpacing.xs) {
                        Image(mingCute: "magnifyingglass", size: DSSpacing.sm)
                        DSRadius.shape(DSRadius.xs).fill(DSColor.Surface.track)
                            .frame(width: DSSizing.thumbWidth, height: DSSpacing.xs)
                        Spacer()
                    }
                    if large {
                        ForEach(0..<3, id: \.self) { _ in
                            DSRadius.shape(DSRadius.xs).fill(DSColor.Surface.controlFill)
                                .frame(height: DSSpacing.sm)
                        }
                    }
                }.padding(DSSpacing.accessoryGap).foregroundStyle(DSColor.Icon.secondary)
                    .background(DSColor.Surface.card, in: DSRadius.shape(DSRadius.sm))
                    .dsElevation(.card).padding(.horizontal, DSSpacing.xxl)
            }
            .frame(width: DSSizing.previewWidth, height: DSSizing.windowPreviewHeight)
            .clipShape(DSRadius.shape(DSRadius.xl))
    }
}

private struct DSSettingsPreview: View {
    @Environment(\.colorScheme) private var scheme
    @State private var search = ""
    @State private var subpage = false
    @State private var tab = SettingsTab.general
    @State private var launch = true
    @State private var menu = false
    @State private var duration = "After 90 seconds"
    @State private var theme = "Asky Dark"
    @State private var shortcut = "⇧ Q"
    private let themes = ["Asky Dark", "Midnight", "Graphite"]

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            sidebar
            DSColor.Border.divider.frame(width: DSBorderWidth.regular)
            if subpage {
                DSSettingsSubpageTemplate(title: "Appearance", back: { subpage = false }) {
                    DSModuleHeroBlock(title: "Appearance", subtitle: "Choose a theme for Asky.") {
                        SettingsSidebarIcon(tab: .general, size: DSSizing.heroIcon)
                    }
                    DSFormCardBlock {
                        DSCell(title: "Dark Theme") { DSSelect(selection: $theme, options: themes.map { ($0, $0) }) }
                        DSCell(title: "Follow System") { DSSwitch(title: "Follow System", isOn: $launch) }
                    }
                }
            } else {
                DSSettingsPageTemplate(tab: tab, action: SettingsPageIconAction(
                    image: Image(mingCute: "arrow.clockwise", size: DSSizing.compactIcon),
                    title: "Reset", identifier: "gallery-reset", action: reset)) {
                    if tab == .general {
                        general
                    } else {
                        DSFormCardBlock {
                            DSCell(title: tab.title) { DSSwitch(title: tab.title, isOn: $menu) }
                            DSCell(title: "Hotkey") { DSHotKeyField(value: $shortcut, defaultValue: "⇧ Q", reset: { shortcut = "⇧ Q" }) }
                            DSNavigationCell(title: "Appearance", detail: theme) { subpage = true }
                        }
                    }
                }
            }
        }
        .frame(height: DSSizing.previewHeight)
        .background(DSColor.Background.canvas)
        .clipShape(DSRadius.shape(DSRadius.window))
        .overlay { DSRadius.shape(DSRadius.window).strokeBorder(DSColor.Border.default, lineWidth: DSBorderWidth.thin) }
        .dsElevation(.card)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: DSSpacing.sm) {
            DSInlineSearchField(text: $search)
            AskyScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                    ForEach(SettingsSidebarGroup.allCases) { group in
                        let tabs = group.tabs.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                        if !tabs.isEmpty {
                            DSLabel(group.title).dsTextStyle(.sectionHeader, color: DSColor.Text.tertiary)
                                .padding(.leading, DSSpacing.sm).padding(.top, DSSpacing.sm)
                            ForEach(tabs) { item in
                                Button { tab = item; subpage = false } label: {
                                    HStack(spacing: DSSizing.cellIconSpacing) {
                                        SettingsSidebarIcon(tab: item)
                                        DSLabel(item.title).dsTextStyle(.body).lineLimit(1)
                                        Spacer(minLength: DSSpacing.none)
                                    }
                                    .padding(.horizontal, DSSpacing.sm)
                                    .frame(height: DSSizing.formInputHeight)
                                    .background(item == tab ? DSColor.Surface.controlFill : DSColor.Border.none,
                                                in: DSRadius.shape(DSRadius.md)).contentShape(Rectangle())
                                }.buttonStyle(.pressless)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, DSSpacing.md).padding(.top, DSSpacing.lg)
        .frame(width: DSSizing.previewSidebar)
        .background(alignment: .bottom) {
            DSColor.Background.grouped.overlay(alignment: .bottom) { DSColor.sidebarGlow(scheme) }
        }
    }

    private var general: some View {
        Group {
            DSFormCardBlock {
                DSCell(title: "Open at Login") { DSSwitch(title: "Open at Login", isOn: $launch) }
                DSCell(title: "Show in Menu Bar") { DSSwitch(title: "Show in Menu Bar", isOn: $menu) }
                DSCell(title: "Asky Hotkey") { DSHotKeyField(value: $shortcut, title: "Asky Hotkey", defaultValue: "⇧ Q", reset: { shortcut = "⇧ Q" }) }
            }
            DSFormCardBlock(heading: "Launcher") {
                DSCell(title: "Pop to Root Search", subtitle: "Return to the main search after closing the window.") {
                    DSSelect(selection: $duration, options: ["Immediately", "After 90 seconds", "Never"].map { ($0, $0) })
                }
                DSNavigationCell(title: "Appearance", detail: theme) { subpage = true }
            }
            DSFormCardBlock {
                DSNavigationCell(title: "Commands", icon: "command") { tab = .commands }
            }
        }
    }

    private func reset() {
        launch = true
        menu = false
        duration = "After 90 seconds"
        shortcut = "⇧ Q"
        theme = themes[0]
    }
}
#endif
