import SwiftUI

/// The preview circle and exported crop share a top-left origin in the oriented PNG's pixel space.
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
    @Environment(\.colorScheme) private var scheme
    static let diameter: CGFloat = 248

    init(image: CGImage, cancel: @escaping () -> Void, save: @escaping (CGRect) -> Void) {
        self.image = image
        self.cancel = cancel
        self.save = save
        _crop = State(initialValue: AgentAvatarCrop(image: image))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("裁剪头像", comment: ""))
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            viewport
            HStack(spacing: 10) {
                Button { crop.setZoom(crop.zoom / 1.25) } label: {
                    Image(mingCute: "minus.magnifyingglass", size: 17)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("缩小", comment: ""))
                Slider(value: Binding(get: { crop.zoom }, set: { crop.setZoom($0) }),
                       in: 1...crop.maximumZoom)
                    .accessibilityLabel(NSLocalizedString("缩放图片", comment: ""))
                Button { crop.setZoom(crop.zoom * 1.25) } label: {
                    Image(mingCute: "plus.magnifyingglass", size: 17)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("放大", comment: ""))
            }
            .tint(SolidWindowPalette.actionFill(scheme))
            HStack(spacing: AppDialogLayout.cardButtonRowSpacing) {
                Button(action: cancel) {
                    Text(NSLocalizedString("取消", comment: "")).frame(maxWidth: .infinity)
                }
                .buttonStyle(SolidActionButtonStyle(minHeight: AppDialogLayout.buttonHeight))
                .keyboardShortcut(.cancelAction)
                Button { save(crop.rect) } label: {
                    Text(NSLocalizedString("完成", comment: "")).frame(maxWidth: .infinity)
                }
                .buttonStyle(SolidActionButtonStyle(prominent: true, minHeight: AppDialogLayout.buttonHeight))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("agent-avatar-crop-save")
            }
            .font(.system(size: 14, weight: .semibold))
        }
        .padding(.horizontal, AppDialogLayout.horizontalPadding)
        .padding(.top, AppDialogLayout.topPadding)
        .padding(.bottom, AppDialogLayout.bottomPadding)
    }

    private var viewport: some View {
        let rect = crop.rect
        let scale = Self.diameter / rect.width
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return SolidWindowPalette.agentAvatarBackdrop(scheme)
            .frame(height: Self.diameter + 32)
            .overlay {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: crop.width * scale, height: crop.height * scale)
                    .offset(x: (crop.width / 2 - rect.midX) * scale, y: (crop.height / 2 - rect.midY) * scale)
            }
            .overlay {
                Canvas { context, size in
                    let bounds = CGRect(origin: .zero, size: size)
                    let circle = CGRect(x: bounds.midX - Self.diameter / 2, y: bounds.midY - Self.diameter / 2,
                                        width: Self.diameter, height: Self.diameter)
                    var mask = Path(bounds)
                    mask.addEllipse(in: circle)
                    context.fill(mask, with: .color(.black.opacity(0.52)), style: FillStyle(eoFill: true))
                    context.stroke(Path(ellipseIn: circle), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                }
            }
            .clipShape(shape)
            .contentShape(shape)
            .background(ActionArrowCursor(cursor: dragStart == nil ? .openHand : .closedHand))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let start = dragStart ?? crop
                    dragStart = start
                    crop = start.dragged(value.translation, in: Self.diameter)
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
