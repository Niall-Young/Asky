import AppKit
import Contracts
import CoreGraphics
import CoreText
import ScreenshotCore
import SwiftUI
import Theme
import UniformTypeIdentifiers

// MARK: - Localized Copy Helper (8-language fallback without mutating .strings)

enum CaptureMermaidCopy {
    nonisolated static func localized(
        zhHans: String,
        zhHant: String,
        en: String,
        ja: String,
        ko: String,
        es: String,
        fr: String,
        pt: String
    ) -> String {
        let lang = Bundle.main.preferredLocalizations.first ?? "zh-Hans"
        let fallback: String
        if lang.hasPrefix("zh-Hant") || lang.hasPrefix("zh-HK") || lang.hasPrefix("zh-TW") {
            fallback = zhHant
        } else if lang.hasPrefix("zh") {
            fallback = zhHans
        } else if lang.hasPrefix("ja") {
            fallback = ja
        } else if lang.hasPrefix("ko") {
            fallback = ko
        } else if lang.hasPrefix("es") {
            fallback = es
        } else if lang.hasPrefix("fr") {
            fallback = fr
        } else if lang.hasPrefix("pt") {
            fallback = pt
        } else {
            fallback = en
        }
        return Bundle.main.localizedString(forKey: zhHans, value: fallback, table: nil)
    }

    nonisolated static var diagramTab: String {
        localized(zhHans: "图表", zhHant: "圖表", en: "Diagram", ja: "図", ko: "다이어그램", es: "Diagrama", fr: "Diagramme", pt: "Diagrama")
    }

    nonisolated static var sourceTab: String {
        localized(zhHans: "源码", zhHant: "原始碼", en: "Source", ja: "ソース", ko: "소스", es: "Código", fr: "Source", pt: "Código")
    }

    nonisolated static var copyPNG: String {
        localized(zhHans: "复制 PNG", zhHant: "複製 PNG", en: "Copy PNG", ja: "PNGをコピー", ko: "PNG 복사", es: "Copiar PNG", fr: "Copier PNG", pt: "Copiar PNG")
    }

    nonisolated static var copiedPNG: String {
        localized(zhHans: "已复制 PNG", zhHant: "已複製 PNG", en: "PNG Copied", ja: "PNGをコピーしました", ko: "PNG 복사됨", es: "PNG copiado", fr: "PNG copié", pt: "PNG copiado")
    }

    nonisolated static var exportPNG: String {
        localized(zhHans: "导出 PNG", zhHant: "匯出 PNG", en: "Export PNG", ja: "PNGを書き出す", ko: "PNG 내보내기", es: "Exportar PNG", fr: "Exporter PNG", pt: "Exportar PNG")
    }

    nonisolated static var zoomPreview: String {
        localized(zhHans: "放大查看", zhHant: "放大檢視", en: "Zoom Preview", ja: "拡大表示", ko: "크게 보기", es: "Ampliar", fr: "Agrandir", pt: "Ampliar")
    }

    nonisolated static var expandTable: String {
        localized(zhHans: "展开查看", zhHant: "展開檢視", en: "Expand", ja: "拡大表示", ko: "펼쳐 보기", es: "Expandir", fr: "Développer", pt: "Expandir")
    }

    nonisolated static var copyTSV: String {
        localized(zhHans: "复制 TSV", zhHant: "複製 TSV", en: "Copy TSV", ja: "TSVをコピー", ko: "TSV 복사", es: "Copiar TSV", fr: "Copier TSV", pt: "Copiar TSV")
    }

    nonisolated static var tablePreviewTitle: String {
        localized(zhHans: "表格预览", zhHant: "表格預覽", en: "Table Preview", ja: "テーブルプレビュー", ko: "표 미리보기", es: "Vista previa de tabla", fr: "Aperçu du tableau", pt: "Prévia da tabela")
    }

    nonisolated static var quoteToAskyChat: String {
        localized(
            zhHans: "引用到 Asky 对话",
            zhHant: "引用到 Asky 對話",
            en: "Quote in Asky Chat",
            ja: "Asky チャットに引用",
            ko: "Asky 대화에 인용",
            es: "Citar en chat de Asky",
            fr: "Citer dans Asky",
            pt: "Citar no chat do Asky"
        )
    }

    nonisolated static var quotedToAskyChat: String {
        localized(
            zhHans: "已引用到 Asky 对话",
            zhHant: "已引用到 Asky 對話",
            en: "Quoted in Asky Chat",
            ja: "Asky チャットに引用しました",
            ko: "Asky 대화에 인용됨",
            es: "Citado en chat de Asky",
            fr: "Cité dans Asky",
            pt: "Citado no chat do Asky"
        )
    }
}

