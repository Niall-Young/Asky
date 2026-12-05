import AppKit
import SwiftUI

/// Textured violet accent for the on state of Settings switches and checkboxes.
/// The fill runs lighter at the top so controls read as lit from above rather than flat.
enum SettingsAccent {
    static func top(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(srgbRed: 0.647, green: 0.525, blue: 1.000, alpha: 1)
            : NSColor(srgbRed: 0.561, green: 0.420, blue: 1.000, alpha: 1)
    }

    static func bottom(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(srgbRed: 0.431, green: 0.298, blue: 0.949, alpha: 1)
            : NSColor(srgbRed: 0.353, green: 0.231, blue: 0.878, alpha: 1)
    }

    /// Neutral track shared by off-state switches and checkboxes.
    static func off(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark ? NSColor(white: 0.36, alpha: 1) : NSColor(white: 0.80, alpha: 1)
    }

    /// Increased contrast draws a hairline around the neutral off state so it stays visible.
    static func offBorder(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> NSColor {
        guard contrast == .increased else { return .clear }
        return scheme == .dark ? NSColor(white: 0.62, alpha: 1) : NSColor(white: 0.45, alpha: 1)
    }

    /// Disabled controls stay opaque so the native control underneath never shows through;
    /// they fade toward the neutral track instead of using view alpha.
    static func dimmed(_ color: NSColor, scheme: ColorScheme, fraction: CGFloat = 0.55) -> NSColor {
        color.blended(withFraction: fraction, of: off(scheme)) ?? color
    }

    static let disabledAlpha: CGFloat = 0.45
    static let toggleDuration: CFTimeInterval = 0.2
}

/// Layer-drawn switch face that sits above the native control, so the control keeps its
/// metrics, keyboard handling and accessibility while the on state reads as violet.
@MainActor
final class SettingsSwitchArtwork: NSView {
    private let trackLayer = CAGradientLayer()
    private let sheenLayer = CAGradientLayer()
    private let knobLayer = CALayer()
    private var isOn = false

    var scheme: ColorScheme = .light { didSet { apply(animated: false) } }
    var contrast: ColorSchemeContrast = .standard { didSet { apply(animated: false) } }
    var isPressed = false { didSet { apply(animated: true) } }
    var isEnabled = true { didSet { apply(animated: false) } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        trackLayer.masksToBounds = true
        // Layer geometry here has y = 0 at the bottom, so start at y = 1 to light the top edge.
        trackLayer.startPoint = CGPoint(x: 0.5, y: 1)
        trackLayer.endPoint = CGPoint(x: 0.5, y: 0)
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 1)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 0)
        sheenLayer.colors = [NSColor(white: 1, alpha: 0.26).cgColor, NSColor(white: 1, alpha: 0).cgColor]
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.shadowColor = NSColor.black.cgColor
        knobLayer.shadowRadius = 2.5
        knobLayer.shadowOffset = CGSize(width: 0, height: -1)
        trackLayer.addSublayer(sheenLayer)
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(knobLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func setOn(_ on: Bool, animated: Bool) {
        isOn = on
        apply(animated: animated)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = bounds
        trackLayer.cornerRadius = bounds.height / 2
        sheenLayer.frame = bounds
        sheenLayer.cornerRadius = bounds.height / 2
        let knob = knobFrame()
        knobLayer.frame = knob
        knobLayer.cornerRadius = knob.height / 2
        CATransaction.commit()
    }

    private func knobFrame() -> NSRect {
        let inset: CGFloat = 2
        let side = max(0, bounds.height - inset * 2)
        let travel = max(0, bounds.width - bounds.height)
        return NSRect(x: inset + (isOn ? travel : 0), y: inset, width: side, height: side)
    }

    private func apply(animated: Bool) {
        let on = isOn
        let scheme = scheme
        let contrast = contrast
        let enabled = isEnabled
        let knob = knobFrame()
        let top = on ? SettingsAccent.top(scheme) : SettingsAccent.off(scheme)
        let bottom = on ? SettingsAccent.bottom(scheme) : SettingsAccent.off(scheme)
        let trackTop = enabled ? top : SettingsAccent.dimmed(top, scheme: scheme)
        let trackBottom = enabled ? bottom : SettingsAccent.dimmed(bottom, scheme: scheme)
        let knobColor = enabled
            ? NSColor.white
            : (NSColor.white.blended(withFraction: 0.45, of: trackBottom) ?? NSColor.white)
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? SettingsAccent.toggleDuration : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        trackLayer.colors = [trackTop.cgColor, trackBottom.cgColor]
        trackLayer.borderColor = SettingsAccent.offBorder(scheme, contrast: contrast).cgColor
        trackLayer.borderWidth = on || contrast != .increased ? 0 : 1
        sheenLayer.isHidden = !on || !enabled
        knobLayer.backgroundColor = knobColor.cgColor
        knobLayer.frame = knob
        knobLayer.cornerRadius = knob.height / 2
        let scale: CGFloat = isPressed ? 0.92 : 1
        knobLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        knobLayer.shadowOpacity = isPressed ? 0.16 : 0.22
        CATransaction.commit()
    }
}

/// Native switch whose on state is painted with the Settings violet accent.
@MainActor
final class SettingsSwitch: NSSwitch {
    private let artwork = SettingsSwitchArtwork()

