import SwiftUI
import Theme

struct DSAIEffortTrack: View, Animatable {
    private let trackWidth = DSAISizing.track
    private let trackHeight = DSAISizing.tool
    private let thumbDiameter = DSAISizing.thumb
    private let dotDiameter = DSAISizing.detent
    private var endCapRadius: CGFloat { trackHeight / 2 }
    private var maximumX: CGFloat { trackWidth - endCapRadius }
    let count: Int
    let isOff: Bool
    let hoveredIndex: Int?
    nonisolated var thumbCenterX: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Use the displayed position even while snapping to the nearest detent.
    nonisolated var animatableData: CGFloat {
        get { thumbCenterX }
        set { thumbCenterX = newValue }
    }

    var showsStarlight: Bool {
        count > 1 && !isOff && thumbCenterX >= maximumX
    }

    var body: some View {
        let thumbRadius = thumbDiameter / 2
        let activeFillWidth = min(trackWidth, max(trackHeight, thumbCenterX + endCapRadius))

        // Single flush track capsule — active fill shares the exact outer edge with no nested bezel.
        ZStack(alignment: .leading) {
            trackCapsule
                .frame(width: trackWidth, height: trackHeight)

            // Active fill flush with the track capsule.
            DSRadius.AI.toolbar
                .fill(SolidWindowPalette.actionFill(scheme))
                .overlay {
                    if showsStarlight {
                        ReasoningMaxStarlightTrack(
                            trackWidth: trackWidth,
                            trackHeight: trackHeight,
                            thumbDiameter: trackHeight,
                            reduceMotion: reduceMotion
                        )
                    } else {
                        DSRadius.AI.toolbar
                            .fill(
                                LinearGradient(
                                    colors: [
                                        DSColor.AI.effortSheen(scheme),
                                        Color.clear,
                                    ],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                            .allowsHitTesting(false)
                    }
                }
                .transaction { $0.animation = nil }
                .clipShape(DSRadius.AI.toolbar)
                .frame(width: activeFillWidth, height: trackHeight)
                .opacity(isOff ? 0 : 1)

            // Detent dots along the track.
            ForEach(0..<count, id: \.self) { idx in
                let dotX = Self.centerX(for: idx, count: count)
                let isHovered = hoveredIndex == idx
                let isCoveredByFill = dotX < thumbCenterX
                let dotColor = isCoveredByFill && showsStarlight ? Color.clear :
                    DSColor.AI.effortDot(scheme, hovered: isHovered, covered: isCoveredByFill, off: isOff)
                Ellipse()
                    .fill(dotColor)
                    .transaction { $0.animation = nil }
                    .frame(width: dotDiameter, height: dotDiameter)
                    .offset(x: dotX - dotDiameter / 2)
            }

            // Crisp white circular thumb inset inside the track.
            Ellipse()
                .fill(DSColor.Surface.thumb)
                .overlay {
                    Ellipse()
                        .strokeBorder(
                            DSColor.AI.effortRim(scheme),
                            lineWidth: DSBorderWidth.hairline
                        )
                }
                .frame(width: thumbDiameter, height: thumbDiameter)
                .dsAIThumbShadow(scheme)
                .offset(x: thumbCenterX - thumbRadius)
        }
        .frame(width: trackWidth, height: trackHeight, alignment: .leading)
    }

    @ViewBuilder
    private var trackCapsule: some View {
        DSRadius.AI.toolbar
            .fill(DSColor.AI.effortTrack.color(for: scheme))
            .overlay {
                DSRadius.AI.toolbar
                    .strokeBorder(ThemeColor.kBorder.color(for: scheme), lineWidth: DSBorderWidth.thin)
            }
            .allowsHitTesting(false)
    }

    static func centerX(for index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return DSAISizing.track / 2 }
        let travelWidth = max(0, DSAISizing.track - (DSAISizing.tool / 2) * 2)
        let fraction = CGFloat(min(max(index, 0), count - 1)) / CGFloat(count - 1)
        return (DSAISizing.tool / 2) + fraction * travelWidth
    }

    static func index(for x: CGFloat, count: Int) -> Int {
        guard count > 1 else { return 0 }
        let travelWidth = max(1, DSAISizing.track - (DSAISizing.tool / 2) * 2)
        let normalized = min(max((x - (DSAISizing.tool / 2)) / travelWidth, 0), 1)
        return Int((normalized * CGFloat(count - 1)).rounded())
    }
}
