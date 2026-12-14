import SwiftUI

/// The preview and exported square share a top-left origin in the oriented PNG's pixel space.
struct AgentAvatarCrop {
    let width: CGFloat
    let height: CGFloat
    var zoom: CGFloat = 1
    var center: CGPoint

    init(image: CGImage) {
        width = CGFloat(image.width)
        height = CGFloat(image.height)
        center = CGPoint(x: width / 2, y: height / 2)
    }

    var maximumZoom: CGFloat { min(8, min(width, height) / 32) }
    var rect: CGRect {
        let side = (min(width, height) / zoom).rounded()
        let x = min(max(0, (center.x - side / 2).rounded()), width - side)
        let y = min(max(0, (center.y - side / 2).rounded()), height - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    mutating func setZoom(_ factor: CGFloat) {
        zoom = min(max(1, factor), maximumZoom)
        center = CGPoint(x: rect.midX, y: rect.midY)
    }

    func dragged(_ translation: CGSize, in viewport: CGFloat) -> Self {
        var copy = self
        let scale = rect.width / viewport
        copy.center = CGPoint(x: rect.midX - translation.width * scale, y: rect.midY - translation.height * scale)
        copy.center = CGPoint(x: copy.rect.midX, y: copy.rect.midY)
        return copy
    }
}

struct AgentAvatarCropper: View {
    let image: CGImage
    let cancel: () -> Void
    let save: (CGRect) -> Void
    @State private var crop: AgentAvatarCrop
    @State private var dragStart: AgentAvatarCrop?
    @State private var initialZoom: CGFloat?
    private let side: CGFloat = 248

    init(image: CGImage, cancel: @escaping () -> Void, save: @escaping (CGRect) -> Void) {
        self.image = image
        self.cancel = cancel
        self.save = save
        _crop = State(initialValue: AgentAvatarCrop(image: image))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("裁剪头像", comment: ""))
                .font(.system(size: 16, weight: .semibold))
            viewport
            HStack(spacing: 10) {
                Button { crop.setZoom(crop.zoom / 1.25) } label: {
                    Image(mingCute: "minus.magnifyingglass", size: 17)
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("缩小", comment: ""))
                Slider(value: Binding(get: { crop.zoom }, set: { crop.setZoom($0) }),
                       in: 1...crop.maximumZoom)
                    .accessibilityLabel(NSLocalizedString("缩放图片", comment: ""))
                Button { crop.setZoom(crop.zoom * 1.25) } label: {
                    Image(mingCute: "plus.magnifyingglass", size: 17)
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("放大", comment: ""))
            }
            .frame(width: side)
            HStack(spacing: 10) {
                Button(action: cancel) {
                    Text(NSLocalizedString("取消", comment: "")).frame(maxWidth: .infinity)
                }
                .buttonStyle(SolidActionButtonStyle(radius: 11, minHeight: 38))
                .keyboardShortcut(.cancelAction)
                Button { save(crop.rect) } label: {
                    Text(NSLocalizedString("完成", comment: "")).frame(maxWidth: .infinity)
                }
                .buttonStyle(SolidActionButtonStyle(prominent: true, radius: 11, minHeight: 38))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("agent-avatar-crop-save")
            }
            .font(.system(size: 14, weight: .semibold))
        }
        .padding(AppDialogLayout.horizontalPadding)
    }

    private var viewport: some View {
        let rect = crop.rect
        let scale = side / rect.width
        return ZStack {
            Canvas { context, size in
                for row in 0..<Int(ceil(size.height / 10)) {
                    for col in 0..<Int(ceil(size.width / 10)) where (row + col).isMultiple(of: 2) {
                        context.fill(Path(CGRect(x: col * 10, y: row * 10, width: 10, height: 10)),
                                     with: .color(.primary.opacity(0.07)))
                    }
                }
            }
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: crop.width * scale, height: crop.height * scale)
                .offset(x: (crop.width / 2 - rect.midX) * scale, y: (crop.height / 2 - rect.midY) * scale)
        }
        .frame(width: side, height: side)
        .clipped()
        .overlay { Rectangle().strokeBorder(.primary.opacity(0.35), lineWidth: 1) }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? crop
                dragStart = start
                crop = start.dragged(value.translation, in: side)
            }
            .onEnded { _ in dragStart = nil })
        .simultaneousGesture(MagnifyGesture()
            .onChanged { value in
                let start = initialZoom ?? crop.zoom
                initialZoom = start
                crop.setZoom(start * value.magnification)
            }
            .onEnded { _ in initialZoom = nil })
        .accessibilityIdentifier("agent-avatar-crop-viewport")
    }
}
