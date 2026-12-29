import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme

@MainActor @Observable
final class QuicklinkApplicationMenu {
    struct Option: Identifiable {
        // The empty selection follows macOS even when the current handler is known.
        let id: String
        let title: String
        let iconPath: String?
        var isDefault: Bool { id.isEmpty }
    }

    private(set) var options: [Option] = []
    private(set) var results: [Option] = []
    var query = "" { didSet { filter() } }
    var highlighted: String?
    private(set) var scrollRevision = 0

    func open(selected: String) {
        query = ""
        highlighted = selected
    }

    func update(apps: [(name: String, path: String)], defaultPath: String?, selected: String) {
        let defaultTitle = defaultPath.map { path in
            apps.first { $0.path == path }?.name ?? AliasDraft.displayName(kind: "app", target: path)
        } ?? L10n.text("默认应用…", table: .commands)
        var installed = apps
        if !selected.isEmpty, !apps.contains(where: { $0.path == selected }) {
            installed.append((AliasDraft.displayName(kind: "app", target: selected), selected))
        }
        installed.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        options = [Option(id: "", title: defaultTitle, iconPath: defaultPath)]
            + installed.map { Option(id: $0.path, title: $0.name, iconPath: $0.path) }
        filter()
        if query.isEmpty { highlighted = selected }
    }

    private func filter() {
        let tokens = query.split(whereSeparator: \.isWhitespace).map(String.init)
        results = tokens.isEmpty ? options : options.filter { item in
            tokens.allSatisfy { token in
                item.title.localizedStandardContains(token)
                    || PinyinMatcher.matches(token, in: item.title)
                    || (item.isDefault && L10n.text("默认应用…", table: .commands).localizedStandardContains(token))
            }
        }
        highlighted = results.first?.id
        scrollRevision &+= 1
    }

    func handleKey(_ event: NSEvent, choose: (String) -> Void) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        switch event.keyCode {
        case 125, 126:
            let delta = event.keyCode == 125 ? 1 : -1
            if let next = MenuSelectionNavigation.clampedID(in: results, id: \.id, current: highlighted, delta: delta),
               next != highlighted {
                highlighted = next
                scrollRevision &+= 1
            }
        case 36, 76, 49:
            if !event.isARepeat, let highlighted, results.contains(where: { $0.id == highlighted }) {
                choose(highlighted)
            }
        default: return false
        }
        return true
    }
}

struct QuicklinkApplicationPicker: View {
    let model: LauncherModel
    let form: QuicklinkForm
    @Environment(\.formPickerOverlay) private var overlay
    @Environment(\.colorScheme) private var scheme
    @State private var anchor = SettingsChoiceAnchorBox()
    @State private var focused = false
    @Environment(\.isEnabled) private var enabled
    @State private var menu = QuicklinkApplicationMenu()
    @State private var apps: [(name: String, path: String)] = []
    @State private var defaultPath: String?
    private let pickerID = "quicklink-application"
    private var isOpen: Bool { overlay?.isOpen(pickerID) == true }

