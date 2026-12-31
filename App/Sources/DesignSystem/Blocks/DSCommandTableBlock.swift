import SwiftUI

// SwiftUI can read a retiring editor during a later layout pass. Hold a value
// snapshot for those reads and never recreate a removed row or ended draft.
extension Binding {
    @MainActor func dsRow<Row: Identifiable>(_ snapshot: Row) -> Binding<Row> where Value == [Row] {
        Binding<Row>(get: {
            wrappedValue.first { $0.id == snapshot.id } ?? snapshot
        }, set: { row, transaction in
            var items = wrappedValue
            guard let index = items.firstIndex(where: { $0.id == snapshot.id }) else { return }
            items[index] = row
            self.transaction(transaction).wrappedValue = items
        })
    }
}

extension Binding where Value == String? {
    func dsText(or snapshot: String) -> Binding<String> {
        Binding<String>(get: { wrappedValue ?? snapshot }, set: { text in
            guard wrappedValue != nil else { return }
            wrappedValue = text
        })
    }
}

extension EnvironmentValues {
    @Entry var dsCommandDimmed = false
}

private struct DSCommandAppearance: ViewModifier {
    @Environment(\.isEnabled) private var available
    let enabled: Bool

    func body(content: Content) -> some View {
        let dimmed = !available || !enabled
        // Style the complete row without disabling its checkbox or re-enable menu.
        content.environment(\.dsCommandDimmed, dimmed)
            .grayscale(dimmed ? 1 : 0)
            .opacity(dimmed ? DSColor.Interaction.disabledOpacity : 1)
            .animation(nil, value: dimmed)
    }
}

extension View {
    func dsCommandAppearance(enabled: Bool) -> some View {
        modifier(DSCommandAppearance(enabled: enabled))
    }
}

struct DSCommandTableBlock: View {
    struct Command: Identifiable {
        let id: String
        let title: String
        let icon: LauncherFunctionIcon.Kind
        var alias = ""
        var shortcut = ""
        var enabled = true
        var instructions: String?

        func matches(_ query: String) -> Bool {
            query.isEmpty || [title, alias, shortcut].contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let icon: LauncherFunctionIcon.Kind
        var children: [Command]
        var expanded = false

        var selection: DSCheckboxValue {
            get { .aggregate(children.map(\.enabled)) }
            set { for index in children.indices { children[index].enabled = newValue == .on } }
        }
    }

    enum Content {
        case module(String, Binding<[Command]>)
        case groups(Binding<[Section]>)
    }

    let content: Content
    var hoveredShortcut: Command.ID?
    var initiallyExpanded: Set<String> = []
    var record: ((Command.ID, UInt32, UInt32, String) -> HotKeyApplyResult)?
    var query: String = ""

    private func shortcutWidth(_ commands: [Command]) -> CGFloat {
        commands.reduce(DSSizing.shortcutColumn) { max($0, DSKeycaps.width(for: $1.shortcut) + DSSizing.shortcutAccessory) }
    }

    var body: some View {
        switch content {
        case let .module(heading, commands):
            DSFormCardBlock(heading: heading, inset: DSSpacing.cardRowHorizontalPadding) {
                rows(commands, nested: false, search: query)
                    .environment(\.dsShortcutWidth, shortcutWidth(commands.wrappedValue))
            }
        case let .groups(groups):
            VStack(spacing: DSSpacing.sectionGap) {
                ForEach(groups.wrappedValue) { section in
                    let search = section.title.localizedCaseInsensitiveContains(query) ? "" : query
                    if search.isEmpty || section.children.contains(where: { $0.matches(search) }) {
                        group(groups.dsRow(section), search: search)
                    }
                }
            }
        }
    }

