import SwiftUI

enum DSRadius {
    static let none: CGFloat = 0, xs: CGFloat = 4, sm: CGFloat = 6, md: CGFloat = 8
    static let lg: CGFloat = 10, xl: CGFloat = 12, xxl: CGFloat = 16
    static let window: CGFloat = 24, annotationText: CGFloat = 5

    static func concentric(outer: CGFloat, inset: CGFloat, minRadius: CGFloat = xs) -> CGFloat {
        max(minRadius, outer - inset)
    }

    static func button(height: CGFloat) -> CGFloat {
        height == DSSizing.formInputHeight ? md : sm
    }

    static func shape(_ radius: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }
    static let keycap: CGFloat = 5.5, recordingKey: CGFloat = 7, popover: CGFloat = 14
    static let pill = Capsule(style: .continuous)
    static let floatingToolbar = Capsule(style: .circular)
}

enum DSBorderWidth {
    static let keyStroke: CGFloat = 1.35
    static func field(_ variant: DSFieldVariant, focused: Bool) -> CGFloat {
        focused ? focus : variant == .settings ? none : regular
    }
    static let comet: CGFloat = 1.6
    static let none: CGFloat = 0, hairline: CGFloat = 0.5, thin: CGFloat = 0.75
    static let regular: CGFloat = 1, focus: CGFloat = 1.5

    #if DEBUG
    static func sample(_ width: CGFloat) -> some View {
        DSRadius.shape(DSRadius.md).strokeBorder(DSColor.Border.strong, lineWidth: width)
    }
    #endif
}

enum DSSpacing {
    static let none: CGFloat = 0, xxs: CGFloat = 2, xs: CGFloat = 4, sm: CGFloat = 8
    static let md: CGFloat = 12, lg: CGFloat = 16, xl: CGFloat = 20, xxl: CGFloat = 24
    // Match the keycap's vertical clearance. Capsules need one extra point at the curved edge.
    static func shortcutInsets(height: CGFloat, capsule: Bool) -> EdgeInsets {
        let clearance = (height - DSSizing.keycap) / 2
        return EdgeInsets(top: 0, leading: capsule ? height / 2 : md,
                          bottom: 0, trailing: clearance + (capsule ? 1 : 0))
    }

    static let sectionGap = sm
    // Cell title and subtitle line boxes already include their own leading.
    static let cellTextGap = none
    static let cardRowHorizontalPadding: CGFloat = 16
    static let tagInset: CGFloat = 8, buttonInset: CGFloat = 10, buttonIconInset: CGFloat = 8.5
    static let buttonGap: CGFloat = 5.5, keyInset: CGFloat = 6, accessoryGap: CGFloat = 6
}

