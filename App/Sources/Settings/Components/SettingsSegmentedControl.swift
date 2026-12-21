import AppKit
import SwiftUI
import Theme

/// Solid rounded-rect segmented tabs matching the 32pt Settings solid controls, shared by commands and plugins.
struct SettingsSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    var equalWidths = false
    var identifier: String = ""
    var accessibilityLabel: String = ""

    var body: some View {
        SettingsSolidSegmentedRepresentable(
            selection: $selection,
            options: options,
            equalWidths: equalWidths,
            identifier: identifier,
            accessibilityLabel: accessibilityLabel
        )
        .frame(height: 32)
    }
}

private struct SettingsSolidSegmentedRepresentable<Value: Hashable>: NSViewRepresentable {
    @Binding var selection: Value
    let options: [(Value, String)]
    let equalWidths: Bool
    var identifier: String = ""
    var accessibilityLabel: String = ""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeNSView(context: Context) -> SettingsSolidSegmentedControlView {
        let view = SettingsSolidSegmentedControlView()
        view.onSelect = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index].0
        }
        return view
    }

    func updateNSView(_ view: SettingsSolidSegmentedControlView, context: Context) {
        view.onSelect = { index in
            guard options.indices.contains(index) else { return }
            selection = options[index].0
        }
        view.update(
            titles: options.map(\.1),
            equalWidths: equalWidths,
            selectedIndex: options.firstIndex { $0.0 == selection } ?? -1,
            scheme: scheme,
            contrast: contrast,
            enabled: enabled,
            reduceMotion: reduceMotion,
            identifier: identifier,
            accessibilityLabel: accessibilityLabel
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SettingsSolidSegmentedControlView, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }
}

final class SettingsSolidSegmentedControlView: NSView {
    private enum Metrics {
        static let height: CGFloat = 32
        static let outerCornerRadius: CGFloat = 8
        static let thumbCornerRadius: CGFloat = 5.5
        static let inset: CGFloat = 3
        static let segmentGap: CGFloat = 2
    }

    var onSelect: ((Int) -> Void)?
    private(set) var selectedIndex: Int = -1
    var segmentCount: Int { buttons.count }

    private var titles: [String] = []
    private var equalWidths = false
    private var scheme: ColorScheme = .light
    private var contrast: ColorSchemeContrast = .standard
    private var enabled: Bool = true
    private var reduceMotion: Bool = false
    private var identifierPrefix: String = ""
    private var hoveredIndex: Int?

