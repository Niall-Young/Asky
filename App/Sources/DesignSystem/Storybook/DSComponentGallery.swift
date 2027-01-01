#if DEBUG
import SwiftUI

struct DSComponentGallery: View {
    @State private var enabled = true
    @State private var alternate = false
    @State private var busy = false
    @State private var search = ""
    @State private var secret = ""
    @State private var pattern = ""
    @State private var launcherName = "Asky"
    @State private var name = "Asky"
    @State private var path = "~/Documents"
    @State private var shortcut = "⇧ Q"
    @State private var specimen = 1
    @State private var gap = 16
    @State private var zoom = 80
    @State private var instructions = ""
    @State private var theme = "Asky Dark"
    @State private var scope = "Global"
    @State private var folders = ["Documents", "Desktop"]
    @State private var details = false
    @State private var icon = "link"

    private let themes = ["Asky Dark", "Midnight", "Graphite", "System"]

    var body: some View {
        DSFormCardBlock(heading: "Buttons & switches") {
            DSCell(title: "Button", subtitle: "24 pt") {
                HStack(spacing: DSSpacing.sm) {
                    DSButton(title: "Refresh", loading: busy) { busy = true }
                    DSButton(title: "Save", style: .primaryAccent) { busy = true }
                    DSButton(title: "Delete") { pattern.removeAll() }
                    DSButton(title: "Add", style: .iconOnly, icon: "plus") { addFolder() }
                    DSButton(title: "Back", style: .liquidGlassCircle, icon: "chevron.left") { details = false }
                }
            }
            DSCell(title: "Shortcut") {
                HStack(spacing: DSSpacing.sm) {
                    DSButton(title: "Open", style: .dialogSubmit, dialogShortcut: .enter) { details = true }
                    DSButton(title: "Create Command", style: .dialogSubmit, loading: busy) { busy = true }
                }
            }
            DSCell(title: "Loading") {
                HStack(spacing: DSSpacing.md) {
                    DSButton(title: "Syncing", loading: true) {}
                    DSButton(title: "Saving", style: .primaryAccent, loading: true) {}
                    DSButton(title: "Refresh", style: .iconOnly, icon: "arrow.clockwise", loading: true) {}
                    DSButton(title: "Unavailable") {}.disabled(true)
                    DSSwitch(title: "Loading", isOn: $busy)
                }
            }
            DSCell(title: "Switch", subtitle: "36 × 16 pt") {
                HStack(spacing: DSSpacing.lg) {
                    DSSwitch(title: "Enabled", isOn: $enabled)
                    DSSwitch(title: "Alternate", isOn: $alternate)
                    DSSwitch(title: "Disabled", isOn: .constant(true)).disabled(true)
                }
            }
            DSCell(title: "Checkbox") {
                HStack(spacing: DSSpacing.lg) {
                    checkboxes("Neutral", .neutral)
                    checkboxes("Accent", .accent)
                }
            }
            DSCell(title: "Tag") {
                HStack(spacing: DSSpacing.sm) {
                    ForEach(DSTag.Tone.allCases, id: \.self) { tone in
                        DSTag(title: tone.rawValue.capitalized, tone: tone)
                    }
                }
            }
        }
        .task(id: busy) {
            guard busy else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { busy = false }
        }
        DSFormCardBlock(heading: "Feedback") {
            VStack(spacing: DSSpacing.md) {
                DSFeedback(message: L10n.text("安装插件"), kind: .loading, surface: .overlay)
                DSFeedback(message: L10n.text("未读取到选中文本", table: .quickActions), kind: .neutral, surface: .overlay)
                DSFeedback(message: L10n.text("复制成功"), kind: .success, surface: .overlay)
                DSFeedback(message: L10n.text("需要辅助功能权限"), kind: .warning,
                           actions: [.init(title: L10n.text("去授权")) {}], surface: .overlay)
                DSFeedback(message: L10n.text("请检查 Apple 翻译的语言包或切换到 AI 模型", table: .quickActions),
                           actions: [.init(title: L10n.text("重试")) {}, .init(title: L10n.text("打开设置")) {}],
                           surface: .overlay)
                    .frame(maxWidth: StatusToastLayout.quickWidth)
                DSFeedback(message: L10n.text("图片加载失败"), actions: [.init(title: L10n.text("重试")) {}])
            }
            .frame(maxWidth: .infinity)
            .padding(DSSpacing.lg)
        }
        fields
        DSFormCardBlock(heading: "Values") {
            DSCell(title: "Slider") {
                DSSlider(value: $gap, range: 0...32, unit: " pt").frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Stepper") { DSStepper(value: $zoom, range: 50...100, unit: "%") }
            DSCell(title: "Progress") {
                DSProgressBar(fraction: Double(zoom) / 100).frame(width: DSSizing.addField * 2)
            }
        }
        DSFormCardBlock(heading: "Cells") {
            DSCell(title: "Open at Login", icon: "power") { DSSwitch(title: "Open at Login", isOn: $enabled) }
            DSCell(title: "Search History", subtitle: "Keep recent searches and show them when the search field is empty.") {
                DSButton(title: "Reset") { search.removeAll() }
            }
            DSDisclosureCell(title: "Search Scopes", detail: String(folders.count), expanded: $details) {
                DSCell(title: "Include subfolders") { DSSwitch(title: "Include subfolders", isOn: $alternate) }
            }
            DSAddActionCell(title: "Add Search Scope", action: addFolder)
        }
        DSFormCardBlock(heading: "Compact rows", inset: DSSpacing.md) {
            VStack(spacing: DSSpacing.none) {
                ForEach(folders, id: \.self) { folder in
                    DSCompactListRow(title: folder, icon: "folder",
                                     remove: { folders.removeAll { $0 == folder } })
                }
            }.padding(.top, DSSpacing.sm).padding(.bottom, DSSpacing.accessoryGap)
        }
    }

    private struct CheckboxSample: View {
        let label: String
        let style: DSCheckbox.Style
        @State var value: DSCheckboxValue

        var body: some View {
            DSCheckbox(title: label, value: Binding(get: { value }, set: { next in
                value = value == .on ? .mixed : value == .mixed ? .off : next
            }), style: style)
        }
    }

    private func checkboxes(_ label: String, _ style: DSCheckbox.Style) -> some View {
        HStack(spacing: DSSpacing.xs) {
            DSLabel(label).dsTextStyle(.caption, color: DSColor.Text.secondary)
            ForEach(DSCheckboxValue.allCases, id: \.self) { initial in
                CheckboxSample(label: label, style: style, value: initial)
            }
            DSCheckbox(title: label, value: .constant(.on), style: style, isDisabled: true)
        }
    }

    private var fields: some View {
        DSFormCardBlock(heading: "Fields & selection") {
            DSCell(title: "Compact", subtitle: "26 pt") {
                HStack(spacing: DSSpacing.sm) {
                    DSInlineSearchField(text: $search, placeholder: "Search")
                    DSInput(text: $pattern, placeholder: "Add pattern…", size: .compact)
                }.frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Name") {
                DSInput(text: $name, placeholder: "Name").frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Launcher field (bordered)") {
                DSInput(text: $launcherName, placeholder: "Name", variant: .launcher).frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "API Key") {
                DSSecureField(title: "API Key", text: $secret, placeholder: "")
                    .frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Path") {
                DSPathField(path: $path, placeholder: "Directory") {
                    path = path == "~/Documents" ? "~/Desktop" : "~/Documents"
                }.frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Hotkey") { DSHotKeyField(value: $shortcut, defaultValue: "⇧ Q", reset: { shortcut = "⇧ Q" }) }
            DSCell(title: "Icon picker") {
                DSIconInput(text: $name, placeholder: L10n.text("名称"),
                            picker: DSIconPicker(symbols: QuicklinkIconCatalog.symbols, selection: $icon))
                    .frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Inline select") { DSSelect(selection: $theme, options: themes.map { ($0, $0) }) }
            DSCell(title: "Field select") {
                DSSelect(selection: $theme, options: themes.map { ($0, $0) }, style: .field)
                    .frame(width: DSSizing.addField * 2)
            }
            DSCell(title: "Shortcut scope") {
                HStack(spacing: DSSpacing.lg) {
                    DSSegmentedControl(selection: $scope, options: [("Global", "Global"), ("Local", "In App")])
                    DSSegmentedControl(selection: $specimen, options: [(0, "Aa"), (1, "Aa"), (2, "Aa")], style: .square)
                }
            }
            HStack(alignment: .top, spacing: DSSpacing.md) {
                DSLabel("Multiline").dsTextStyle(.cellTitle).padding(.top, DSSpacing.sm)
                Spacer()
                DSMultilineField(text: $instructions, placeholder: "Add custom instructions…")
                    .frame(width: DSSizing.addField * 2)
            }.padding(DSSpacing.lg).dsRowBoundary()
        }
    }

    private func addFolder() {
        var index = folders.count + 1
        while folders.contains("Folder \(index)") { index += 1 }
        folders.append("Folder \(index)")
    }
}
#endif