    var scheme: ColorScheme = .light { didSet { artwork.scheme = scheme } }
    var contrast: ColorSchemeContrast = .standard { didSet { artwork.contrast = contrast } }
    override var isEnabled: Bool { didSet { artwork.isEnabled = isEnabled } }
    override var state: NSControl.StateValue {
        get { super.state }
        set { super.state = newValue; artwork.setOn(newValue == .on, animated: window != nil) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if artwork.superview == nil {
            artwork.frame = bounds
            artwork.autoresizingMask = [.width, .height]
            addSubview(artwork)
        }
        artwork.isEnabled = isEnabled
        artwork.setOn(state == .on, animated: false)
    }

    /// A click toggles the cell directly, so the artwork follows the control after the action fires.
    func refreshArtwork(animated: Bool = true) {
        artwork.isEnabled = isEnabled
        artwork.setOn(state == .on, animated: animated)
    }

    override func mouseDown(with event: NSEvent) {
        artwork.isPressed = true
        super.mouseDown(with: event)
        artwork.isPressed = false
        refreshArtwork()
    }
}

/// Checkbox artwork drawn at the native 16 pt glyph size.
enum SettingsCheckboxArtwork {
    static let glyphSize = NSSize(width: 16, height: 16)

    static func image(isOn: Bool, scheme: ColorScheme, contrast: ColorSchemeContrast,
                      enabled: Bool, titleGap: CGFloat = 0) -> NSImage {
        let size = NSSize(width: glyphSize.width + titleGap, height: glyphSize.height)
        let image = NSImage(size: size, flipped: false) { _ in
            let box = NSRect(origin: .zero, size: glyphSize).insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: box, xRadius: 4.5, yRadius: 4.5)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setAlpha(enabled ? 1 : SettingsAccent.disabledAlpha)
            if isOn {
                NSGradient(colors: [SettingsAccent.top(scheme), SettingsAccent.bottom(scheme)])?
                    .draw(in: path, angle: -90)
                let sheen = NSBezierPath(roundedRect: box, xRadius: 4.5, yRadius: 4.5)
                NSGraphicsContext.saveGraphicsState()
                sheen.addClip()
                NSGradient(starting: NSColor(white: 1, alpha: 0.26), ending: NSColor(white: 1, alpha: 0))?
                    .draw(in: NSRect(x: box.minX, y: box.midY, width: box.width, height: box.height / 2),
                          angle: -90)
                NSGraphicsContext.restoreGraphicsState()
                let check = NSBezierPath()
                check.move(to: NSPoint(x: box.minX + box.width * 0.28, y: box.minY + box.height * 0.50))
                check.line(to: NSPoint(x: box.minX + box.width * 0.44, y: box.minY + box.height * 0.33))
                check.line(to: NSPoint(x: box.minX + box.width * 0.73, y: box.minY + box.height * 0.69))
                check.lineWidth = 1.9
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                NSColor.white.setStroke()
                check.stroke()
            } else {
                SettingsAccent.off(scheme).setFill()
                path.fill()
                let border = SettingsAccent.offBorder(scheme, contrast: contrast)
                if contrast == .increased {
                    border.setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Builds and refreshes the borderless toggle button that backs every Settings checkbox.
enum SettingsCheckboxButton {
    @MainActor
    static func make(title: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.setButtonType(.toggle)
        button.isBordered = false
        button.font = .systemFont(ofSize: 14)
        button.setAccessibilityRole(.checkBox)
        return button
    }

    @MainActor
    static func apply(_ button: NSButton, title: String, isOn: Bool, enabled: Bool,
                      scheme: ColorScheme, contrast: ColorSchemeContrast) {
        let gap: CGFloat = title.isEmpty ? 0 : 2
        button.title = title
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.image = SettingsCheckboxArtwork.image(isOn: false, scheme: scheme, contrast: contrast,
                                                     enabled: enabled, titleGap: gap)
        button.alternateImage = SettingsCheckboxArtwork.image(isOn: true, scheme: scheme, contrast: contrast,
                                                              enabled: enabled, titleGap: gap)
        button.state = isOn ? .on : .off
        button.isEnabled = enabled
    }
}

/// Switch control for Settings rows: native `NSSwitch` metrics with the violet on state.
struct SettingsSwitchControl: NSViewRepresentable {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeCoordinator() -> Coordinator { Coordinator(isOn: $isOn) }

    func makeNSView(context: Context) -> SettingsSwitch {
        let control = SettingsSwitch()
        control.target = context.coordinator
        control.action = #selector(Coordinator.changed(_:))
        return control
    }

    func updateNSView(_ control: SettingsSwitch, context: Context) {
        context.coordinator.isOn = $isOn
        control.scheme = scheme
        control.contrast = contrast
        control.controlSize = controlSize == .small || controlSize == .mini ? .small : .regular
        control.isEnabled = enabled
        let state: NSControl.StateValue = isOn ? .on : .off
        if control.state != state { control.state = state }
        control.refreshArtwork(animated: false)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SettingsSwitch, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    @MainActor
    final class Coordinator: NSObject {
        var isOn: Binding<Bool>
        init(isOn: Binding<Bool>) { self.isOn = isOn }
        @objc func changed(_ sender: SettingsSwitch) {
            sender.refreshArtwork()
            isOn.wrappedValue = sender.state == .on
        }
    }
}

/// Checkbox control without a title, for rows that render their own label next to the box.
struct SettingsCheckboxControl: NSViewRepresentable {
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeCoordinator() -> Coordinator { Coordinator(isOn: $isOn) }

    func makeNSView(context: Context) -> NSButton {
        SettingsCheckboxButton.make(title: "", target: context.coordinator,
                                    action: #selector(Coordinator.toggle(_:)))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.isOn = $isOn
        SettingsCheckboxButton.apply(button, title: "", isOn: isOn, enabled: enabled,
                                     scheme: scheme, contrast: contrast)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    @MainActor
    final class Coordinator: NSObject {
        var isOn: Binding<Bool>
        init(isOn: Binding<Bool>) { self.isOn = isOn }
        @objc func toggle(_ sender: NSButton) { isOn.wrappedValue = sender.state == .on }
    }
}

/// Settings switch style. `hidesLabel` covers rows that hide the toggle title and render
/// their own label, because `.labelsHidden()` does not reach a custom toggle style.
struct SettingsSwitchToggleStyle: ToggleStyle {
    var hidesLabel = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            if !hidesLabel { configuration.label }
            SettingsSwitchControl(isOn: configuration.$isOn)
        }
    }
}

/// Settings checkbox style; see `SettingsSwitchToggleStyle` for `hidesLabel`.
struct SettingsCheckboxToggleStyle: ToggleStyle {
    var hidesLabel = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            if !hidesLabel { configuration.label }
            SettingsCheckboxControl(isOn: configuration.$isOn)
        }
    }
}

/// Titled checkbox used by MCP source scopes; keeps a real `NSButton` for layout and accessibility.
struct SettingsCheckbox: NSViewRepresentable {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeCoordinator() -> Coordinator { Coordinator(isOn: $isOn) }

    func makeNSView(context: Context) -> NSButton {
        SettingsCheckboxButton.make(title: title, target: context.coordinator,
                                    action: #selector(Coordinator.toggle(_:)))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.isOn = $isOn
        SettingsCheckboxButton.apply(button, title: title, isOn: isOn, enabled: enabled,
                                     scheme: scheme, contrast: contrast)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    @MainActor
    final class Coordinator: NSObject {
        var isOn: Binding<Bool>
        init(isOn: Binding<Bool>) { self.isOn = isOn }
        @objc func toggle(_ sender: NSButton) { isOn.wrappedValue = sender.state == .on }
    }
}
