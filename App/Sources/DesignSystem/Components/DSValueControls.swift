import SwiftUI

struct DSProgressBar: View {
    let fraction: Double?
    @State private var windowVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                DSColor.Surface.tagSuccess
                if let fraction {
                    DSColor.Icon.success.frame(width: proxy.size.width * min(max(0, fraction), 1))
                        .animation(reduceMotion ? nil : DSSizing.slide, value: fraction)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !windowVisible)) { frame in
                        let phase = frame.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6)
                        let travel = reduceMotion ? 0.5 : (1 - cos(phase * .pi / 0.8)) / 2
                        DSColor.Icon.success.frame(width: proxy.size.width / 3)
                            .offset(x: proxy.size.width * 2 / 3 * travel)
                    }
                    .background(WindowVisibilityObserver(isVisible: $windowVisible))
                }
            }
        }
        .frame(height: DSSizing.progress).clipShape(DSRadius.shape(DSRadius.xs))
        .accessibilityRepresentation { ProgressView(value: fraction) }
    }
}

private struct DSNumber: View {
    let value: Int
    let unit: String
    var slider = false
    var body: some View {
        DSLabel(String(value) + unit).dsTextStyle(.control).monospacedDigit()
            .lineLimit(1).fixedSize()
            .frame(minWidth: slider ? DSSizing.sliderValue : DSSizing.valueWidth,
                   alignment: slider ? .trailing : .center)
    }
}

struct DSStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit = ""

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            step("−", by: -1)
            DSNumber(value: value, unit: unit)
            step("+", by: 1)
        }.frame(height: DSSizing.inlineInputHeight)
    }

    private func step(_ title: String, by delta: Int) -> some View {
        let atLimit = delta < 0 ? value <= range.lowerBound : value >= range.upperBound
        return Button { value += delta } label: {
            DSLabel(title).dsTextStyle(.cellTitle)
                .frame(width: DSSizing.iconButtonSize, height: DSSizing.iconButtonSize)
                .background(DSColor.Surface.controlFill, in: DSRadius.shape(DSRadius.sm))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale).dsControlFocus()
        .disabled(atLimit)
        .opacity(atLimit ? DSColor.Interaction.disabledOpacity : 1)
    }
}

struct DSSlider: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var unit = ""
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        face(focused: focused)
            .focusable(enabled).focused($focused).focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { event in
                adjust(by: event.key == .rightArrow ? 1 : -1)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityValue(String(value) + unit)
            .accessibilityAdjustableAction { adjust(by: $0 == .increment ? 1 : -1) }
            .opacity(enabled ? 1 : DSColor.Interaction.disabledOpacity)
    }

    func face(focused: Bool) -> some View {
        let span = CGFloat(range.upperBound) - CGFloat(range.lowerBound)
        let fraction = min(1, max(0, (CGFloat(value) - CGFloat(range.lowerBound)) / max(1, span)))
        let thumb = DSSizing.sliderThumb
        return HStack(spacing: DSSpacing.sm) {
            GeometryReader { proxy in
                let travel = max(1, proxy.size.width - thumb)
                let x = fraction * travel
                ZStack(alignment: .leading) {
                    DSColor.Surface.track.overlay(alignment: .leading) {
                        DSColor.Icon.primary.frame(width: x + thumb / 2)
                    }.frame(height: DSSizing.sliderTrack).clipShape(DSRadius.shape(DSRadius.xs))
                    Ellipse().fill(DSColor.Surface.thumb)
                        .overlay { Ellipse().strokeBorder(DSColor.Border.default, lineWidth: DSBorderWidth.hairline) }
                        .frame(width: thumb, height: thumb).dsElevation(.subtle)
                        .overlay {
                            if focused {
                                Ellipse().strokeBorder(DSColor.Interaction.focusRing, lineWidth: DSBorderWidth.focus)
                                    .padding(-DSSpacing.xxs).allowsHitTesting(false)
                            }
                        }
                        .offset(x: x)
                }
                .frame(height: DSSizing.formInputHeight)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                    let progress = min(1, max(0, (gesture.location.x - thumb / 2) / travel))
                    value = range.lowerBound + Int((progress * span).rounded())
                })
            }
            DSNumber(value: value, unit: unit, slider: true)
        }
        .frame(height: DSSizing.formInputHeight)
    }

    private func adjust(by delta: Int) {
        if delta > 0 && value < range.upperBound { value += 1 }
        if delta < 0 && value > range.lowerBound { value -= 1 }
    }
}
