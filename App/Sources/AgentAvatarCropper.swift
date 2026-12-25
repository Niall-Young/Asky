import SwiftUI

/// The preview circle and exported crop share a top-left origin in the oriented PNG's pixel space.
struct AgentAvatarCrop {
    static let minimumZoom: CGFloat = 0.25
    let width: CGFloat
    let height: CGFloat
    private(set) var zoom: CGFloat = 1
    var center: CGPoint

    init(image: CGImage) {
        width = CGFloat(image.width)
        height = CGFloat(image.height)
        center = CGPoint(x: width / 2, y: height / 2)
    }

    var maximumZoom: CGFloat { min(8, min(width, height) / 32) }
    var percentage: String { "\(Int((zoom * 100).rounded()))%" }

    var rect: CGRect {
        let side = (min(width, height) / zoom).rounded()
        // On each axis, keep the smaller of the image and crop inside the larger one.
        func origin(_ midpoint: CGFloat, _ length: CGFloat) -> CGFloat {
            let limit = length - side
            return min(max(0, limit), max(min(0, limit), (midpoint - side / 2).rounded()))
        }
        return CGRect(x: origin(center.x, width), y: origin(center.y, height), width: side, height: side)
    }

    mutating func setZoom(_ factor: CGFloat) {
        zoom = min(max(Self.minimumZoom, factor), maximumZoom)
        center = CGPoint(x: rect.midX, y: rect.midY)
    }

    mutating func setPercentage(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.hasSuffix("%") ? text.dropLast() : text[...]
        guard digits.allSatisfy(\.isNumber), let value = Int(digits) else { return }
        setZoom(CGFloat(value) / 100)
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
    let save: (CGRect) -> Void
    @State private var crop: AgentAvatarCrop
    @State private var dragStart: AgentAvatarCrop?
    @State private var initialZoom: CGFloat?
    @State private var zoomInput: String?
    @FocusState private var editingZoom: Bool
    @Environment(\.colorScheme) private var scheme
    static let diameter: CGFloat = 248

    init(image: CGImage, save: @escaping (CGRect) -> Void) {
        self.image = image
        self.save = save
        _crop = State(initialValue: AgentAvatarCrop(image: image))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("裁剪头像", comment: ""))
                .font(.system(size: 15, weight: .semibold))
                .padding(.trailing, 36)
                .frame(maxWidth: .infinity, alignment: .leading)
            viewport
            zoomControls
            Button {
                finishEditingZoom()
                save(crop.rect)
            } label: {
                Text(NSLocalizedString("完成", comment: "")).frame(maxWidth: .infinity)
            }
            .font(.system(size: 14, weight: .semibold))
            .buttonStyle(SolidActionButtonStyle(prominent: true, minHeight: AppDialogLayout.buttonHeight))
            .keyboardShortcut(editingZoom ? nil : .defaultAction)
            .accessibilityIdentifier("agent-avatar-crop-save")
        }
        .padding(.horizontal, AppDialogLayout.horizontalPadding)
        .padding(.top, AppDialogLayout.topPadding)
        .padding(.bottom, AppDialogLayout.bottomPadding)
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            zoomButton(increase: false)
            TextField("", text: Binding(
                get: { zoomInput ?? crop.percentage }, set: { zoomInput = $0 }
            ))
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .frame(width: 48, height: 26)
            .background(ActionArrowCursor(cursor: .iBeam))
            .focused($editingZoom)
            .onSubmit(finishEditingZoom)
            .onChange(of: editingZoom) { _, focused in
                if !focused { finishEditingZoom() }
            }
            .accessibilityLabel(NSLocalizedString("缩放图片", comment: ""))
            .accessibilityIdentifier("agent-avatar-crop-percentage")
            zoomButton(increase: true)
        }
        .padding(3)
        .background(SolidWindowPalette.cardBackground(scheme), in: RoundedRectangle(cornerRadius: 10))
    }

    private func finishEditingZoom() {
        if let zoomInput { crop.setPercentage(zoomInput) }
        zoomInput = nil
        editingZoom = false
    }

    private func zoomButton(increase: Bool) -> some View {
        let disabled = increase ? crop.zoom >= crop.maximumZoom : crop.zoom <= AgentAvatarCrop.minimumZoom
        let title = increase ? NSLocalizedString("放大", comment: "") : NSLocalizedString("缩小", comment: "")
        return Button {
            finishEditingZoom()
            crop.setZoom(increase ? crop.zoom * 1.25 : crop.zoom / 1.25)
        } label: {
            Image(systemName: increase ? "plus" : "minus")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
                .glassHoverFeedback(in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.pressScale)
        .focusable(false)
        .disabled(disabled && zoomInput == nil)
        .opacity(disabled && zoomInput == nil ? 0.4 : 1)
        .accessibilityLabel(title)
        .accessibilityIdentifier(increase ? "agent-avatar-crop-zoom-in" : "agent-avatar-crop-zoom-out")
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
                    if dragStart == nil { finishEditingZoom() }
                    let start = dragStart ?? crop
                    dragStart = start
                    crop = start.dragged(value.translation, in: Self.diameter)
                }
                .onEnded { _ in dragStart = nil })
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    if initialZoom == nil { finishEditingZoom() }
                    let start = initialZoom ?? crop.zoom
                    initialZoom = start
                    crop.setZoom(start * value.magnification)
                }
                .onEnded { _ in initialZoom = nil })
            .accessibilityIdentifier("agent-avatar-crop-viewport")
    }
}
