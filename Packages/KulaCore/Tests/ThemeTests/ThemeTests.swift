import Testing
@testable import Theme

@Suite struct ThemeTests {
    @Test func everySemanticColorResolvesInBothModes() {
        for name in SemanticColors.sourceTable.keys {
            for mode in Appearance.allCases {
                #expect(SemanticColors.resolve(name, mode) != nil, "\(name) \(mode)")
            }
        }
    }

    @Test func everyNativeNameMapsToASource() {
        for native in SemanticColors.nativeToSource.keys {
            #expect(SemanticColors.color(native: native, .light) != nil, "\(native)")
        }
    }

    @Test func paletteAlphaFollowsStep() {
        #expect(Palette.values["black90"]?.alpha == 0.9)
        #expect(Palette.values["white0"]?.alpha == 0)
    }

    @Test func warningAndNegativeTokensUseAppearanceAdaptivePalette() {
        #expect(SemanticColors.color(native: "textWarning", .light) == RGBA(hex: 0xAD690B, alpha: 1))
        #expect(SemanticColors.color(native: "textWarning", .dark) == RGBA(hex: 0xE8AD52, alpha: 1))
        #expect(SemanticColors.color(native: "backgroundWarningSubtle", .light) == RGBA(hex: 0xAD690B, alpha: 0.10))
        #expect(SemanticColors.color(native: "backgroundWarningSubtle", .dark) == RGBA(hex: 0xE8AD52, alpha: 0.14))
        #expect(SemanticColors.color(native: "textPositive", .light) == RGBA(hex: 0x157347, alpha: 1))
        #expect(SemanticColors.color(native: "textPositive", .dark) == RGBA(hex: 0x4BD18B, alpha: 1))
        #expect(SemanticColors.color(native: "backgroundPositiveSubtle", .light) == RGBA(hex: 0x1A9E5C, alpha: 0.12))
        #expect(SemanticColors.color(native: "backgroundPositiveSubtle", .dark) == RGBA(hex: 0x4BD18B, alpha: 0.15))

        let lightRed = RGBA(hex: 0xB84542, alpha: 1)
        let darkRedText = RGBA(hex: 0xDC726E, alpha: 1)
        let darkRedFill = RGBA(hex: 0xB54B48, alpha: 1)
        for token in ["textNegative", "iconNegative", "borderNegative"] {
            #expect(SemanticColors.color(native: token, .light) == lightRed, "\(token) light")
            #expect(SemanticColors.color(native: token, .dark) == darkRedText, "\(token) dark")
        }
        #expect(SemanticColors.color(native: "backgroundNegative", .light) == lightRed)
        #expect(SemanticColors.color(native: "backgroundNegative", .dark) == darkRedFill)
    }

    @Test func linkAndExtendedSemanticTokensResolveInBothModes() {
        #expect(SemanticColors.color(native: "textLink", .light) == RGBA(hex: 0x146BD9, alpha: 1))
        #expect(SemanticColors.color(native: "textLink", .dark) == RGBA(hex: 0x73B8FF, alpha: 1))
        #expect(ThemeColor.kTextLink.rgba(for: .light) == RGBA(hex: 0x146BD9, alpha: 1))
        #expect(ThemeColor.kTextLink.rgba(for: .dark) == RGBA(hex: 0x73B8FF, alpha: 1))
        #expect(ThemeColor.kTextDisabled.rgba(for: .light)?.alpha == 0.3)
        #expect(ThemeColor.kTextDisabled.rgba(for: .dark)?.alpha == 0.3)
        #expect(ThemeColor.kTextInverted.rgba(for: .light) == RGBA(hex: 0xFFFFFF, alpha: 1))
        #expect(ThemeColor.kTextInverted.rgba(for: .dark) == RGBA(hex: 0x0E0F11, alpha: 1))
        #expect(ThemeColor.kIconDisabled.rgba(for: .light)?.alpha == 0.3)
        #expect(ThemeColor.kBackgroundDisabled.rgba(for: .light)?.alpha == 0.02)
        #expect(ThemeColor.kBackgroundNeutralHover.rgba(for: .dark)?.alpha == 0.08)
        #expect(ThemeColor.kBackgroundTag.rgba(for: .light)?.alpha == 0.08)
        #expect(ThemeColor.kBackgroundTag.rgba(for: .dark)?.alpha == 0.10)
        #expect(ThemeColor.kBackgroundTagSelected.rgba(for: .light)?.alpha == 0.12)
        #expect(ThemeColor.kBackgroundTagSelected.rgba(for: .dark)?.alpha == 0.14)
        #expect(ThemeColor.kBackgroundHover.rgba(for: .light)?.alpha == 0.04)
        #expect(ThemeColor.kBackgroundHover.rgba(for: .dark)?.alpha == 0.04)
        #expect(ThemeColor.kBackgroundSelected.rgba(for: .light)?.alpha == 0.10)
        #expect(ThemeColor.kBackgroundSelected.rgba(for: .dark)?.alpha == 0.10)
        #expect(ThemeColor.kTextAccentPurple.rgba(for: .light) == RGBA(hex: 0x6A4FE0, alpha: 1))
        #expect(ThemeColor.kTextAccentPurple.rgba(for: .dark) == RGBA(hex: 0xA896FF, alpha: 1))
        #expect(ThemeColor.kTextAccentTeal.rgba(for: .light) == RGBA(hex: 0x0E7C7B, alpha: 1))
        #expect(ThemeColor.kTextAccentTeal.rgba(for: .dark) == RGBA(hex: 0x56D4CC, alpha: 1))
        #expect(ThemeColor.kOverlay.rgba(for: .dark)?.alpha == 0.6)
    }
}
