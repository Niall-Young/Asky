#if DEBUG
import SwiftUI

struct DSTokenGallery: View {
    private static let palette: [(String, [(String, Color)])] = [
        ("Text", [
            ("primary", DSColor.Text.primary),
            ("secondary", DSColor.Text.secondary),
            ("tertiary", DSColor.Text.tertiary),
            ("quaternary", DSColor.Text.quaternary), ("placeholder", DSColor.Text.placeholder),
            ("disabled", DSColor.Text.disabled),
            ("inverse", DSColor.Text.inverse),
            ("accent", DSColor.Text.accent),
            ("success", DSColor.Text.success),
            ("warning", DSColor.Text.warning),
            ("danger", DSColor.Text.danger)
        ]),
        ("Icon", [
            ("primary", DSColor.Icon.primary),
            ("secondary", DSColor.Icon.secondary),
            ("tertiary", DSColor.Icon.tertiary),
            ("disabled", DSColor.Icon.disabled),
            ("accent", DSColor.Icon.accent),
            ("success", DSColor.Icon.success),
            ("warning", DSColor.Icon.warning),
            ("danger", DSColor.Icon.danger)
        ]),
        ("Border", [
            ("none", DSColor.Border.none),
            ("divider", DSColor.Border.divider),
            ("subtle", DSColor.Border.subtle),
            ("default", DSColor.Border.default),
            ("strong", DSColor.Border.strong),
            ("focus", DSColor.Border.focus),
            ("keycap", DSColor.Border.keycap),
            ("glassRim", DSColor.Border.glassRim),
            ("accent", DSColor.Border.accent),
            ("danger", DSColor.Border.danger)
        ]),
        ("Background", [
            ("canvas", DSColor.Background.canvas),
            ("grouped", DSColor.Background.grouped),
            ("elevated", DSColor.Background.elevated),
            ("sunken", DSColor.Background.sunken)
        ]),
        ("Surface", [
            ("card", DSColor.Surface.card),
            ("cardElevated", DSColor.Surface.cardElevated),
            ("action", DSColor.Surface.action),
            ("input", DSColor.Surface.input),
            ("pickerSelection", DSColor.Surface.pickerSelection),
            ("segment", DSColor.Surface.segment),
            ("inputFill", DSColor.Surface.inputFill),
            ("settingsField", DSColor.Surface.settingsField),
            ("settingsFieldHover", DSColor.Surface.settingsFieldHover),
            ("tag", DSColor.Surface.tag),
            ("tagSuccess", DSColor.Surface.tagSuccess),
            ("tagWarning", DSColor.Surface.tagWarning),
            ("tagDanger", DSColor.Surface.tagDanger),
            ("tagAccent", DSColor.Surface.tagAccent),
            ("track", DSColor.Surface.track),
            ("thumb", DSColor.Surface.thumb)
        ]),
        ("Interaction", [
            ("hover", DSColor.Interaction.hover),
            ("pressed", DSColor.Interaction.pressed),
            ("selected", DSColor.Interaction.selected),
            ("actionHover", DSColor.Interaction.actionHover),
            ("actionPressed", DSColor.Interaction.actionPressed),
            ("focusRing", DSColor.Interaction.focusRing)
        ]),
        ("Overlay", [
            ("scrim", DSColor.Overlay.scrim),
            ("popover", DSColor.Overlay.popover),
            ("floatingHUD", DSColor.Overlay.floatingHUD),
            ("edgeFade", DSColor.Overlay.edgeFade)
        ])
    ]

