import SwiftUI

/// Shared visible tile geometry for supplied artwork and built-in tool icons.
enum LauncherIconTile {
    static let size: CGFloat = 20
    static let resultSize: CGFloat = 21
    static let logoCanvas: CGFloat = 22
    static let cornerRadius: CGFloat = 5
    static let toolCornerRadius = cornerRadius
}

/// Fit the visible artwork to the command tile, leaving soft shadows intact.
struct LauncherApplicationIcon: View {
    let image: NSImage
    @Environment(\.launcherCommandIconScale) private var commandScale

    var body: some View {
        let bounds = LauncherActionAppIconCache.visibleBounds(of: image)
        let side = LauncherIconTile.size
        let canvas = side / max(bounds.width, bounds.height)
        Image(nsImage: image)
            .resizable().interpolation(.high).scaledToFit()
            .frame(width: canvas, height: canvas)
            .offset(x: (0.5 - bounds.midX) * canvas, y: (0.5 - bounds.midY) * canvas)
            .frame(width: side, height: side)
            .scaleEffect(commandScale)
    }
}

/// Use an explicit circular path so parent layout cannot adapt the tile corners.
struct LauncherIconClip: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    }
}

extension View {
    func launcherIconTile(cornerRadius: CGFloat = LauncherIconTile.cornerRadius) -> some View {
        frame(width: LauncherIconTile.size, height: LauncherIconTile.size)
            .clipShape(LauncherIconClip(radius: cornerRadius))
    }
}
