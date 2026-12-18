import Contracts
import SwiftUI

struct ModelProviderIcon: View {
    let image: NSImage
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

@MainActor
private func modelProviderImage(for id: String) -> NSImage {
    guard id != "custom", let image = NSImage(named: "ModelProvider-\(id)") else {
        return MingCute.image("brain")
    }
    return image
}

extension LocalAIProvider {
    @MainActor var providerIcon: NSImage { modelProviderImage(for: rawValue) }
}

extension ModelProfile {
    @MainActor var providerIcon: NSImage {
        configuration.localProvider?.providerIcon ?? modelProviderImage(for: resolvedProviderID)
    }
}