    private let thumbView = NSView()
    private var buttons: [NSButton] = []
    private var segmentWidths: [CGFloat] = []
    private var animatingThumbTarget: NSRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.cornerCurve = .continuous
        thumbView.wantsLayer = true
        thumbView.layer?.masksToBounds = false
        thumbView.layer?.cornerCurve = .continuous
        addSubview(thumbView)
    }
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let contentWidth = segmentWidths.reduce(0, +)
            + CGFloat(max(0, segmentWidths.count - 1)) * Metrics.segmentGap
        return NSSize(width: contentWidth + Metrics.inset * 2, height: Metrics.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredIndex != nil {
            hoveredIndex = nil
            applySegmentTypography()
        }
    }

    private func updateHover(at point: NSPoint) {
        let next = enabled ? buttons.firstIndex(where: { $0.frame.contains(point) }) : nil
        guard next != hoveredIndex else { return }
        hoveredIndex = next
        applySegmentTypography()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = Metrics.outerCornerRadius
        var x = Metrics.inset
        for (index, button) in buttons.enumerated() {
            let width = segmentWidths.indices.contains(index) ? segmentWidths[index] : 0
            button.frame = NSRect(
                x: x,
                y: Metrics.inset,
                width: width,
                height: max(0, bounds.height - Metrics.inset * 2)
            )
            x += width + Metrics.segmentGap
        }
        updateThumbFrame(animated: false)
    }

    func selectSegment(_ index: Int) {
        guard buttons.indices.contains(index) else { return }
        if index != selectedIndex {
            selectedIndex = index
            onSelect?(index)
        }
        applyVisualState(animated: !reduceMotion)
    }

    func update(
        titles: [String],
        equalWidths: Bool,
        selectedIndex: Int,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast,
        enabled: Bool,
        reduceMotion: Bool,
        identifier: String,
        accessibilityLabel: String
    ) {
        let selectionChanged = self.selectedIndex != selectedIndex && self.selectedIndex >= 0
        self.scheme = scheme
        self.contrast = contrast
        self.enabled = enabled
        self.reduceMotion = reduceMotion
        self.identifierPrefix = identifier
        self.selectedIndex = selectedIndex
        if !enabled { hoveredIndex = nil }
        setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(accessibilityLabel)
        if self.titles != titles || self.equalWidths != equalWidths {
            self.titles = titles
            self.equalWidths = equalWidths
            rebuildButtons()
        } else {
            updateIdentifiers()
        }
        applyVisualState(animated: selectionChanged && !reduceMotion)
    }

    private static func segmentWidth(_ title: String) -> CGFloat {
        let regular = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .regular)]).size().width
        let medium = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)]).size().width
        return ceil(max(regular, medium)) + 24
    }

    private func rebuildButtons() {
        buttons.forEach { $0.removeFromSuperview() }
        segmentWidths = titles.map(Self.segmentWidth)
        if equalWidths, let widest = segmentWidths.max() {
            segmentWidths = Array(repeating: widest, count: titles.count)
        }
        buttons = titles.enumerated().map { index, title in
            let button = NSButton(title: title, target: self, action: #selector(press(_:)))
            button.isBordered = false
            button.setButtonType(.momentaryChange)
            (button.cell as? NSButtonCell)?.highlightsBy = []
            button.focusRingType = .none
            button.tag = index
            button.setAccessibilityRole(.radioButton)
            button.setAccessibilityLabel(title)
            addSubview(button)
            return button
        }
        updateIdentifiers()
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func updateIdentifiers() {
        for (index, button) in buttons.enumerated() {
            button.setAccessibilityIdentifier(identifierPrefix.isEmpty ? nil : "\(identifierPrefix)-\(index)")
        }
    }

    @objc private func press(_ sender: NSButton) {
        selectSegment(sender.tag)
    }

    private func applyVisualState(animated: Bool) {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let thumbBorderWidth: CGFloat = contrast == .increased ? 1 : max(0.5, 1 / scale)
        layer?.backgroundColor = NSColor(SolidWindowPalette.segmentedTrackBackground(scheme)).cgColor
        layer?.borderColor = NSColor(SolidWindowPalette.segmentedTrackBorder(scheme, contrast: contrast)).cgColor
        layer?.borderWidth = 1

        thumbView.layer?.backgroundColor = NSColor(SolidWindowPalette.segmentedThumbBackground(scheme)).cgColor
        thumbView.layer?.borderColor = NSColor(SolidWindowPalette.segmentedThumbBorder(scheme, contrast: contrast)).cgColor
        thumbView.layer?.borderWidth = thumbBorderWidth
        if scheme == .light {
            thumbView.layer?.shadowColor = NSColor.black.cgColor
            thumbView.layer?.shadowOpacity = 0.06
            thumbView.layer?.shadowRadius = 1.5
            thumbView.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        } else {
            thumbView.layer?.shadowOpacity = 0
        }

        applySegmentTypography()
        updateThumbFrame(animated: animated)
    }

    private func applySegmentTypography() {
        for (index, button) in buttons.enumerated() {
            let selected = index == selectedIndex
            let hovered = index == hoveredIndex
            button.isEnabled = enabled
            button.state = selected ? .on : .off
            button.setAccessibilitySelected(selected)
            let textColor: Color = if !enabled {
                ThemeColor.kTextSubtlest.color(for: scheme)
            } else if selected || hovered {
                ThemeColor.kText.color(for: scheme)
            } else {
                ThemeColor.kTextSubtle.color(for: scheme)
            }
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            button.attributedTitle = NSAttributedString(string: titles[index], attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: selected ? .medium : .regular),
                .foregroundColor: NSColor(textColor),
                .paragraphStyle: style,
            ])
        }
    }

    private func updateThumbFrame(animated: Bool) {
        guard buttons.indices.contains(selectedIndex) else {
            thumbView.isHidden = true
            animatingThumbTarget = nil
            return
        }
        thumbView.isHidden = false
        let targetFrame = buttons[selectedIndex].frame
        thumbView.layer?.cornerRadius = Metrics.thumbCornerRadius
        if animated && thumbView.frame.width > 0 && thumbView.frame != targetFrame {
            animatingThumbTarget = targetFrame
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = SettingsSegmentedMotion.duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                thumbView.animator().frame = targetFrame
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.animatingThumbTarget == targetFrame else { return }
                    self.animatingThumbTarget = nil
                }
            })
        } else if animatingThumbTarget != targetFrame {
            animatingThumbTarget = nil
            thumbView.frame = targetFrame
        }
    }
}