// MARK: - Semantic Palette (100% Asky ThemeColor & SolidWindowPalette Tokens, Zero Raw Colors per E10)

struct MermaidRenderPalette {
    let canvasFill: NSColor
    let nodeFill: NSColor
    let nodeElevatedFill: NSColor
    let clusterFill: NSColor
    let clusterBorder: NSColor
    let nodeBorder: NSColor
    let edgeStroke: NSColor
    let primaryText: NSColor
    let subtleText: NSColor
    let pillFill: NSColor
    let accentBlue: NSColor
    let accentPurple: NSColor
    let accentTeal: NSColor
    let positive: NSColor
    let warning: NSColor
    let warningFill: NSColor
    let negative: NSColor

    static func resolve(scheme: ColorScheme, contrast: ColorSchemeContrast) -> MermaidRenderPalette {
        MermaidRenderPalette(
            canvasFill: NSColor(SolidWindowPalette.chatCodeBlock(scheme)),
            nodeFill: NSColor(SolidWindowPalette.inputBackground(scheme)),
            nodeElevatedFill: NSColor(SolidWindowPalette.cardBackground(scheme)),
            clusterFill: ThemeColor.kBackgroundNeutral.nsColor(for: scheme),
            clusterBorder: NSColor(SolidWindowPalette.cardBorder(scheme, contrast: contrast)),
            nodeBorder: ThemeColor.kBorderPrimary.nsColor(for: scheme),
            edgeStroke: ThemeColor.kIconSubtle.nsColor(for: scheme),
            primaryText: ThemeColor.kText.nsColor(for: scheme),
            subtleText: ThemeColor.kTextSubtle.nsColor(for: scheme),
            pillFill: NSColor(SolidWindowPalette.chatCodeBlock(scheme)),
            accentBlue: ThemeColor.kTextLink.nsColor(for: scheme),
            accentPurple: ThemeColor("textAccentPurple").nsColor(for: scheme),
            accentTeal: ThemeColor("textAccentTeal").nsColor(for: scheme),
            positive: ThemeColor("textPositive").nsColor(for: scheme),
            warning: ThemeColor("textWarning").nsColor(for: scheme),
            warningFill: ThemeColor("backgroundWarningSubtle").nsColor(for: scheme),
            negative: ThemeColor("textNegative").nsColor(for: scheme)
        )
    }

    func fillColor(for tone: MermaidSemanticTone) -> NSColor {
        switch tone {
        case .neutral: nodeFill
        case .primary: primaryText
        case .subtle: nodeElevatedFill
        case .positive: positive
        case .warning: warningFill
        case .negative: negative
        case .accentBlue: accentBlue
        case .accentPurple: accentPurple
        case .accentTeal: accentTeal
        }
    }

    func strokeColor(for tone: MermaidSemanticTone) -> NSColor {
        switch tone {
        case .neutral: nodeBorder
        case .primary: primaryText
        case .subtle: edgeStroke
        case .positive: positive
        case .warning: warning
        case .negative: negative
        case .accentBlue: accentBlue
        case .accentPurple: accentPurple
        case .accentTeal: accentTeal
        }
    }

    func textColor(for tone: MermaidSemanticTone) -> NSColor {
        switch tone {
        case .subtle: subtleText
        case .positive: positive
        case .warning: warning
        case .negative: negative
        case .accentBlue: accentBlue
        case .accentPurple: accentPurple
        case .accentTeal: accentTeal
        default: primaryText
        }
    }
}

// MARK: - CoreGraphics + CoreText Vector Renderer

enum MermaidCGRenderer {
    static func draw(scene: MermaidScene, in ctx: CGContext, palette: MermaidRenderPalette, fillBackground: Bool = false) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(true)

        if fillBackground {
            ctx.setFillColor(palette.canvasFill.cgColor)
            ctx.fill(CGRect(origin: .zero, size: scene.canvasSize))
        }

        // 1. Clusters / Subgraphs / Sequence Grouping Frames / Timeline Sections
        for cluster in scene.clusters {
            drawCluster(cluster, in: ctx, palette: palette)
        }

        // 2. Paths / Connectors / Lifelines
        for path in scene.paths {
            drawPath(path, in: ctx, palette: palette)
        }

        // 3. Shapes (Nodes, Compartments, Notes, Actors, Pie Slices)
        for shape in scene.shapes {
            drawShape(shape, in: ctx, palette: palette)
        }

        // 4. Standalone Labels (Edge Labels, Titles, Legends, Pie Percentages)
        for label in scene.labels {
            drawLabel(label, in: ctx, palette: palette)
        }

