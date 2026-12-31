import SwiftUI

struct OnboardingBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        let dark = scheme == .dark
        SolidWindowPalette.onboardingCanvas(scheme)
            .overlay {
                if !opaque {
                    Image("OnboardingAmbience")
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(x: -1.36, y: 1.36)
                        .offset(x: 170, y: 32)
                        .saturation(dark ? 0.50 : 0.46)
                        .hueRotation(.degrees(dark ? -84 : 0))
                        .brightness(dark ? 0.25 : 0)
                        .blur(radius: 13)
                        .opacity(dark ? 0.33 : 0.21)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
