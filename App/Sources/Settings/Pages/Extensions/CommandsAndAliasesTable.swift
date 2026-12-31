import DirectActions
import Contracts
import Router
import SwiftUI
import ToolService

/// Keep the native page header, hero, scroll indicator and highlight proxy together.
struct LauncherCatalogPage<Content: View>: View {
    let tab: SettingsTab
    let router: SettingsRouter
    var search: SettingsPageSearch?
    var action: SettingsPageIconAction?
    var chords: [String] = []
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsPageScaffold(tab: tab, search: search, iconAction: action) {
            ScrollViewReader { proxy in
                SettingsPageScrollView {
                    VStack(alignment: .leading, spacing: DSSpacing.sectionGap, content: content)
                        .frame(maxWidth: DSSizing.readingWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .environment(\.settingsScrollProxy, proxy)
                        .environment(\.catalogShortcutWidth, chords.reduce(DSSizing.shortcutColumn) {
                            max($0, DSKeycaps.width(for: $1) + DSSizing.shortcutAccessory)
                        })
                }
                .task(id: router.highlightNonce) {
                    guard let target = router.highlightTargetID else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }
}

private extension EnvironmentValues {
    @Entry var catalogShortcutWidth: CGFloat = DSSizing.shortcutColumn
}

struct LauncherCatalogEmpty: View {
    var message = L10n.text("未找到匹配的功能或指令")
    var symbol: LauncherIllustration.Symbol = .search
    var body: some View {
        VStack(spacing: DSSpacing.xs) {
            LauncherIllustration(symbol: symbol).scaleEffect(0.75).frame(height: 63)
            DSLabel(message).dsTextStyle(.body, color: DSColor.Text.tertiary, alignment: .center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, DSSpacing.lg)
        .dsRowBoundary()
        .accessibilityIdentifier("settings-command-search-empty")
    }
}

struct LauncherCatalogSection<Actions: View, Content: View>: View {
    let title: String
    var followsHero = false
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content

    var body: some View {
        DSFormCardBlock(heading: title, followsHero: followsHero) {
            actions()
            content()
        }
    }
}

// DSCommandTableBlock's private columns take editable array snapshots. Production
// catalogs instead bind each field to its own validated store operation by ID.
private struct LauncherCatalogColumns<Alias: View, Shortcut: View, Trailing: View>: View {
    @Environment(\.catalogShortcutWidth) private var width
    @Environment(\.shortcutTableWidth) private var tableWidth
    var hasMenu = false
    @ViewBuilder var alias: () -> Alias
    @ViewBuilder var shortcut: () -> Shortcut
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let checkOffset = hasMenu ? 0 : DSSpacing.cardRowHorizontalPadding - DSSizing.checkInset
        HStack(spacing: DSSpacing.sm) {
            alias().frame(width: DSSizing.aliasColumn, alignment: .leading)
                .padding(.trailing, tableWidth == nil ? DSSpacing.sm : DSSpacing.none)
            shortcut().frame(width: tableWidth ?? width, alignment: .leading)
            trailing().frame(width: DSSizing.iconButtonSize)
                .offset(x: tableWidth == nil ? checkOffset : 0)
        }
        // In the shortcuts tree the column headers share the checkbox inset.
        .offset(x: tableWidth == nil ? 0 : checkOffset)
    }
}

struct LauncherCatalogRow<Artwork: View>: View {
    let app: AppModel
    let title: String
    var detail: String?
    var middleTruncate = false
    var help: String?
    let icon: LauncherFunctionIcon.Kind
    var aliasLabel = L10n.text("别名")
    let aliasID: String
    let alias: String
    let save: (String) -> Result<String, CommandValidationError>
    let shortcut: LauncherCatalogShortcut
    var visibility: Binding<Bool>?
    var checkID = ""
    var checkHelp: String?
    var record: SettingsRecordActions?
    var actions: [SettingsMoreMenuItem] = []
    var disclosure: Binding<Bool>?
    var edit: (() -> Void)?
    var commandID: String?
    var nested = false
    var editable = true
    @ViewBuilder var artwork: () -> Artwork
    @State private var draft = ""
    @FocusState private var focused: Bool
    @FocusState private var actionFocused: Bool

    var body: some View {
        DSCell(title: title, subtitle: detail, preview: true, middleTruncate: middleTruncate,
               helpText: help ?? title, edit: record?.edit ?? edit, disclosure: disclosure, artwork: { artwork().dsRowIcon() }) {
            if !actions.isEmpty { actionButton(actions) }
            LauncherCatalogColumns(hasMenu: record != nil) {
                aliasField.disabled(!editable)
            } shortcut: {
                if let restore = shortcut.restore {
                    ShortcutBindingEditor(app: app, title: title, label: shortcut.label,
                        icon: icon, status: shortcut.error ?? "", clear: shortcut.clear, apply: shortcut.apply,
                        reset: restore, isDefault: shortcut.isDefault).disabled(!editable)
                } else {
                    LauncherCatalogRecorder(app: app, title: title, icon: icon, shortcut: shortcut)
                        .disabled(!editable)
                }
            } trailing: {
                if let visibility {
                    DSCheckbox(title: title, value: Binding(
                        get: { visibility.wrappedValue ? .on : .off },
                        set: { visibility.wrappedValue = $0 == .on }))
                        .help(checkHelp ?? title).accessibilityIdentifier(checkID)
                } else if let record {
                    actionButton(record.items)
                }
            }
        }
        .dsCommandAppearance(enabled: editable && visibility?.wrappedValue != false && record?.enabled?.wrappedValue != false)
    }

    private func actionButton(_ items: [SettingsMoreMenuItem]) -> some View {
        SettingsRowActions(items: items, rowTitle: title).focused($actionFocused)
    }

    private var aliasField: some View {
        let overflow = focused && (draft as NSString).size(withAttributes: [.font: DSTypography.Token.body.font]).width
            > DSSizing.aliasColumn - 2 * DSSpacing.sm
        return TextField("", text: $draft)
            .textFieldStyle(.plain).font(Font(DSTypography.Token.body.font))
            .foregroundStyle(DSColor.Text.primary).lineLimit(1)
            .offset(y: DSTypography.aliasEditorOffset).focused($focused).focusEffectDisabled()
            .overlay(alignment: .leading) {
                if draft.isEmpty && !focused {
                    DSLabel(aliasLabel).dsTextStyle(.body, color: DSColor.Text.placeholder)
                        .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, DSSpacing.sm)
            .frame(height: DSSizing.inlineInputHeight)
            .dsGeometrySample("catalogAlias")
            .dsAliasHover(editing: focused)
            .background {
                if focused { DSColor.Border.none.fieldChrome(.settings, focused: true, hovered: false) }
            }
            .accessibilityLabel(title + " " + aliasLabel).accessibilityIdentifier(aliasID)
            .settingsTooltip(overflow ? draft : nil)
            .onChange(of: alias, initial: true) { _, value in if !focused { draft = value } }
            .onChange(of: focused) { _, editing in if !editing { commit() } }
            .onSubmit { focused = false }
            .onExitCommand { draft = alias; focused = false }
            .task(id: app.settingsRouter.pendingCommandEditToken) {
                guard let commandID, app.settingsRouter.pendingCommandEditID == commandID else { return }
                await Task.yield()
                guard !Task.isCancelled, app.settingsRouter.pendingCommandEditID == commandID else { return }
                focused = true
                app.settingsRouter.pendingCommandEditID = nil
            }
    }

    private func commit() {
        guard draft != alias else { return }
        switch save(draft) {
        case .success(let normalized): draft = normalized
        case .failure(let error):
            draft = alias
            app.settingsToast.showError(error.message)
        }
    }
}

struct LauncherCatalogShortcut {
    let label: String
    var identifier = ""
    var error: String?
    var doubleTap = false
    var restore: (() -> HotKeyApplyResult)?
    var isDefault = false
    let clear: () -> Void
    let apply: (UInt32, UInt32, String) -> HotKeyApplyResult

    @MainActor static func command(_ value: CommandShortcut) -> Self {
        Self(label: value.label, error: value.error, doubleTap: true, restore: value.restore,
             isDefault: value.isDefault, clear: value.clear, apply: value.apply)
    }
}

/// Global bindings must suspend registration while listening, reject plain keys
/// and retain double-tap support on command slots.
struct LauncherCatalogRecorder: View {
    let app: AppModel
    let title: String
    let icon: LauncherFunctionIcon.Kind
    let shortcut: LauncherCatalogShortcut
    @Environment(\.dsCommandDimmed) private var rowDimmed
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glass
    @State private var hovered = false
    @State private var recording = false
    @State private var reference = Reference()
    private final class Reference { weak var field: HotKeyRecorderField? }

    var body: some View {
        let reveal = enabled && hovered && !shortcut.label.isEmpty
        DSShortcutValue(label: shortcut.label, placeholder: L10n.text("录制快捷键"), hasDefault: false,
                        hovered: enabled && hovered)
        .overlay {
            if enabled {
                HotKeyRecorderControl(
                    label: shortcut.label, allowsPlainKey: false, allowsDoubleTapModifier: shortcut.doubleTap,
                    onClear: shortcut.clear, onRecordingChange: { app.onHotKeyRecordingChange?($0) },
                    onVisualStateChange: { active, _ in recording = active }, apply: shortcut.apply,
                    destination: .init(title: title, icon: icon, scheme: scheme, showsClear: reveal, glassOverride: glass),
                    onHover: { hovered = $0 }, onMount: { reference.field = $0 }
                ).accessibilityIdentifier(shortcut.identifier)
            }
        }
        .onChange(of: scheme) { _, _ in reference.field?.cancelRecording() }
        .onChange(of: glass) { _, _ in reference.field?.cancelRecording() }
        .focusable(enabled).dsControlFocus(visible: !recording)
        .onKeyPress(keys: [.space, .return]) { _ in
            reference.field?.accessibilityPerformPress() == true ? .handled : .ignored
        }
        .overlay(alignment: .trailing) {
            if reveal {
                Button {
                    reference.field?.cancelRecording()
                    shortcut.clear()
                } label: {
                    Image(mingCute: "xmark", size: DSSizing.glyph)
                        .foregroundStyle(DSColor.Icon.secondary)
                        .frame(width: DSSizing.keycap, height: DSSizing.keycap).contentShape(Rectangle())
                }
                .buttonStyle(.pressScale).dsControlFocus().padding(.trailing, DSSpacing.xs)
                .accessibilityLabel(L10n.text("清除快捷键", table: .windowManagement))
            }
        }
        .help(shortcut.error ?? L10n.text("快捷键"))
        .opacity(enabled || rowDimmed ? 1 : DSColor.Interaction.disabledOpacity)
    }
}

struct LauncherCatalogCommands: View {
    let app: AppModel
    let ids: [String]
    var heading = L10n.text("指令与快捷键")
    var followsHero = false

    var body: some View {
        if !ids.isEmpty {
            DSFormCardBlock(heading: heading, followsHero: followsHero) {
                ForEach(ids, id: \.self) { id in
                    let website = KeywordCommand.builtIn.first { $0.keyword == id }
                    let title = L10n.text(website?.name ?? AppModel.searchCommands.first { $0.0 == id }?.1 ?? id)
                    let isWeb = website != nil
                    let key = isWeb ? \SettingsPreferences.disabledBuiltInCommands : \SettingsPreferences.disabledSearchCommands
                    LauncherCatalogRow(app: app, title: title, icon: .searchCommand(id),
                        aliasID: "command-keyword-" + id, alias: app.commandKeyword(id),
                        save: { app.commandCoordinator.saveLauncherKeyword($0, for: id) },
                        shortcut: .command(.launcher(app, commandID: id)),
                        visibility: Binding(get: { !app.preferences[keyPath: key].contains(id) }, set: { value in
                            if value { app.preferences[keyPath: key].remove(id) }
                            else { app.preferences[keyPath: key].insert(id) }
                        }), checkID: (isWeb ? "command-enabled-" : "search-command-enabled-") + id,
                        commandID: id) {
                            if isWeb { CommandIcon(keyword: id) }
                            else { LauncherFunctionIcon(kind: .searchCommand(id)) }
                        }
                        .commandLinkMenu(app, url: AskyCommandLink(.command, id).url)
                        .settingsHighlightTarget("command-" + id, router: app.settingsRouter)
                        .settingsHighlightTarget("hotkey-" + id, router: app.settingsRouter)
                        .disabled(!app.isCommandAvailable(id))
                }
            }
        }
    }
}
