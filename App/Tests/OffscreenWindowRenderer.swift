import AppKit
import Metal

@MainActor enum OffscreenWindowRenderer {
    /// cacheDisplay captures the opacity mask but skips the backdrop filter.
    /// Drive the actual layer tree on a 2x Metal target without ordering the window.
    static func capture(_ window: NSWindow, surface: NSView? = nil) throws -> NSBitmapImageRep {
        precondition(!window.isVisible && !NSApp.isActive)
        let root = surface ?? window.contentView!
        precondition(root.window === window)
        root.displayIfNeeded()
        CATransaction.flush()
        guard let layer = root.layer, let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { throw CocoaError(.featureUnsupported) }
        let width = Int(root.bounds.width * 2), height = Int(root.bounds.height * 2)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor),
              let fence = queue.makeCommandBuffer(),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        let original = layer.transform, position = layer.position
        defer {
            renderer.layer = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = original
            layer.position = position
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeScale(2, -2, 1)
        layer.position = CGPoint(x: CGFloat(width) * layer.anchorPoint.x, y: CGFloat(height) * (1 - layer.anchorPoint.y))
        renderer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        CATransaction.commit()
        renderer.layer = layer
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        fence.commit()
        fence.waitUntilCompleted()
        precondition(fence.status == .completed)
        texture.getBytes(context.data!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let image = NSBitmapImageRep(cgImage: context.makeImage()!)
        image.size = root.bounds.size
        return image
    }
}