    private func group(_ section: Binding<Section>, search: String) -> some View {
        let group = section.wrappedValue
        let expanded = query.isEmpty ? section.expanded : .constant(true)
        return DSFormCardBlock(inset: DSSpacing.cardRowHorizontalPadding) {
            HStack(spacing: DSSpacing.sm) {
                DSDisclosureTitle(title: group.title, icon: group.icon, expanded: expanded, fillsRow: true)
                DSCheckbox(title: group.title, value: section.selection, isDisabled: group.children.isEmpty)
            }
            .dsCommandAppearance(enabled: group.selection != .off)
            .frame(height: DSSizing.commandRow)
            .padding(.leading, DSSpacing.cardRowHorizontalPadding).padding(.trailing, DSSizing.checkInset)
            DSDisclosureContent(expanded: expanded.wrappedValue) {
                DSCommandColumns {
                    DSLabel("Name").dsTextStyle(.caption, color: DSColor.Text.tertiary)
                } alias: {
                    DSLabel("Alias").dsTextStyle(.caption, color: DSColor.Text.tertiary)
                        .padding(.leading, DSSpacing.sm)
                } shortcut: {
                    DSLabel("Hotkey").dsTextStyle(.caption, color: DSColor.Text.tertiary)
                } check: {
                    DSColor.Border.none
                }
                .frame(height: DSSizing.buttonHeight).dsRowBoundary()
                rows(section.children, nested: true, search: search)
            }
            .environment(\.dsShortcutWidth, shortcutWidth(group.children))
        }
    }

    private func rows(_ commands: Binding<[Command]>, nested: Bool, search: String) -> some View {
        ForEach(commands.wrappedValue) { command in
            if command.matches(search) {
                DSCommandRow(command: commands.dsRow(command), nested: nested, record: record,
                             hoveredShortcut: hoveredShortcut == command.id, expanded: initiallyExpanded.contains(command.id))
            }
        }
    }
}

private extension EnvironmentValues {
    @Entry var dsShortcutWidth = DSSizing.shortcutColumn
}

private struct DSCommandColumns<Title: View, Alias: View, Shortcut: View, Check: View>: View {
    @Environment(\.dsShortcutWidth) private var shortcutWidth
    @ViewBuilder var title: () -> Title
    @ViewBuilder var alias: () -> Alias
    @ViewBuilder var shortcut: () -> Shortcut
    @ViewBuilder var check: () -> Check

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            title().frame(maxWidth: .infinity, alignment: .leading)
            // Reserve the inset outside the slot so its text keeps the original column origin.
            alias().frame(width: DSSizing.aliasColumn, alignment: .leading)
                .padding(.trailing, DSSpacing.sm)
            shortcut().frame(width: shortcutWidth, alignment: .leading)
            check().frame(width: DSSizing.iconButtonSize)
        }
        .padding(.leading, DSSpacing.cardRowHorizontalPadding).padding(.trailing, DSSizing.checkInset)
    }
}

private struct DSCommandRow: View {
    @Binding var command: DSCommandTableBlock.Command
    let nested: Bool
    let record: ((String, UInt32, UInt32, String) -> HotKeyApplyResult)?
    let hoveredShortcut: Bool
    @State var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.none) {
            DSCommandColumns {
                title
            } alias: {
                DSAliasField(value: $command.alias)
            } shortcut: {
                DSHotKeyField(value: $command.shortcut, title: command.title, icon: command.icon,
                              previewHover: hoveredShortcut, apply: { key, flags, label in
                    record?(command.id, key, flags, label) ?? .accepted
                })
            } check: {
                DSCheckbox(title: command.title, value: Binding(
                    get: { command.enabled ? .on : .off }, set: { command.enabled = $0 == .on }))
            }
            .frame(height: DSSizing.commandRow).dsMetrics()
            if let instructions = command.instructions {
                DSDisclosureContent(expanded: expanded) {
                    drawer($command.instructions.dsText(or: instructions))
                }
            }
        }.dsCommandAppearance(enabled: command.enabled).dsRowBoundary()
    }

    private func drawer(_ instructions: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.cellTextGap) {
            DSLabel("Custom Instructions").dsTextStyle(.cellTitle)
            DSLabel("How should Asky use this command?").dsTextStyle(.cellSubtitle, color: DSColor.Text.tertiary)
            DSMultilineField(text: instructions, placeholder: "Add custom instructions…")
                .padding(.top, DSSpacing.sm)
        }
        .padding(.leading, DSSpacing.cardRowHorizontalPadding + DSSizing.cellIconSize + DSSpacing.sm)
        .padding(.trailing, DSSpacing.xxl).padding(.bottom, DSSpacing.md)
    }

    @ViewBuilder private var title: some View {
        if command.instructions != nil {
            DSDisclosureTitle(title: command.title, icon: command.icon, expanded: $expanded)
        } else {
            HStack(spacing: DSSpacing.sm) {
                LauncherFunctionIcon(kind: command.icon).dsRowIcon()
                DSLabel(command.title).dsTextStyle(.body).lineLimit(1)
            }.help(command.title)
        }
    }
}

