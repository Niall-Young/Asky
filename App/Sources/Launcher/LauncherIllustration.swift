import SwiftUI
import Theme

/// A tilted miniature and a raised detail, drawn in the launcher's 120 × 84 pt space.
struct LauncherIllustration: View {
    enum Symbol: CaseIterable {
        case search, scripts, scriptHistory, snippets, quicklinks, clipboard, notepad, calendar, plugin
    }

    let symbol: Symbol
    @Environment(\.colorScheme) private var scheme

    private var ink: Color { ThemeColor.kBackgroundPrimary.color(for: scheme) }
    private var glass: Color { ThemeColor.kTextInverted.color(for: scheme) }
    private var outline: Color { ThemeColor.kIconSubtle.color(for: scheme) }
    private var reflection: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.48), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        ZStack {
            Ellipse()
                .fill(EllipticalGradient(colors: [.black.opacity(0.16), .clear], endRadiusFraction: 0.5))
                .frame(width: 88, height: 10)
                .offset(y: 35)

            miniature
                .rotationEffect(.degrees(-9))
                .offset(x: -6, y: -3)
            Group {
                Capsule().frame(width: 10, height: 2.5)
                    .rotationEffect(.degrees(36)).offset(x: -51, y: -24)
                Capsule().frame(width: 8, height: 2.5)
                    .rotationEffect(.degrees(67)).offset(x: -41, y: -32)
            }
            .foregroundStyle(ThemeColor.kIconDisabled)

            detail
                .compositingGroup()
                .shadow(color: .black.opacity(scheme == .light ? 0.16 : 0.38), radius: 2, y: 2)
                .offset(x: 29, y: 12)
        }
        .frame(width: 120, height: 84)
        .accessibilityHidden(true)
    }

    private func sheet(_ width: CGFloat, _ height: CGFloat, radius: CGFloat = 9) -> some View {
        let shell = RoundedRectangle(cornerRadius: radius, style: .circular)
        return shell.fill(LinearGradient(colors: [glass.opacity(0.8), ink.opacity(0.16)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            .background(glass.opacity(0.88), in: shell)
            .overlay(shell.strokeBorder(ink.opacity(0.17), lineWidth: 1))
            .overlay(shell.inset(by: 1).strokeBorder(reflection))
            .frame(width: width, height: height)
            .shadow(color: .black.opacity(0.09), radius: 2, y: 2)
    }

    private func bar(_ width: CGFloat, _ height: CGFloat = 3, opacity: Double = 0.22) -> some View {
        Capsule().fill(ink.opacity(opacity)).frame(width: width, height: height)
    }

    private var windowDots: some View {
        HStack(spacing: 3) {
            ForEach(0..<3) { _ in bar(4, 4, opacity: 0.4) }
        }
    }

    @ViewBuilder private var miniature: some View {
        switch symbol {
        case .search, .plugin:
            sheet(88, 46, radius: 23).overlay {
                Image("StatusIcon").resizable()
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: 32, height: 32)
                    .offset(x: -9)
            }
        case .scripts:
            sheet(78, 52).overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    windowDots.padding(.bottom, 3)
                    HStack(spacing: 4) { bar(10, opacity: 0.4); bar(23) }
                    bar(20).padding(.leading, 9)
                    HStack(spacing: 4) { bar(7); bar(14, opacity: 0.36) }
                }
                .padding(9)
            }
        case .scriptHistory:
            ZStack {
                sheet(62, 44).rotationEffect(.degrees(18)).offset(x: 5, y: -6)
                sheet(70, 46).overlay(alignment: .leading) {
                    VStack(alignment: .leading, spacing: 5) {
                        bar(23)
                        Path { path in
                            path.addLines([.init(x: 0, y: 9), .init(x: 9, y: 9), .init(x: 13, y: 1),
                                           .init(x: 19, y: 17), .init(x: 24, y: 6), .init(x: 27, y: 9), .init(x: 35, y: 9)])
                        }
                        .stroke(outline, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 35, height: 18)
                        bar(30)
                    }.padding(.leading, 9)
                }.offset(x: -5, y: 4)
            }
        case .snippets:
            ZStack {
                sheet(52, 56, radius: 7).rotationEffect(.degrees(21)).offset(x: 9, y: -1)
                sheet(52, 56, radius: 7).overlay {
                    VStack(alignment: .leading, spacing: 5) {
                        bar(20, 4, opacity: 0.42)
                        bar(35, 2)
                        bar(27, 2).padding(3).background(ink.opacity(0.14), in: RoundedRectangle(cornerRadius: 2))
                        bar(33, 2)
                        bar(19, 2)
                    }
                }.offset(x: -9, y: 1)
            }
        case .quicklinks:
            sheet(80, 52).overlay {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        windowDots
                        bar(38, 8, opacity: 0.12).overlay(alignment: .leading) {
                            bar(4, 4, opacity: 0.42).padding(.leading, 3)
                        }
                    }
                    Divider()
                    bar(26, 4, opacity: 0.38)
                    bar(35, 2)
                    bar(19, 2)
                }.padding(8)
            }
        case .clipboard:
            sheet(52, 60).overlay {
                sheet(43, 50, radius: 5).overlay {
                    VStack(alignment: .leading, spacing: 5) {
                        bar(23, 3, opacity: 0.4)
                        bar(31, 2)
                        bar(26, 2)
                        bar(16, 2)
                    }
                }
            }
            .overlay(alignment: .top) {
                bar(24, 10, opacity: 0.48).overlay(bar(12, 2, opacity: 0.42)).offset(y: -4)
            }.offset(x: -6)
        case .notepad:
            sheet(56, 60, radius: 7).overlay {
                VStack(alignment: .leading, spacing: 6) {
                    bar(22, 4, opacity: 0.45)
                    ForEach(0..<4) { _ in bar(35, 1.5) }
                }.offset(x: 2)
            }
            .overlay(alignment: .leading) {
                VStack(spacing: 7) {
                    ForEach(0..<5) { _ in
                        bar(10, 3.5, opacity: 0.53).overlay(bar(8, 1, opacity: 0.13))
                    }
                }.offset(x: -4)
            }
        case .calendar:
            sheet(66, 54).overlay {
                VStack(spacing: 6) {
                    ForEach(0..<3) { _ in
                        HStack(spacing: 7) {
                            ForEach(0..<5) { _ in bar(4, 4, opacity: 0.32) }
                        }
                    }
                }.offset(y: 7)
            }
            .overlay(alignment: .top) {
                UnevenRoundedRectangle(topLeadingRadius: 9, topTrailingRadius: 9)
                    .fill(ink.opacity(0.22)).frame(height: 14)
                    .overlay {
                        HStack(spacing: 28) {
                            ForEach(0..<2) { _ in bar(4, 12, opacity: 0.55) }
                        }.offset(y: -5)
                    }
            }
        }
    }

    private func raised(_ shape: some Shape, line: CGFloat = 3) -> some View {
        shape.fill(glass)
            .overlay(shape.fill(LinearGradient(colors: [ink.opacity(0.02), ink.opacity(0.16)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)))
            .overlay(shape.stroke(outline, style: StrokeStyle(lineWidth: line, lineJoin: .round)))
    }

    @ViewBuilder private var detail: some View {
        switch symbol {
        case .search:
            Image(mingCute: "magnifyingglass", size: 52)
                .foregroundStyle(ThemeColor.kIconSubtle)
                .background {
                    // The lens in the 24 pt glyph is centered at (10.5, 10.5).
                    Circle().fill(glass.opacity(0.85))
                        .overlay(Circle().fill(ink.opacity(0.06)))
                        .overlay {
                            Circle().inset(by: 5).trim(from: 0.55, to: 0.68)
                                .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                        .frame(width: 32.5, height: 32.5)
                        .offset(x: -3.25, y: -3.25)
                }
                .rotationEffect(.degrees(8)).offset(x: 5, y: 1)
        case .scripts:
            raised(RoundedRectangle(cornerRadius: 9)).frame(width: 43, height: 35)
                .overlay {
                    Path { path in
                        path.addLines([.init(x: 10, y: 11), .init(x: 17, y: 17), .init(x: 10, y: 23)])
                        path.move(to: .init(x: 22, y: 23))
                        path.addLine(to: .init(x: 32, y: 23))
                    }
                    .stroke(outline, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                }
                .overlay(RoundedRectangle(cornerRadius: 7).inset(by: 2).strokeBorder(reflection))
                .rotationEffect(.degrees(10))
        case .scriptHistory:
            ZStack {
                raised(Circle(), line: 0).frame(width: 36, height: 36)
                Circle().trim(from: 0, to: 0.88)
                    .stroke(outline, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-158)).frame(width: 36, height: 36)
                Path { path in
                    path.addLines([.init(x: 1, y: 6), .init(x: 5.5, y: 15), .init(x: 14.5, y: 11)])
                    path.move(to: .init(x: 22, y: 12))
                    path.addLine(to: .init(x: 22, y: 22))
                    path.addLine(to: .init(x: 29, y: 26))
                }
                .stroke(outline, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .frame(width: 44, height: 44)
            }
        case .snippets:
            HStack(spacing: 5) {
                ForEach(0..<2) { _ in
                    raised(quote).frame(width: 15, height: 25)
                }
            }
            .rotationEffect(.degrees(9)).offset(x: -4, y: 3)
        case .quicklinks:
            ZStack {
                ForEach([-1, 1], id: \.self) { sign in
                    Capsule(style: .circular).stroke(glass, lineWidth: 7)
                        .overlay(Capsule(style: .circular).stroke(outline, lineWidth: 4))
                        .frame(width: 26, height: 16)
                        .offset(x: CGFloat(sign) * 12)
                }
                Capsule().fill(glass).frame(width: 20, height: 9)
                    .overlay(bar(18, 4, opacity: 0.6))
            }
            .rotationEffect(.degrees(-40))
        case .clipboard:
            raised(RoundedRectangle(cornerRadius: 6)).frame(width: 42, height: 34)
                .overlay {
                    Path { path in
                        path.move(to: .init(x: 5, y: 27))
                        path.addLine(to: .init(x: 15, y: 15))
                        path.addLine(to: .init(x: 21, y: 21))
                        path.addLine(to: .init(x: 28, y: 12))
                        path.addLine(to: .init(x: 37, y: 27))
                        path.closeSubpath()
                        path.addEllipse(in: CGRect(x: 9, y: 6, width: 6, height: 6))
                    }.fill(outline)
                }
                .rotationEffect(.degrees(12)).offset(x: -7)
        case .notepad:
            let ribbon = Path { path in
                path.move(to: .init(x: 0, y: 3))
                path.addQuadCurve(to: .init(x: 3, y: 0), control: .zero)
                path.addLine(to: .init(x: 21, y: 0))
                path.addQuadCurve(to: .init(x: 24, y: 3), control: .init(x: 24, y: 0))
                path.addLine(to: .init(x: 24, y: 36))
                path.addLine(to: .init(x: 12, y: 27))
                path.addLine(to: .init(x: 0, y: 36))
                path.closeSubpath()
            }
            raised(ribbon).frame(width: 24, height: 37)
                .overlay(bar(10, 3, opacity: 0.42).offset(y: -10))
                .rotationEffect(.degrees(11)).offset(x: -5)
        case .calendar:
            raised(Circle()).frame(width: 33, height: 33)
                .overlay {
                    Circle().strokeBorder(outline, lineWidth: 2).frame(width: 21, height: 21)
                    Circle().fill(outline).frame(width: 11, height: 11)
                }
                .offset(x: -3, y: 2)
        case .plugin:
            raised(puzzlePiece, line: 3.5).frame(width: 42, height: 42)
                .rotationEffect(.degrees(12)).offset(x: 5, y: -1)
        }
    }

    private var quote: Path {
        Path { path in
            path.addRoundedRect(in: CGRect(x: 0, y: 0, width: 15, height: 14), cornerSize: .init(width: 4, height: 4))
        }.union(Path { path in
            path.move(to: .init(x: 15, y: 9))
            path.addQuadCurve(to: .init(x: 4, y: 25), control: .init(x: 15, y: 21))
            path.addLine(to: .init(x: 1, y: 21))
            path.addQuadCurve(to: .init(x: 7, y: 10), control: .init(x: 8, y: 17))
            path.closeSubpath()
        })
    }

    private var puzzlePiece: Path {
        func tab(_ x: CGFloat, _ y: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x, y: y, width: 12, height: 12))
        }
        return Path(roundedRect: CGRect(x: 1, y: 10, width: 31, height: 31), cornerRadius: 4)
            .union(tab(10.5, 1))
            .union(tab(29, 19.5))
            .subtracting(tab(-3, 19.5))
            .subtracting(tab(10.5, 33))
    }
}
