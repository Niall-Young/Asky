import AppKit
import SwiftUI

/// Pin windows can be smaller than the menu. Lay out in screen coordinates, then
/// convert both ends of the morph to the child panel's top-leading coordinates.
struct ScreenshotPinMenuLayout {
    let frame: CGRect
    let trigger: CGRect
    let placement: SettingsMoreMenuPlacement
    let submenuRects: [Int: CGRect]

    init(anchor: CGRect, visibleFrame: CGRect, size: CGSize, entries: [SettingsMoreMenuEntry] = []) {
        let margin = SettingsChoiceLayout.edgeMargin
        let safe = visibleFrame.insetBy(dx: margin, dy: margin).union(anchor.intersection(visibleFrame))
        // Expand from the trailing button across the toolbar, including the trigger itself.
        let above = safe.maxY - anchor.minY
        let below = anchor.maxY - safe.minY
        let upward = above >= size.height || above >= below
        let x = anchor.maxX - size.width
        let y = upward ? anchor.minY : anchor.maxY - size.height
        var menu = CGRect(x: max(safe.minX, min(x, safe.maxX - size.width)),
                          y: max(safe.minY, min(y, safe.maxY - size.height)),
                          width: size.width, height: size.height)

        // Reserve the child surfaces up front so opening a submenu never moves the parent.
        var childSizes: [Int: CGSize] = [:]
        for entry in entries where !entry.children.isEmpty {
            childSizes[entry.id] = SettingsMoreMenuPlacement.contentSize(entries: entry.children)
        }
        let sideGap: CGFloat = 4
        let needed = (childSizes.values.map(\.width).max() ?? 0) + sideGap
        let right = safe.maxX - menu.maxX
        let left = menu.minX - safe.minX
        let opensRight = right >= needed || right >= left
        if !childSizes.isEmpty {
            menu.origin.x = opensRight ? max(safe.minX, min(menu.minX, safe.maxX - needed - menu.width))
                                       : min(safe.maxX - menu.width, max(menu.minX, safe.minX + needed))
        }
        var children: [Int: CGRect] = [:]
        var top = menu.maxY
        for entry in entries {
            if let child = childSizes[entry.id] {
                let x = opensRight ? menu.maxX + sideGap : menu.minX - sideGap - child.width
                let y = max(safe.minY, top - child.height)
                children[entry.id] = CGRect(origin: CGPoint(x: x, y: y), size: child)
            }
            top -= (entry.title == nil ? SettingsMoreMenuLayout.dividerRowHeight : MenuRowMetrics.settings.height)
                + SettingsChoiceLayout.rowSpacing
        }
        let panel = children.values.reduce(menu.union(anchor)) { $0.union($1) }
            .insetBy(dx: -margin, dy: -margin).integral
        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - panel.minX, y: panel.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        frame = panel
        submenuRects = children.mapValues(local)
        trigger = local(anchor)
        placement = SettingsMoreMenuPlacement(
            menuRect: local(menu),
            alignment: upward ? .bottomTrailing : .topTrailing,
            expandsUpward: upward
        )
    }
}

@MainActor
final class ScreenshotPinMenu {
    enum Preset {
        case opacity, zoom
        static let minimumOpacityPercent = 20

        var title: String {
            switch self {
            case .opacity: L10n.text("透明度")
            case .zoom: L10n.text("缩放比例")
            }
        }

        var icon: String { self == .opacity ? "eye" : "plus.magnifyingglass" }

        var levels: [Int] {
            switch self {
            case .opacity: [100, 80, 60, 40, Self.minimumOpacityPercent]
            case .zoom: [25, 50, 75, 100, 125, 150, 200, 300, 400]
            }
        }

        func checkedLevel(for percent: Int) -> Int? {
            levels.first { abs($0 - percent) <= (self == .opacity ? 1 : 0) }
        }
    }

    enum Item {
        case action(String, String, () -> Void)
        case presets(Preset, Int, (CGFloat) -> Void)
        case divider
    }

    private var sessionID: UUID?
    private weak var model: SettingsMoreMenuOverlayModel?

    func refresh(_ items: [Item]) {
        // Only the value and checkmarks change. Row IDs and panel geometry stay stable.
        model?.entries = entries(for: items)
    }

    func dismiss(animated: Bool = true) {
        guard let sessionID else { return }
        SettingsMoreMenuPresenter.shared.dismiss(sessionID: sessionID, animated: animated)
    }

    func show(from anchor: SettingsMoreMenuAnchorView, in pin: ScreenshotPinPanel,
              items: [Item], onOpenChanged: @escaping (Bool) -> Void) {
        guard let toolbarWindow = anchor.window else { return }
        let rect = toolbarWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })
                ?? toolbarWindow.screen else { return }
        ScreenshotTooltipPresenter.shared.hide()
        let entries = entries(for: items)
        let layout = ScreenshotPinMenuLayout(anchor: rect, visibleFrame: screen.visibleFrame,
                                             size: SettingsMoreMenuPlacement.contentSize(entries: entries), entries: entries)
        let panel = NSPanel(contentRect: layout.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.appearance = pin.effectiveAppearance
        panel.collectionBehavior = pin.collectionBehavior
        guard let container = panel.contentView else { return }

        let id = UUID()
        let presenter = SettingsMoreMenuPresenter.shared
        let model = SettingsMoreMenuOverlayModel(
            id: id, entries: entries, triggerRect: layout.trigger, containerSize: layout.frame.size,
            topInset: 0, motion: .quick, aboveTriggerGap: 0,
            placement: layout.placement, submenuRects: layout.submenuRects,
            onInvoke: { presenter.invoke(entryID: $0, sessionID: id) },
            onRequestClose: { presenter.dismiss(sessionID: id, animated: true) }
        )
        self.model = model
        // The toolbar and close button may be separate child panels. Keep the menu
        // above both even when the pin refreshes or reorders its hover controls.
        if pin.isVisible { pin.addChildWindow(panel, ordered: .above) }
        panel.level = NSWindow.Level(rawValue: pin.level.rawValue + 1)
        if pin.isVisible { panel.orderFront(nil) }
        presenter.mount(model: model, triggerIcon: Image(mingCute: "ellipsis.vertical", size: 16.5),
                        window: pin, in: container) { [weak self] open in
            self?.sessionID = open ? id : nil
            if !open {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            onOpenChanged(open)
        }
    }

    private func entries(for items: [Item]) -> [SettingsMoreMenuEntry] {
        // Root and child entries share the presenter's action ID space.
        var nextID = items.count
        return items.enumerated().map { index, item in
            switch item {
            case .divider:
                return SettingsMoreMenuEntry(id: index, kind: .divider)
            case .action(let title, let icon, let handler):
                return SettingsMoreMenuEntry(id: index, kind: .action(title: title, disabled: false,
                                                                     destructive: false, handler: handler), icon: icon)
            case .presets(let preset, let current, let apply):
                let checked = preset.checkedLevel(for: current)
                let levels = preset.levels.map { percent in
                    defer { nextID += 1 }
                    return SettingsMoreMenuEntry(
                        id: nextID, kind: .action(title: "\(percent)%", disabled: false, destructive: false) {
                            apply(CGFloat(percent) / 100)
                        }, trailingIcon: checked == percent ? "checkmark" : nil
                    )
                }
                return SettingsMoreMenuEntry(
                    id: index, kind: .submenu(title: preset.title, value: "\(current)%", entries: levels),
                    icon: preset.icon, trailingIcon: "chevron.right"
                )
            }
        }
    }
}
