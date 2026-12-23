import AppKit
import SwiftUI

/// Pin windows can be smaller than the menu. Lay out in screen coordinates, then
/// convert both ends of the morph to the child panel's top-leading coordinates.
struct ScreenshotPinMenuLayout {
    let frame: CGRect
    let trigger: CGRect
    let placement: SettingsMoreMenuPlacement

    init(anchor: CGRect, visibleFrame: CGRect, size: CGSize) {
        let margin = SettingsChoiceLayout.edgeMargin
        let safe = visibleFrame.insetBy(dx: margin, dy: margin)
        let gap: CGFloat = 8
        let above = safe.maxY - anchor.maxY - gap
        let below = anchor.minY - safe.minY - gap
        let upward = above >= size.height || above >= below
        let trailing = anchor.maxX - size.width >= safe.minX
        let x = trailing ? anchor.maxX - size.width : anchor.minX
        let y = upward ? anchor.maxY + gap : anchor.minY - gap - size.height
        let menu = CGRect(x: max(safe.minX, min(x, safe.maxX - size.width)),
                          y: max(safe.minY, min(y, safe.maxY - size.height)),
                          width: size.width, height: size.height)
        let panel = menu.union(anchor).insetBy(dx: -margin, dy: -margin).integral
        func local(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX - panel.minX, y: panel.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        frame = panel
        trigger = local(anchor)
        placement = SettingsMoreMenuPlacement(
            menuRect: local(menu),
            alignment: Alignment(horizontal: trailing ? .trailing : .leading, vertical: upward ? .bottom : .top),
            expandsUpward: upward
        )
    }
}

@MainActor
final class ScreenshotPinMenu {
    enum Item {
        case action(String, String, destructive: Bool = false, () -> Void)
        case opacity(CGFloat, (CGFloat) -> Void)
        case divider
    }

    static let opacityLevels = [100, 80, 60, 40]
    private var sessionID: UUID?

    func dismiss(animated: Bool = true) {
        guard let sessionID else { return }
        SettingsMoreMenuPresenter.shared.dismiss(sessionID: sessionID, animated: animated)
    }

    func show(from anchor: SettingsMoreMenuAnchorView, items: [Item], onOpenChanged: @escaping (Bool) -> Void) {
        guard let parent = anchor.window else { return }
        let rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) })
                ?? parent.screen else { return }
        ScreenshotTooltipPresenter.shared.hide()
        let entries = entries(for: items)
        let layout = ScreenshotPinMenuLayout(anchor: rect, visibleFrame: screen.visibleFrame,
                                             size: SettingsMoreMenuPlacement.contentSize(entries: entries))
        let panel = NSPanel(contentRect: layout.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.level = parent.level
        panel.appearance = parent.effectiveAppearance
        guard let container = panel.contentView else { return }

        let id = UUID()
        let presenter = SettingsMoreMenuPresenter.shared
        let model = SettingsMoreMenuOverlayModel(
            id: id, entries: entries, triggerRect: layout.trigger, containerSize: layout.frame.size,
            topInset: 0, motion: .quick, aboveTriggerGap: 8,
            placement: layout.placement,
            onInvoke: { presenter.invoke(entryID: $0, sessionID: id) },
            onRequestClose: { presenter.dismiss(sessionID: id, animated: true) }
        )
        if parent.isVisible {
            parent.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        }
        presenter.mount(model: model, triggerIcon: Image(mingCute: "ellipsis.vertical", size: 16.5),
                        window: parent, in: container) { [weak self] open in
            self?.sessionID = open ? id : nil
            if !open {
                panel.parent?.removeChildWindow(panel)
                panel.orderOut(nil)
            }
            onOpenChanged(open)
        }
    }

    private func entries(for items: [Item]) -> [SettingsMoreMenuEntry] {
        items.enumerated().map { index, item in
            switch item {
            case .divider:
                return SettingsMoreMenuEntry(id: index, kind: .divider)
            case .action(let title, let icon, let destructive, let handler):
                return SettingsMoreMenuEntry(id: index, kind: .action(title: title, disabled: false,
                                                                     destructive: destructive, handler: handler), icon: icon)
            case .opacity(let value, let apply):
                return SettingsMoreMenuEntry(
                    id: index, kind: .action(title: L10n.text("透明度"), disabled: false, destructive: false) { [weak self] in
                        self?.showOpacity(value, apply: apply, parent: items)
                    }, icon: "eye", trailingIcon: "chevron.right", keepsMenuOpen: true
                )
            }
        }
    }

    private func showOpacity(_ value: CGFloat, apply: @escaping (CGFloat) -> Void, parent: [Item]) {
        let back = SettingsMoreMenuEntry(
            id: -1, kind: .action(title: L10n.text("透明度"), disabled: false, destructive: false) { [weak self] in
                guard let self else { return }
                self.replaceEntries(self.entries(for: parent))
            }, icon: "chevron.left", keepsMenuOpen: true
        )
        let levels = Self.opacityLevels.map { percent in
            let level = CGFloat(percent) / 100
            return SettingsMoreMenuEntry(
                id: percent, kind: .action(title: "\(percent)%", disabled: false, destructive: false) { apply(level) },
                icon: "eye", trailingIcon: abs(value - level) < 0.05 ? "checkmark" : nil
            )
        }
        replaceEntries([back, SettingsMoreMenuEntry(id: -2, kind: .divider)] + levels)
    }

    private func replaceEntries(_ entries: [SettingsMoreMenuEntry]) {
        guard let model = SettingsMoreMenuPresenter.shared.activeOverlay?.model, model.id == sessionID else { return }
        let placement = model.placement
        var rect = placement.menuRect
        let height = SettingsMoreMenuPlacement.contentSize(entries: entries).height
        if placement.expandsUpward { rect.origin.y += rect.height - height }
        rect.size.height = height
        model.highlightedID = nil
        model.lastHoveredID = nil
        model.keyboardNavigationActive = false
        model.entries = entries
        model.placement = SettingsMoreMenuPlacement(menuRect: rect, alignment: placement.alignment,
                                                    expandsUpward: placement.expandsUpward)
    }
}