    private static let widths = [DSBorderWidth.none, DSBorderWidth.hairline, DSBorderWidth.thin,
                                 DSBorderWidth.regular, DSBorderWidth.focus]
    private static let radii = [DSRadius.none, DSRadius.xs, DSRadius.sm, DSRadius.md, DSRadius.lg,
                                DSRadius.xl, DSRadius.xxl, DSRadius.window]
    @Environment(\.self) private var environment

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            DSLabel("Color").dsTextStyle(.pageTitle)
            ForEach(Self.palette, id: \.0) { group, colors in
                VStack(alignment: .leading, spacing: DSSpacing.xs) {
                    DSLabel(group).dsTextStyle(.sectionHeader, color: DSColor.Text.tertiary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: DSSizing.addField), spacing: DSSpacing.sm)],
                              alignment: .leading, spacing: DSSpacing.xs) {
                        ForEach(colors, id: \.0) { name, color in
                            HStack(spacing: DSSpacing.xs) {
                                DSRadius.shape(DSRadius.xs).fill(color)
                                    .overlay(DSRadius.shape(DSRadius.xs).strokeBorder(DSColor.Border.subtle, lineWidth: DSBorderWidth.hairline))
                                    .frame(width: DSSizing.cellIconSize, height: DSSizing.cellIconSize)
                                DSLabel(name).dsTextStyle(.caption).lineLimit(1)
                                Spacer(minLength: DSSpacing.none)
                                DSLabel(contrast(color)).dsTextStyle(.monoCode, color: DSColor.Text.tertiary)
                            }
                        }
                    }
                }
            }
        }
        DSLabel("Typography").dsTextStyle(.pageTitle)
        DSFormCardBlock {
            ForEach(DSTypography.Token.allCases, id: \.self) { token in
                HStack(spacing: DSSpacing.md) {
                    VStack(alignment: .leading, spacing: DSSpacing.none) {
                        DSLabel(token.rawValue).dsTextStyle(.control)
                        DSLabel("\(Int(token.fontSize)) / \(Int(token.lineHeight)) pt")
                            .dsTextStyle(.monoCode, color: DSColor.Text.tertiary)
                    }.frame(width: DSSizing.shortcutColumn, alignment: .leading)
                    if token == .metricValue {
                        DSLabel("126   94   12,804").dsTextStyle(token).monospacedDigit()
                    } else {
                        DSLabel("Asky 设计系统").dsTextStyle(token)
                        Spacer()
                        DSLabel("Search in Asky\n搜索与快捷键").dsTextStyle(token, color: DSColor.Text.secondary)
                    }
                }
                .padding(.horizontal, DSSpacing.lg).padding(.vertical, DSSpacing.sm).dsRowBoundary()
            }
        }
        geometry
        effects
    }

    private var geometry: some View {
        VStack(alignment: .leading, spacing: DSSpacing.md) {
            DSLabel("Radius").dsTextStyle(.pageTitle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DSSizing.gridSize))]) {
                ForEach(Self.radii, id: \.self) { radius in
                    ZStack {
                        DSRadius.shape(radius).fill(DSColor.Surface.tagAccent)
                        DSRadius.shape(DSRadius.concentric(outer: radius, inset: DSSpacing.xs, minRadius: DSRadius.none))
                            .fill(DSColor.Background.canvas).padding(DSSpacing.xs)
                        DSLabel(String(Int(radius))).dsTextStyle(.kbd)
                    }.frame(width: DSSizing.gridSize, height: DSSizing.gridSize)
                }
            }
            DSLabel("Border width").dsTextStyle(.pageTitle)
            HStack {
                ForEach(Self.widths, id: \.self) { width in
                    DSLabel(String(format: "%g", width)).dsTextStyle(.kbd)
                        .frame(maxWidth: .infinity).frame(height: DSSizing.formInputHeight)
                        .overlay { DSBorderWidth.sample(width) }
                }
            }
        }
    }

    private var effects: some View {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
            DSLabel("Elevation").dsTextStyle(.pageTitle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DSSizing.shortcutColumn))], spacing: DSSpacing.lg) {
                ForEach(DSElevation.Level.allCases, id: \.self) { level in
                    DSLabel(level.rawValue).dsTextStyle(.caption).frame(maxWidth: .infinity)
                        .frame(height: DSSizing.heroIcon)
                        .background(DSColor.Surface.cardElevated, in: DSRadius.shape(DSRadius.lg)).dsElevation(level)
                }
            }
            DSLabel("Backdrop blur").dsTextStyle(.pageTitle)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DSSizing.addField))], spacing: DSSpacing.sm) {
                ForEach(DSBackdropBlur.allCases, id: \.self) { style in
                    DSLabel(style.rawValue).dsTextStyle(.caption)
                        .padding(DSSpacing.sm).dsBackdropBlur(style, in: DSRadius.shape(DSRadius.md))
                        .frame(maxWidth: .infinity).frame(height: DSSizing.gridSize)
                        .background(LinearGradient(colors: [DSColor.Surface.tagSuccess, DSColor.Surface.tagAccent, DSColor.Surface.tagWarning],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: DSRadius.shape(DSRadius.xl))
                }
            }
        }
    }

    private func contrast(_ color: Color) -> String {
        let bg = DSColor.Background.canvas.resolve(in: environment)
        let fg = color.resolve(in: environment)
        func channel(_ component: Float, _ base: Float) -> Double {
            let value = Double(component * fg.opacity + base * (1 - fg.opacity))
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let a = 0.2126 * channel(fg.red, bg.red) + 0.7152 * channel(fg.green, bg.green) + 0.0722 * channel(fg.blue, bg.blue)
        let b = Double(0.2126 * bg.linearRed + 0.7152 * bg.linearGreen + 0.0722 * bg.linearBlue)
        return String(format: "%.1f:1", (max(a, b) + 0.05) / (min(a, b) + 0.05))
    }
}
#endif
