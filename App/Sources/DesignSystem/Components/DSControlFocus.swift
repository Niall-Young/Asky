import SwiftUI

private struct DSControlFocus<S: InsettableShape>: ViewModifier {
    let shape: S
    let inset: CGFloat
    var visible = true
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).focusEffectDisabled()
            .overlay {
                if focused && visible {
                    shape.strokeBorder(DSColor.Interaction.focusRing, lineWidth: DSBorderWidth.focus)
                        .padding(inset).allowsHitTesting(false)
                }
            }
    }
}

extension View {
    func dsControlFocus(inset: CGFloat = -DSSpacing.xxs, visible: Bool = true) -> some View {
        modifier(DSControlFocus(shape: DSRadius.shape(DSRadius.sm), inset: inset, visible: visible))
    }

    func dsControlFocus(in shape: some InsettableShape) -> some View {
        modifier(DSControlFocus(shape: shape, inset: -DSSpacing.xxs))
    }
}