enum DSSizing {
    static let iconPickerWidth: CGFloat = 44
    static let alertWidth: CGFloat = 284, permissionWidth: CGFloat = 300, inputAlertWidth: CGFloat = 312
    static let alertIcon: CGFloat = 56, alertDetailLimit: CGFloat = 132
    static let cellSingleHeight: CGFloat = 46, cellCompactRowHeight: CGFloat = 34
    static let floatingToolbarHeight: CGFloat = 36
    static let switchWidth: CGFloat = 36, switchHeight: CGFloat = 16
    static let thumbWidth: CGFloat = 21, thumbHeight: CGFloat = 13
    static let thumbInset = (switchHeight - thumbHeight) / 2
    static let buttonHeight: CGFloat = 24, iconButtonSize: CGFloat = 24, removeButton: CGFloat = 20, tagHeight: CGFloat = 20
    static let keycap: CGFloat = 20, indicator: CGFloat = 13
    static let inlineInputHeight: CGFloat = 26, formInputHeight: CGFloat = 32
    static let cellIconSize: CGFloat = 16, cellIconSpacing: CGFloat = 12, compactIcon: CGFloat = 16
    static let glyph: CGFloat = 14, headerButton: CGFloat = 32, segmentHeight: CGFloat = 28
    static let commandRow = cellSingleHeight, aliasColumn: CGFloat = 80
    static let standaloneShortcutColumn: CGFloat = 144
    static let shortcutColumn: CGFloat = 112, addField: CGFloat = 162, heroIcon: CGFloat = 48
    #if DEBUG
    static let previewHeight: CGFloat = 496, previewSidebar: CGFloat = 164
    #endif
    static let shortcutHeight: CGFloat = 28, recordingKey: CGFloat = 28
    static let shortcutAccessory = DSSpacing.xs * 3 + keycap
    static let keyGap: CGFloat = 3, checkbox: CGFloat = 14, folder: CGFloat = 15
    static let checkInset = DSSpacing.cardRowHorizontalPadding - (iconButtonSize - checkbox) / 2
    static let progress: CGFloat = 5, sliderTrack: CGFloat = 4, sliderThumb: CGFloat = 14
    static let multiline: CGFloat = 80, valueWidth: CGFloat = 54, gridSize: CGFloat = 72
    static let dragThreshold: CGFloat = 2, dot: CGFloat = 2.5, dragLayer = 10.0
    static let previewWidth: CGFloat = 148, windowPreviewHeight: CGFloat = 88
    static let metricHeight: CGFloat = 112, ruleField: CGFloat = 220
    static let sliderValue: CGFloat = 48
    static let disclosure = Animation.spring(response: 0.26, dampingFraction: 0.88)
    static let slide = Animation.spring(response: 0.22, dampingFraction: 0.86)
    static let readingWidth: CGFloat = 680
    static let actionBorder = DSBorderWidth.none, tagBorder = DSBorderWidth.none
    static let feedback = Animation.easeOut(duration: 0.12)
    static let spring = Animation.spring(duration: 0.2, bounce: 0.18)
}

extension EnvironmentValues {
    @Entry var dsGlassOverride: Bool? = nil
    #if DEBUG
    @Entry var dsShowMetrics = false
    #endif
}

extension View {
    @ViewBuilder func dsMetrics(line: CGFloat? = nil) -> some View {
        #if DEBUG
        overlay { DSGuide(line: line) }
        #else
        self
        #endif
    }
}

#if DEBUG
private struct DSGuide: View {
    let line: CGFloat?
    @Environment(\.dsShowMetrics) private var show
    @Environment(\.displayScale) private var scale
    var body: some View {
        if show {
            Canvas { context, size in
                let height = line ?? size.height
                guard height > 0 else { return }
                let pixel = 1 / scale
                for y in stride(from: CGFloat.zero, to: size.height, by: height) {
                    let box = CGRect(x: 0, y: y, width: size.width, height: height)
                    let center = floor(box.midY * scale) / scale
                    context.stroke(Path(box.insetBy(dx: pixel / 2, dy: pixel / 2)),
                                   with: .color(DSColor.Overlay.ruler.opacity(0.38)), lineWidth: pixel)
                    context.fill(Path(CGRect(x: 0, y: center, width: size.width, height: pixel)),
                                 with: .color(DSColor.Overlay.ruler.opacity(0.8)))
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
#endif

enum StatusToastLayout {
    static let singleLineHeight: CGFloat = 40
    static let inset: CGFloat = 6
    static let horizontalPadding = DSSpacing.lg
    static let contentHeight = singleLineHeight - 2 * inset
    static let icon: CGFloat = 18
    static let gap: CGFloat = 10
    static let cardInset = DSRadius.xxl - DSRadius.sm
    static let quickWidth: CGFloat = 380
    static let loadingWidth: CGFloat = 60
}

extension DSRadius {
    enum Feedback {
        case compact, expanded

        init(height: CGFloat) {
            self = height <= StatusToastLayout.singleLineHeight ? .compact : .expanded
        }

        var circular: Bool { self == .compact }
        var radius: CGFloat { circular ? StatusToastLayout.singleLineHeight / 2 : DSRadius.xxl }
        var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: radius, style: circular ? .circular : .continuous)
        }
        static let action = RoundedRectangle(cornerRadius: StatusToastLayout.contentHeight / 2, style: .circular)
    }
}
