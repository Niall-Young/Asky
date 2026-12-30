import SwiftUI

struct DSKeycaps: View {
    let shortcut: String
    var recording = false

    static let symbols = [
        "⌃": "control", "⌥": "option", "⇧": "shift", "⌘": "command",
        "↵": "return", "↩": "return", "Return": "return", "⌫": "delete.left", "Delete": "delete.left",
        "⎋": "escape", "Escape": "escape", "⇥": "arrow.right.to.line", "Tab": "arrow.right.to.line",
        "←": "arrow.left", "→": "arrow.right", "↑": "arrow.up", "↓": "arrow.down"
    ]

    // Reserve space for long chords in the table instead of scaling down the caps.
    static func width(for shortcut: String) -> CGFloat {
        let keys = HotKeyRecorderField.keyCaps(for: shortcut)
        guard let last = keys.last else { return 0 }
        let prefix = CGFloat(keys.count - 1) * (DSSizing.keycap + DSSizing.keyGap)
        if last.count == 1 || symbols[last] != nil { return prefix + DSSizing.keycap }
        let name = (last as NSString).size(withAttributes: [.font: DSTypography.Token.kbd.font])
        return prefix + ceil(name.width) + 2 * DSSpacing.keyInset
    }

    var body: some View {
        let keys = HotKeyRecorderField.keyCaps(for: shortcut)
        let side = recording ? DSSizing.recordingKey : DSSizing.keycap
        HStack(spacing: recording ? DSSpacing.xs : DSSizing.keyGap) {
            ForEach(keys.indices, id: \.self) { index in
                let key = keys[index]
                let name = Self.symbols[key]
                let square = name != nil || key.count == 1
                Group {
                    if name == "control" {
                        // Round caps add one stroke width to the 5.1 × 2.3 pt centerline.
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 2.3))
                            path.addLine(to: CGPoint(x: 2.55, y: 0))
                            path.addLine(to: CGPoint(x: 5.1, y: 2.3))
                        }
                        .stroke(DSColor.Text.primary, style: StrokeStyle(lineWidth: DSBorderWidth.keyStroke,
                                                                        lineCap: .round, lineJoin: .round))
                        .frame(width: 5.1, height: 2.3)
                    } else if let name {
                        Image(systemName: name).font(DSTypography.keySymbol)
                            .foregroundStyle(DSColor.Text.primary)
                    } else {
                        DSLabel(key).dsTextStyle(.kbd).fixedSize()
                            .scaleEffect(square ? 1.06 : 1)
                            .padding(.horizontal, square ? DSSpacing.none : DSSpacing.keyInset)
                    }
                }
                .scaleEffect(recording ? 1.33 : 1)
                .frame(width: square ? side : nil, height: side)
                .padding(.horizontal, recording && !square ? DSSpacing.sm : DSSpacing.none)
                .overlay {
                    DSRadius.shape(recording ? DSRadius.recordingKey : DSRadius.keycap)
                        .strokeBorder(DSColor.Border.keycap, lineWidth: DSBorderWidth.regular)
                }
            }
        }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(shortcut)
    }
}

private final class DSRecorderReference {
    weak var field: HotKeyRecorderField?
}

struct DSHotKeyField: View {
    @State private var recorder = DSRecorderReference()
    @Binding var value: String
    var title = "Hotkey"
    var icon: LauncherFunctionIcon.Kind = .shortcuts
    var previewHover = false
    var reset: (() -> Void)?
    var apply: ((UInt32, UInt32, String) -> HotKeyApplyResult)?
    @State private var recording = false
    @State private var hovered = false
    @State private var clearHovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dsGlassOverride) private var glassOverride

    private var reveal: Bool { (hovered || previewHover) && enabled && !value.isEmpty }

    private func clear() {
        recorder.field?.cancelRecording()
        value = ""
        clearHovered = false
    }

    private var recorderControl: some View {
        let destination = DSHotkeyRecorderPopover.Destination(title: title, icon: icon, scheme: scheme,
                                                              showsClear: reveal, glassOverride: glassOverride)
        return HotKeyRecorderControl(
            label: value, allowsPlainKey: true, allowsDoubleTapModifier: false,
            onClear: { value = ""; clearHovered = false }, onRecordingChange: nil,
            onVisualStateChange: { active, _ in recording = active },
            apply: { key, flags, label in
                let result = apply?(key, flags, label) ?? .accepted
                if result == .accepted { value = label }
                return result
            }, destination: destination, onHover: { hovered = $0 }, onMount: { recorder.field = $0 }
        )
    }

    var body: some View {
        HStack(spacing: DSSpacing.accessoryGap) {
            ZStack(alignment: .leading) {
                if value.isEmpty {
                    DSLabel("Add Hotkey").dsTextStyle(.body, color: DSColor.Text.quaternary).lineLimit(1)
                } else {
                    DSKeycaps(shortcut: value)
                }
            }
            .padding(.leading, DSSpacing.xs)
            .frame(minWidth: max(DSSizing.shortcutColumn, DSKeycaps.width(for: value) + DSSizing.shortcutAccessory),
                   maxWidth: reset == nil ? .infinity : nil, alignment: .leading)
            .frame(height: DSSizing.shortcutHeight)
            .background {
                if reveal { DSRadius.shape(DSRadius.md).fill(DSColor.Surface.tag) }
            }
            .accessibilityHidden(true)
            .overlay { if enabled { recorderControl } }
            .onChange(of: glassOverride) { _, _ in recorder.field?.cancelRecording() }
            .onChange(of: scheme) { _, _ in recorder.field?.cancelRecording() }
            .focusable(enabled).dsControlFocus(visible: !recording)
            .onKeyPress(keys: [.space, .return]) { _ in
                recorder.field?.accessibilityPerformPress() == true ? .handled : .ignored
            }
            .overlay(alignment: .trailing) {
                if reveal {
                    Button(action: clear) {
                        Image(systemName: "xmark").font(DSTypography.clearSymbol)
                            .foregroundStyle(clearHovered ? DSColor.Icon.primary : DSColor.Icon.secondary)
                            .frame(width: DSSizing.keycap, height: DSSizing.keycap).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressScale).dsControlFocus()
                    .accessibilityLabel(L10n.text("清除快捷键", table: .windowManagement))
                    .dsActionProbe("clear:" + title, action: clear)
                    .onHover { clearHovered = $0 }
                    .padding(.trailing, DSSpacing.xs)
                }
            }
            .contentShape(Rectangle())
            .dsMetrics()
            if let reset {
                DSButton(title: L10n.text("重置"), style: .iconOnly, icon: "arrow.counterclockwise", action: reset)
            }
        }.opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
    }
}