    var body: some View {
        let title = L10n.text("打开方式", table: .commands)
        let selected = menu.options.first { $0.id == form.applicationPath }
        let path = form.applicationPath.isEmpty ? defaultPath : form.applicationPath
        let name = selected?.title ?? path.map { AliasDraft.displayName(kind: "app", target: $0) }
            ?? L10n.text("默认应用…", table: .commands)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).frame(minHeight: 18)
            Button(action: toggle) {
                HStack(spacing: 8) {
                    if let path { AliasTargetIcon(kind: "app", target: path, size: 18) }
                    Text(name).fileNameLineLimit(1)
                    Spacer(minLength: 0)
                    Image(mingCute: "chevron.down", size: 14)
                        .foregroundStyle(ThemeColor.kIconSubtle)
                        .rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .font(.system(size: 14))
                .settingsInputSurface(scheme: scheme, focused: focused)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressless)
            .background(SettingsChoiceAnchorReader(
                box: anchor, titles: menu.options.map(\.title),
                selectedIndex: menu.options.firstIndex { $0.id == form.applicationPath } ?? -1,
                isMenuOpen: isOpen, onOpen: toggle, onSelect: { _ in }, onClose: { overlay?.dismiss() },
                canFocus: enabled, focusChanged: { focused = $0 }
            ).allowsHitTesting(false))
            .accessibilityIdentifier(pickerID)
            .accessibilityLabel(title)
            .accessibilityValue(name)
            .help(form.applicationPath.isEmpty ? L10n.text("默认应用…", table: .commands) : form.applicationPath)
        }
        .task(id: model.app.applicationIndexRevision) {
            if menu.options.isEmpty {
                menu.update(apps: [], defaultPath: defaultPath, selected: form.applicationPath)
            }
            let provider = model.apps
            let catalog = await Task.detached(priority: .userInitiated) { provider.applicationCatalog() }.value
            guard !Task.isCancelled else { return }
            apps = catalog
            menu.update(apps: apps, defaultPath: defaultPath, selected: form.applicationPath)
        }
        .task(id: form.template) {
            let template = form.template
            if !template.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let target = try? Quicklink.resolve(template: template, context: .init(query: "query", clipboard: "clipboard")).get()
            let path = await Self.defaultApplicationPath(for: target?.url)
            guard !Task.isCancelled, path != defaultPath else { return }
            defaultPath = path
            menu.update(apps: apps, defaultPath: path, selected: form.applicationPath)
        }
    }

    private static func defaultApplicationPath(for url: URL?) async -> String? {
        guard let url else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: NSWorkspace.shared.urlForApplication(toOpen: url)?.path)
            }
        }
    }

    private func toggle() {
        guard let overlay, let view = anchor.view, let rect = view.resolveWindowPlacement()?.rect,
              let height = anchor.view?.window?.contentView?.bounds.height else { return }
        if isOpen { overlay.dismiss(); return }
        let selected = form.applicationPath
        menu.open(selected: selected)
        let below = height - LauncherLayout.actionBarHeight - rect.maxY
        let above = rect.minY - FormPickerOverlayMetrics.edgeMargin
        let room = below >= 150 ? below : max(below, above)
        let menuHeight = min(LauncherLayout.searchableActionsMenuMaxHeight, room - FormPickerOverlayMetrics.triggerGap)
        let size = CGSize(width: rect.width, height: max(96, menuHeight))
        let choose: (String, Bool) -> Void = { [weak overlay, form] path, keyboard in
            form.applicationPath = path
            overlay?.dismiss(restoringKeyboardFocus: keyboard)
        }
        let menu = menu
        overlay.toggle(id: pickerID, anchor: rect, preferredSize: size, returnFocus: view, onKeyDown: {
            menu.handleKey($0) { choose($0, true) }
        }) { [weak overlay, pickerID] in
            AnyView(QuicklinkApplicationList(menu: menu, selected: selected,
                                             isOpen: { overlay?.isOpen(pickerID) == true }, choose: { choose($0, false) })
                .frame(width: size.width, height: size.height, alignment: .top))
        }
    }
}

private struct QuicklinkApplicationList: View {
    @Bindable var menu: QuicklinkApplicationMenu
    let selected: String
    let isOpen: () -> Bool
    let choose: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            SettingsChoiceSearchHeader(query: $menu.query, placeholder: L10n.text("搜索…"),
                                       accessibilityLabel: L10n.text("搜索应用"), canFocus: isOpen)
            if menu.results.isEmpty {
                Text(L10n.text("无匹配结果")).foregroundStyle(ThemeColor.kTextSubtlest)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MenuScrollReader { proxy in
                    SearchResultsScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(menu.results.enumerated()), id: \.element.id) { index, option in
                                row(option)
                                    .onMenuPointerMove(index: index) {
                                        if menu.highlighted != option.id { menu.highlighted = option.id }
                                    }
                                    .menuScrollTarget(option.id)
                                if option.isDefault && menu.results.count > 1 {
                                    SettingsChoiceMenuDivider().padding(.vertical, 8)
                                }
                            }
                        }
                        .padding(SettingsChoiceLayout.dividerInset)
                    }
                    .onChange(of: menu.scrollRevision, initial: true) { _, _ in
                        guard let id = menu.highlighted else { return }
                        proxy.scrollTo(id, first: menu.results.first?.id, last: menu.results.last?.id)
                    }
                }
            }
        }
    }

    private func row(_ option: QuicklinkApplicationMenu.Option) -> some View {
        Button { choose(option.id) } label: {
            HStack(spacing: 8) {
                if let path = option.iconPath { AliasTargetIcon(kind: "app", target: path, size: 18) }
                Text(option.title).fileNameLineLimit(1)
                Spacer(minLength: 0)
                if option.isDefault && option.iconPath != nil {
                    Text(L10n.text("默认", table: .commands)).foregroundStyle(ThemeColor.kTextSubtle)
                } else if option.id == selected {
                    Image(mingCute: "checkmark", size: 12)
                }
            }
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(menu.highlighted == option.id ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .accessibilityAddTraits(option.id == selected ? .isSelected : [])
    }
}