        ctx.restoreGState()
    }

    /// Renders a crisp Retina `NSImage` (and optional PNG bytes) for clipboard copy, file export,
    /// and zoomed preview in `ContentPreviewWindow`.
    @MainActor
    static func renderImage(
        scene: MermaidScene,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast,
        scale: CGFloat = 2.0
    ) -> (image: NSImage, cgImage: CGImage)? {
        let palette = MermaidRenderPalette.resolve(scheme: scheme, contrast: contrast)
        let widthPx = max(2, Int((scene.canvasSize.width * scale).rounded()))
        let heightPx = max(2, Int((scene.canvasSize.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: widthPx,
                height: heightPx,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        // Flip to top-left origin to match SwiftUI Canvas coordinates.
        ctx.translateBy(x: 0, y: CGFloat(heightPx))
        ctx.scaleBy(x: scale, y: -scale)
        draw(scene: scene, in: ctx, palette: palette, fillBackground: true)

        guard let cgImage = ctx.makeImage() else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: scene.canvasSize)
        return (nsImage, cgImage)
    }

    // MARK: - Clusters

    private static func drawCluster(_ cluster: MermaidClusterPrimitive, in ctx: CGContext, palette: MermaidRenderPalette) {
        let rect = cluster.rect
        let path = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(palette.clusterFill.cgColor)
        ctx.fillPath()

        ctx.addPath(path)
        ctx.setStrokeColor(palette.clusterBorder.cgColor)
        ctx.setLineWidth(1)
        if cluster.operatorTag == nil {
            ctx.setLineDash(phase: 0, lengths: [4, 3])
        }
        ctx.strokePath()
        ctx.restoreGState()

        if let op = cluster.operatorTag, !op.isEmpty {
            let tagW = max(44, measureLineWidth(op, role: .caption) + 18)
            let tagH: CGFloat = 20
            let tagPath = CGMutablePath()
            tagPath.move(to: CGPoint(x: rect.minX, y: rect.minY))
            tagPath.addLine(to: CGPoint(x: rect.minX + tagW, y: rect.minY))
            tagPath.addLine(to: CGPoint(x: rect.minX + tagW, y: rect.minY + tagH - 6))
            tagPath.addLine(to: CGPoint(x: rect.minX + tagW - 6, y: rect.minY + tagH))
            tagPath.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tagH))
            tagPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(tagPath)
            ctx.setFillColor(palette.nodeElevatedFill.cgColor)
            ctx.fillPath()
            ctx.addPath(tagPath)
            ctx.setStrokeColor(palette.clusterBorder.cgColor)
            ctx.setLineWidth(1)
            ctx.strokePath()
            ctx.restoreGState()

            drawText(
                op,
                in: CGRect(x: rect.minX + 6, y: rect.minY + 2, width: tagW - 12, height: tagH - 4),
                role: .caption,
                alignment: .leading,
                color: palette.primaryText,
                ctx: ctx
            )

            if !cluster.title.isEmpty {
                drawText(
                    "[\(cluster.title)]",
                    in: CGRect(x: rect.minX + tagW + 8, y: rect.minY + 2, width: max(20, rect.width - tagW - 16), height: tagH - 4),
                    role: .caption,
                    alignment: .leading,
                    color: palette.subtleText,
                    ctx: ctx
                )
            }
        } else if !cluster.title.isEmpty {
            drawText(
                cluster.title,
                in: CGRect(x: rect.minX + 12, y: rect.minY + 8, width: max(20, rect.width - 24), height: 18),
                role: .caption,
                alignment: .leading,
                color: palette.subtleText,
                ctx: ctx
            )
        }

        for divider in cluster.dividers {
            ctx.saveGState()
            ctx.setStrokeColor(palette.clusterBorder.cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.move(to: CGPoint(x: rect.minX + 1, y: divider.y))
            ctx.addLine(to: CGPoint(x: rect.maxX - 1, y: divider.y))
            ctx.strokePath()
            ctx.restoreGState()

            if let label = divider.label, !label.isEmpty {
                drawText(
                    "[\(label)]",
                    in: CGRect(x: rect.minX + 10, y: divider.y + 4, width: max(20, rect.width - 20), height: 16),
                    role: .caption,
                    alignment: .leading,
                    color: palette.subtleText,
                    ctx: ctx
                )
            }
        }
    }

    // MARK: - Shapes

    private static func drawShape(_ shape: MermaidShapePrimitive, in ctx: CGContext, palette: MermaidRenderPalette) {
        let rect = shape.rect
        let isTimelineBadge = shape.id.hasPrefix("tl_period_")
        let isTimelineDot = shape.id.hasPrefix("tl_dot_")
        let isPieSwatch = shape.id.hasPrefix("pie_swatch_")
        let isSeqActivation = shape.id.hasPrefix("seq_act_")

        switch shape.kind {
        case let .pieSlice(center, radius, startAngle, endAngle):
            let slicePath = CGMutablePath()
            slicePath.move(to: center)
            slicePath.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
            slicePath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(slicePath)
            ctx.setFillColor(palette.fillColor(for: shape.tone).withAlphaComponent(0.84).cgColor)
            ctx.fillPath()
            ctx.addPath(slicePath)
            ctx.setStrokeColor(palette.canvasFill.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
            ctx.restoreGState()

        case .bullseye:
            ctx.saveGState()
            ctx.setStrokeColor(palette.primaryText.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
            ctx.setFillColor(palette.primaryText.cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 6, dy: 6))
            ctx.restoreGState()

        case .actor:
            drawActor(rect: rect, label: shape.label, in: ctx, palette: palette)

        case let .compartmentBox(sections, headerLines):
            drawCompartmentBox(rect: rect, headerLines: headerLines, sections: sections, in: ctx, palette: palette)

        case .cylinder:
            drawCylinder(rect: rect, label: shape.label, in: ctx, palette: palette)

        case .note:
            drawNote(rect: rect, label: shape.label, in: ctx, palette: palette)

        default:
            let fill: NSColor
            let stroke: NSColor
            if isPieSwatch || isTimelineDot || isSeqActivation {
                fill = palette.fillColor(for: shape.tone).withAlphaComponent(isSeqActivation ? 0.28 : 0.88)
                stroke = palette.strokeColor(for: shape.tone)
            } else if isTimelineBadge {
                fill = palette.fillColor(for: shape.tone).withAlphaComponent(0.16)
                stroke = palette.strokeColor(for: shape.tone).withAlphaComponent(0.65)
            } else if shape.tone == .primary {
                fill = palette.primaryText
                stroke = palette.primaryText
            } else {
                fill = palette.fillColor(for: shape.tone)
                stroke = palette.strokeColor(for: shape.tone)
            }

            let path = shapePath(for: shape.kind, in: rect)
            ctx.saveGState()
            if shape.filled {
                ctx.addPath(path)
                ctx.setFillColor(fill.cgColor)
                ctx.fillPath()
            }
            ctx.addPath(path)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokePath()

            if shape.kind == .subroutine {
                let inset: CGFloat = 8
                ctx.move(to: CGPoint(x: rect.minX + inset, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY))
                ctx.move(to: CGPoint(x: rect.maxX - inset, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
                ctx.strokePath()
            } else if shape.kind == .doubleCircle {
                ctx.strokeEllipse(in: rect.insetBy(dx: 4, dy: 4))
            }
            ctx.restoreGState()

            if !shape.label.isEmpty {
                let role: MermaidFontRole = (shape.id.hasPrefix("seq_") || isTimelineBadge) ? .nodeBold : .node
                let insetX: CGFloat = shape.kind == .diamond ? rect.width * 0.16 : 8
                drawText(
                    shape.label,
                    in: rect.insetBy(dx: insetX, dy: 4),
                    role: role,
                    alignment: .center,
                    color: palette.primaryText,
                    ctx: ctx
                )
            }
        }
    }

    private static func shapePath(for kind: MermaidShapeKind, in rect: CGRect) -> CGPath {
        switch kind {
        case .rectangle, .subroutine:
            return CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil)
        case .rounded:
            return CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        case .stadium:
            let r = min(rect.width, rect.height) / 2
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        case .circle, .doubleCircle:
            return CGPath(ellipseIn: rect, transform: nil)
        case .diamond:
            let p = CGMutablePath()
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            p.closeSubpath()
            return p
        case .hexagon:
            let dx = min(14, rect.width * 0.18)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: rect.minX + dx, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - dx, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX - dx, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + dx, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            p.closeSubpath()
            return p
        case .parallelogram:
            let skew = min(12, rect.width * 0.16)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: rect.minX + skew, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - skew, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
            return p
        case .trapezoid:
            let skew = min(12, rect.width * 0.16)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: rect.minX + skew, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - skew, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
            return p
        case .asymmetric:
            let notch = min(12, rect.width * 0.16)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX + notch, y: rect.midY))
            p.closeSubpath()
            return p
        default:
            return CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        }
    }

    private static func drawCylinder(rect: CGRect, label: String, in ctx: CGContext, palette: MermaidRenderPalette) {
        let ry = min(9, rect.height * 0.18)
        let bodyTop = rect.minY + ry
        let bodyBottom = rect.maxY - ry

        let bodyPath = CGMutablePath()
        bodyPath.move(to: CGPoint(x: rect.minX, y: bodyTop))
        bodyPath.addLine(to: CGPoint(x: rect.minX, y: bodyBottom))
        bodyPath.addCurve(
            to: CGPoint(x: rect.maxX, y: bodyBottom),
            control1: CGPoint(x: rect.minX, y: rect.maxY + ry * 0.35),
            control2: CGPoint(x: rect.maxX, y: rect.maxY + ry * 0.35)
        )
        bodyPath.addLine(to: CGPoint(x: rect.maxX, y: bodyTop))
        bodyPath.addCurve(
            to: CGPoint(x: rect.minX, y: bodyTop),
            control1: CGPoint(x: rect.maxX, y: rect.minY - ry * 0.35),
            control2: CGPoint(x: rect.minX, y: rect.minY - ry * 0.35)
        )
        bodyPath.closeSubpath()

        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.setFillColor(palette.nodeFill.cgColor)
        ctx.fillPath()
        ctx.addPath(bodyPath)
        ctx.setStrokeColor(palette.nodeBorder.cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        let topEllipse = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: ry * 2)
        ctx.setFillColor(palette.nodeElevatedFill.cgColor)
        ctx.fillEllipse(in: topEllipse)
        ctx.setStrokeColor(palette.nodeBorder.cgColor)
        ctx.strokeEllipse(in: topEllipse)
        ctx.restoreGState()

        if !label.isEmpty {
            drawText(
                label,
                in: CGRect(x: rect.minX + 8, y: bodyTop + ry * 0.6, width: rect.width - 16, height: max(14, bodyBottom - bodyTop)),
                role: .node,
                alignment: .center,
                color: palette.primaryText,
                ctx: ctx
            )
        }
    }

    private static func drawNote(rect: CGRect, label: String, in ctx: CGContext, palette: MermaidRenderPalette) {
        let fold: CGFloat = 9
        let body = CGMutablePath()
        body.move(to: CGPoint(x: rect.minX, y: rect.minY))
        body.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        body.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        body.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        body.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        body.closeSubpath()

        ctx.saveGState()
        ctx.addPath(body)
        ctx.setFillColor(palette.warningFill.cgColor)
        ctx.fillPath()
        ctx.addPath(body)
        ctx.setStrokeColor(palette.warning.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()

        ctx.move(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        ctx.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY + fold))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        ctx.strokePath()
        ctx.restoreGState()

        drawText(
            label,
            in: rect.insetBy(dx: 8, dy: 4),
            role: .caption,
            alignment: .center,
            color: palette.primaryText,
            ctx: ctx
        )
    }

    private static func drawActor(rect: CGRect, label: String, in ctx: CGContext, palette: MermaidRenderPalette) {
        let cx = rect.midX
        let headR: CGFloat = 6
        let headCenterY = rect.minY + headR + 2
        let neckY = headCenterY + headR
        let hipY = neckY + 11

        ctx.saveGState()
        ctx.setStrokeColor(palette.primaryText.cgColor)
        ctx.setLineWidth(1.3)
        ctx.strokeEllipse(in: CGRect(x: cx - headR, y: headCenterY - headR, width: headR * 2, height: headR * 2))
        ctx.move(to: CGPoint(x: cx, y: neckY))
        ctx.addLine(to: CGPoint(x: cx, y: hipY))
        ctx.move(to: CGPoint(x: cx - 9, y: neckY + 4))
        ctx.addLine(to: CGPoint(x: cx + 9, y: neckY + 4))
        ctx.move(to: CGPoint(x: cx, y: hipY))
        ctx.addLine(to: CGPoint(x: cx - 7, y: hipY + 9))
        ctx.move(to: CGPoint(x: cx, y: hipY))
        ctx.addLine(to: CGPoint(x: cx + 7, y: hipY + 9))
        ctx.strokePath()
        ctx.restoreGState()

        drawText(
            label,
            in: CGRect(x: rect.minX, y: hipY + 11, width: rect.width, height: max(16, rect.maxY - (hipY + 11))),
            role: .nodeBold,
            alignment: .center,
            color: palette.primaryText,
            ctx: ctx
        )
    }

    private static func drawCompartmentBox(
        rect: CGRect,
        headerLines: [String],
        sections: [[String]],
        in ctx: CGContext,
        palette: MermaidRenderPalette
    ) {
        let outerPath = CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        let headerLineH = MermaidTextMeasurer.lineHeight(for: .nodeBold)
        let headerH = CGFloat(max(1, headerLines.count)) * headerLineH + 14

        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.setFillColor(palette.nodeFill.cgColor)
        ctx.fillPath()

        // Subtle shaded header compartment.
        ctx.saveGState()
        ctx.addPath(outerPath)
        ctx.clip()
        ctx.setFillColor(palette.nodeElevatedFill.cgColor)
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(rect.height, headerH)))
        ctx.restoreGState()

        ctx.addPath(outerPath)
        ctx.setStrokeColor(palette.nodeBorder.cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()

        var y = rect.minY + 7
        for (idx, line) in headerLines.enumerated() {
            let isTitle = idx == headerLines.count - 1
            drawText(
                line,
                in: CGRect(x: rect.minX + 10, y: y, width: rect.width - 20, height: headerLineH),
                role: isTitle ? .nodeBold : .caption,
                alignment: .center,
                color: isTitle ? palette.primaryText : palette.subtleText,
                ctx: ctx
            )
            y += headerLineH
        }
        y = rect.minY + headerH

        let monoH = MermaidTextMeasurer.lineHeight(for: .mono)
        for section in sections {
            ctx.setStrokeColor(palette.clusterBorder.cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            ctx.strokePath()
            y += 7
            for member in section {
                drawText(
                    member,
                    in: CGRect(x: rect.minX + 12, y: y, width: rect.width - 24, height: monoH),
                    role: .mono,
                    alignment: .leading,
                    color: palette.subtleText,
                    ctx: ctx
                )
                y += monoH + 2
            }
            y += 5
        }
        ctx.restoreGState()
    }

    // MARK: - Paths & Markers

    private static func drawPath(_ path: MermaidPathPrimitive, in ctx: CGContext, palette: MermaidRenderPalette) {
        guard path.points.count >= 2 else { return }
        let strokeColor = palette.strokeColor(for: path.tone)

        ctx.saveGState()
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(path.style == .thick ? 2.4 : 1.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        if path.style == .dashed {
            ctx.setLineDash(phase: 0, lengths: [5, 4])
        }

        let cgPath = CGMutablePath()
        cgPath.move(to: path.points[0])
        if path.smoothed && path.points.count >= 3 {
            for i in 1..<(path.points.count - 1) {
                let prev = path.points[i - 1]
                let curr = path.points[i]
                let next = path.points[i + 1]
                let mid = CGPoint(x: (curr.x + next.x) / 2, y: (curr.y + next.y) / 2)
                if i == 1 {
                    let firstMid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
                    cgPath.addLine(to: firstMid)
                }
                cgPath.addQuadCurve(to: mid, control: curr)
            }
            cgPath.addLine(to: path.points.last!)
        } else {
            for pt in path.points.dropFirst() {
                cgPath.addLine(to: pt)
            }
        }
        ctx.addPath(cgPath)
        ctx.strokePath()
        ctx.restoreGState()

        if path.startMarker != .none {
            drawMarker(path.startMarker, at: path.points[0], from: path.points[1], in: ctx, color: strokeColor, fill: palette.nodeFill)
        }
        if path.endMarker != .none {
            let last = path.points.count - 1
            drawMarker(path.endMarker, at: path.points[last], from: path.points[last - 1], in: ctx, color: strokeColor, fill: palette.nodeFill)
        }
    }

    private static func drawMarker(
        _ kind: MermaidMarkerKind,
        at tip: CGPoint,
        from tail: CGPoint,
        in ctx: CGContext,
        color: NSColor,
        fill: NSColor
    ) {
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        ctx.saveGState()
        ctx.translateBy(x: tip.x, y: tip.y)
        ctx.rotate(by: angle)
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.setLineWidth(1.3)
        ctx.setLineJoin(.round)

        switch kind {
        case .none:
            break
        case .arrow:
            let p = CGMutablePath()
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: -9, y: -4.2))
            p.addLine(to: CGPoint(x: -9, y: 4.2))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.fillPath()
        case .openArrow:
            ctx.move(to: CGPoint(x: -9, y: -4.5))
            ctx.addLine(to: .zero)
            ctx.addLine(to: CGPoint(x: -9, y: 4.5))
            ctx.strokePath()
        case .hollowTriangle:
            let p = CGMutablePath()
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: -11, y: -5.5))
            p.addLine(to: CGPoint(x: -11, y: 5.5))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.setFillColor(fill.cgColor)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.strokePath()
        case .filledDiamond, .hollowDiamond:
            let p = CGMutablePath()
            p.move(to: .zero)
            p.addLine(to: CGPoint(x: -6, y: -4.2))
            p.addLine(to: CGPoint(x: -12, y: 0))
            p.addLine(to: CGPoint(x: -6, y: 4.2))
            p.closeSubpath()
            ctx.addPath(p)
            ctx.setFillColor(kind == .filledDiamond ? color.cgColor : fill.cgColor)
            ctx.fillPath()
            ctx.addPath(p)
            ctx.strokePath()
        case .circle:
            let r: CGFloat = 3.5
            let circle = CGRect(x: -r * 2, y: -r, width: r * 2, height: r * 2)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.strokeEllipse(in: circle)
        case .cross:
            ctx.move(to: CGPoint(x: -7, y: -4))
            ctx.addLine(to: CGPoint(x: -1, y: 4))
            ctx.move(to: CGPoint(x: -7, y: 4))
            ctx.addLine(to: CGPoint(x: -1, y: -4))
            ctx.strokePath()
        case .crowsFootOne:
            ctx.move(to: CGPoint(x: -5, y: -5))
            ctx.addLine(to: CGPoint(x: -5, y: 5))
            ctx.move(to: CGPoint(x: -9, y: -5))
            ctx.addLine(to: CGPoint(x: -9, y: 5))
            ctx.strokePath()
        case .crowsFootZeroOrOne:
            ctx.move(to: CGPoint(x: -5, y: -5))
            ctx.addLine(to: CGPoint(x: -5, y: 5))
            ctx.strokePath()
            let c = CGRect(x: -13, y: -3.5, width: 7, height: 7)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: c)
            ctx.strokeEllipse(in: c)
        case .crowsFootMany:
            ctx.move(to: CGPoint(x: -10, y: 0))
            ctx.addLine(to: CGPoint(x: -1, y: -5.5))
            ctx.move(to: CGPoint(x: -10, y: 0))
            ctx.addLine(to: CGPoint(x: -1, y: 5.5))
            ctx.move(to: CGPoint(x: -10, y: -5))
            ctx.addLine(to: CGPoint(x: -10, y: 5))
            ctx.strokePath()
        case .crowsFootZeroOrMany:
            ctx.move(to: CGPoint(x: -10, y: 0))
            ctx.addLine(to: CGPoint(x: -1, y: -5.5))
            ctx.move(to: CGPoint(x: -10, y: 0))
            ctx.addLine(to: CGPoint(x: -1, y: 5.5))
            ctx.strokePath()
            let c = CGRect(x: -17, y: -3.5, width: 7, height: 7)
            ctx.setFillColor(fill.cgColor)
            ctx.fillEllipse(in: c)
            ctx.strokeEllipse(in: c)
        }
        ctx.restoreGState()
    }

    // MARK: - Labels & CoreText Drawing

    private static func drawLabel(_ label: MermaidLabelPrimitive, in ctx: CGContext, palette: MermaidRenderPalette) {
        if label.hasPillBackground {
            let pill = CGPath(roundedRect: label.rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.saveGState()
            ctx.addPath(pill)
            ctx.setFillColor(palette.pillFill.withAlphaComponent(0.92).cgColor)
            ctx.fillPath()
            ctx.addPath(pill)
            ctx.setStrokeColor(palette.clusterBorder.cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()
            ctx.restoreGState()
        }
        drawText(
            label.text,
            in: label.rect.insetBy(dx: 3, dy: 1),
            role: label.role,
            alignment: label.alignment,
            color: palette.textColor(for: label.tone),
            ctx: ctx
        )
    }

    private static func nsFont(for role: MermaidFontRole) -> NSFont {
        let size = MermaidTextMeasurer.fontSize(for: role)
        switch role {
        case .title, .nodeBold:
            return .systemFont(ofSize: size, weight: .semibold)
        case .mono:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        case .node, .edge, .caption:
            return .systemFont(ofSize: size, weight: .regular)
        }
    }

    private static func measureLineWidth(_ text: String, role: MermaidFontRole) -> CGFloat {
        let attr = NSAttributedString(string: text, attributes: [.font: nsFont(for: role)])
        let line = CTLineCreateWithAttributedString(attr)
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    private static func drawText(
        _ text: String,
        in rect: CGRect,
        role: MermaidFontRole,
        alignment: MermaidTextAlignment,
        color: NSColor,
        ctx: CGContext
    ) {
        guard !text.isEmpty, rect.width > 2, rect.height > 2 else { return }
        let font = nsFont(for: role)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let lineHeight = MermaidTextMeasurer.lineHeight(for: role)
        let totalTextHeight = CGFloat(lines.count) * lineHeight
        let startY = rect.minY + max(0, (rect.height - totalTextHeight) / 2)

        ctx.saveGState()
        ctx.textMatrix = .identity
        for (idx, rawLine) in lines.enumerated() {
            guard !rawLine.isEmpty else { continue }
            let attr = NSAttributedString(string: rawLine, attributes: [
                .font: font,
                .foregroundColor: color,
            ])
            let ctLine = CTLineCreateWithAttributedString(attr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, nil))

            let x: CGFloat
            switch alignment {
            case .leading: x = rect.minX
            case .center: x = rect.minX + max(0, (rect.width - lineWidth) / 2)
            case .trailing: x = rect.maxX - lineWidth
            }
            let baselineY = startY + CGFloat(idx) * lineHeight + (lineHeight - (ascent + descent)) / 2 + ascent

            // CoreText draws upright in standard (bottom-up) y-coordinates; flip locally around baseline.
            ctx.saveGState()
            ctx.translateBy(x: x, y: baselineY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(ctLine, ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}

// MARK: - SwiftUI Native Mermaid Canvas View (Reuses ChatCodeBlock Container, Zero Extra Card Chrome)

struct ChatMermaidCanvasView: View {
    let diagram: MermaidDiagram
    let onCopyPNG: () -> Void
    let onExportPNG: () -> Void
    let onZoomPreview: () -> Void
    let onToggleSource: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var containerWidth: CGFloat = 0

    var body: some View {
        let scene = diagram.layout(measurer: .coreText)
        let palette = MermaidRenderPalette.resolve(scheme: scheme, contrast: contrast)
        let natural = scene.canvasSize
        let needsHorizontalScroll = containerWidth > 40 && natural.width > containerWidth * 1.15
        let scale: CGFloat = {
            guard containerWidth > 40, !needsHorizontalScroll, natural.width > containerWidth else { return 1.0 }
            return max(0.75, containerWidth / natural.width)
        }()
        let renderedSize = CGSize(
            width: ceil(natural.width * scale),
            height: ceil(natural.height * scale)
        )

        Group {
            if needsHorizontalScroll {
                AskyScrollView(.horizontal) {
                    canvas(scene: scene, palette: palette, scale: 1.0, size: natural)
                }
                .frame(height: natural.height)
            } else {
                canvas(scene: scene, palette: palette, scale: scale, size: renderedSize)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
        .contextMenu {
            Button(CaptureMermaidCopy.zoomPreview, action: onZoomPreview)
            Button(CaptureMermaidCopy.copyPNG, action: onCopyPNG)
            Button(CaptureMermaidCopy.exportPNG, action: onExportPNG)
            Divider()
            Button(CaptureMermaidCopy.sourceTab, action: onToggleSource)
        }
    }

    private func canvas(scene: MermaidScene, palette: MermaidRenderPalette, scale: CGFloat, size: CGSize) -> some View {
        Canvas(opaque: false, rendersAsynchronously: false) { context, _ in
            context.withCGContext { cg in
                cg.saveGState()
                if abs(scale - 1.0) > 0.001 {
                    cg.scaleBy(x: scale, y: scale)
                }
                MermaidCGRenderer.draw(scene: scene, in: cg, palette: palette, fillBackground: false)
                cg.restoreGState()
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityLabel("Mermaid \(diagram.kind.rawValue)")
    }
}

// MARK: - Mermaid PNG Copy & Asynchronous Export Helpers (Strict E30: Never runModal)

@MainActor
enum ChatMermaidActions {
    static func copyPNG(
        diagram: MermaidDiagram,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast
    ) -> Bool {
        let scene = diagram.layout(measurer: .coreText)
        guard let rendered = MermaidCGRenderer.renderImage(scene: scene, scheme: scheme, contrast: contrast, scale: 2.0),
              let pngData = try? ScreenshotImageEncoder.encode(rendered.cgImage, format: .png, dpi: 144) else {
            return false
        }
        let item = NSPasteboardItem()
        guard item.setData(pngData, forType: .png) else { return false }
        let board = NSPasteboard.general
        board.clearContents()
        return board.writeObjects([item])
    }

    static func zoomInPreview(
        diagram: MermaidDiagram,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast
    ) {
        let scene = diagram.layout(measurer: .coreText)
        guard let rendered = MermaidCGRenderer.renderImage(scene: scene, scheme: scheme, contrast: contrast, scale: 2.0) else {
            return
        }
        let title = scene.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Mermaid · \(diagram.kind.rawValue)"
        ContentPreviewWindow.shared.show(image: rendered.image, label: title)
    }

    static func exportPNG(
        diagram: MermaidDiagram,
        scheme: ColorScheme,
        contrast: ColorSchemeContrast
    ) {
        let scene = diagram.layout(measurer: .coreText)
        guard let rendered = MermaidCGRenderer.renderImage(scene: scene, scheme: scheme, contrast: contrast, scale: 2.0),
              let pngData = try? ScreenshotImageEncoder.encode(rendered.cgImage, format: .png, dpi: 144) else {
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "mermaid-\(diagram.kind.rawValue).png"
        panel.canCreateDirectories = true
        let completion: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url else { return }
            try? pngData.write(to: destination, options: .atomic)
        }
        if let keyWindow = NSApp.keyWindow {
            panel.beginSheetModal(for: keyWindow, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }
}
