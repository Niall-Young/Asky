import AppKit
import CoreText

@MainActor
enum DINish {
    private static let base: NSFont = {
        let size: CGFloat = 42
        guard let url = Bundle.main.url(forResource: "DINish-Bold", withExtension: "ttf", subdirectory: "ThirdParty/DINish"),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else {
            return .systemFont(ofSize: size, weight: .bold)
        }
        // Register once per process. Use the bundled descriptor even if another version is installed.
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }()

    static func bold(_ size: CGFloat) -> NSFont {
        CTFontCreateCopyWithAttributes(base, size, nil, nil)
    }
}