private struct DSAliasField: View {
    @Binding var value: String
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        // Keep the chrome mounted across the button/editor swap so only its opacity animates.
        ZStack(alignment: .leading) {
            if let snapshot = draft {
                // Plain style already compensates for the native field editor's line fragment padding.
                TextField("", text: $draft.dsText(or: snapshot))
                    .textFieldStyle(.plain).font(Font(DSTypography.Token.body.font))
                    .foregroundStyle(DSColor.Text.primary).lineLimit(1)
                    .offset(y: DSTypography.aliasEditorOffset).focused($focused).focusEffectDisabled()
                    .padding(.horizontal, DSSpacing.sm)
                    .onAppear { focused = true }
                    .onSubmit { save() }
                    .onExitCommand { draft = nil }
                    .onChange(of: focused) { _, editing in if !editing { save() } }
                    .accessibilityLabel("Alias")
            } else {
                let edit = { draft = value }
                Button(action: edit) {
                    DSLabel(value.isEmpty ? "Alias" : value)
                        .dsTextStyle(.body, color: value.isEmpty ? DSColor.Text.placeholder : DSColor.Text.primary)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DSSpacing.sm)
                        .frame(height: DSSizing.buttonHeight).contentShape(Rectangle())
                }.buttonStyle(.pressless).dsControlFocus().dsActionProbe("alias:" + value, action: edit)
            }
        }
        .frame(height: DSSizing.inlineInputHeight)
        .dsAliasHover(editing: draft != nil)
        .background {
            DSColor.Border.none.fieldChrome(focused: true, hovered: false)
                .opacity(draft == nil ? 0 : 1)
                .animation(DSSizing.feedback, value: draft != nil)
                .allowsHitTesting(false)
        }
    }

    private func save() {
        if let draft { value = draft.trimmingCharacters(in: .whitespacesAndNewlines) }
        draft = nil
    }
}

extension DSCommandTableBlock {
    struct Module<Rows: View>: View {
        let title: String
        var followsHero = false
        @ViewBuilder var rows: () -> Rows

        var body: some View {
            DSSectionCard(heading: title, followsHero: followsHero) {
                LazyVStack(spacing: DSSpacing.none, content: rows)
            }
        }
    }

    /// Production rows retain their own validation and registration callbacks.
    struct Disclosure<Rows: View>: View {
        let title: String
        var sidebar: SettingsTab?
        @Binding var expanded: Bool
        var selection: Binding<DSCheckboxValue>?
        var disabled = false
        var nested = false
        @ViewBuilder var rows: () -> Rows

        var body: some View {
            if nested {
                branch
            } else {
                DSSectionCard { branch }
            }
        }

        private var branch: some View {
            VStack(alignment: .leading, spacing: DSSpacing.none) {
                HStack(spacing: DSSpacing.sm) {
                    DSDisclosureTitle(title: title, sidebar: sidebar, expanded: $expanded, fillsRow: true)
                        .dsGeometrySample(nested ? "nestedHeader" : "groupHeader")
                    if let selection { DSCheckbox(title: title, value: selection, isDisabled: disabled) }
                }
                .dsCommandAppearance(enabled: !disabled && selection?.wrappedValue != .off)
                .padding(.leading, DSSpacing.cardRowHorizontalPadding)
                .padding(.trailing, selection == nil ? DSSpacing.cardRowHorizontalPadding : DSSizing.checkInset)
                .frame(height: DSSizing.commandRow)
                .dsRowBoundary()
                DSDisclosureContent(expanded: expanded, content: rows)
                    .padding(.leading, nested ? DSSpacing.cardRowHorizontalPadding : DSSpacing.none)
            }
        }
    }
}
