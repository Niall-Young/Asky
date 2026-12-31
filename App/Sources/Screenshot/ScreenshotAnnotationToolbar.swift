import AppKit
import ScreenshotCore
import SwiftUI

/// Both SurfacePanel and the in-editor glass must use the same inset and curve.
struct ScreenshotBarMetrics {
    let radius: CGFloat
    let inset: CGFloat
    let button: CGFloat
    let icon: CGFloat
    var height: CGFloat { button + 2 * inset }
    var buttonRadius: CGFloat { DSRadius.concentric(outer: radius, inset: inset) }
    var shape: RoundedRectangle { DSRadius.shape(radius) }
    var buttonShape: RoundedRectangle { DSRadius.shape(buttonRadius) }

    static let toolbar = Self(radius: DSRadius.xl, inset: DSSpacing.accessoryGap, button: DSSizing.headerButton, icon: 18)
    static let inspector = Self(radius: DSRadius.xl, inset: DSSpacing.accessoryGap, button: DSSizing.iconButtonSize, icon: DSSizing.glyph)
    static let hoverBar = Self(radius: DSRadius.xl, inset: DSSpacing.xs, button: DSSizing.segmentHeight, icon: DSSizing.cellIconSize)
}

extension ScreenshotAnnotationTool {
    private var presentation: (symbol: String, title: String, shortcut: String) {
        switch self {
        case .rectangle: ("rectangle", L10n.text("矩形"), "R")
        case .roundedRectangle: ("square", L10n.text("圆角矩形"), "U")
        case .ellipse: ("round", L10n.text("椭圆"), "O")
        case .line: ("line", L10n.text("直线"), "L")
        case .arrow: ("arrow.up.right", L10n.text("箭头"), "A")
        case .pen: ("screenshot-pencil", L10n.text("画笔"), "B")
        case .highlighter: ("mark-pen", L10n.text("荧光笔"), "H")
        case .text: ("text-2", L10n.text("文本"), "T")
        case .stepNumber: ("numbers-09-sort-ascending", L10n.text("步骤序号"), "N")
        case .mosaic: ("mosaic", L10n.text("马赛克"), "M")
        case .spotlight: ("focus", L10n.text("聚光灯"), "S")
        case .magnifier: ("search-3", L10n.text("放大镜"), "G")
        }
    }

    var shortcut: String { presentation.shortcut }
    var symbol: String { presentation.symbol }
    var title: String { presentation.title }
}

private extension ScreenshotAnnotationColor {
    var title: String {
        switch self {
        case .red: L10n.text("红色")
        case .orange: L10n.text("橙色")
        case .yellow: L10n.text("黄色")
        case .green: L10n.text("绿色")
        case .blue: L10n.text("蓝色")
        case .violet: L10n.text("紫色")
        case .white: L10n.text("白色")
        case .black: L10n.text("黑色")
        }
    }
}

struct ScreenshotAnnotationInspector: View {
    let session: ScreenshotAnnotationSession
    private let metrics = ScreenshotBarMetrics.inspector
    @State private var hoveredColor: ScreenshotAnnotationColor?
    @State private var hoveredValue: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var style: ScreenshotAnnotationStyle { session.style }

    var body: some View {
        HStack(spacing: DSSpacing.xxs) {
            if let tool = session.editingTool, session.showsInspector {
                if tool != .mosaic {
                    ForEach(ScreenshotAnnotationColor.allCases, id: \.self) { color in
                        Button {
                            session.modify { $0.color = color }
                        } label: {
                            DSRadius.shape(DSRadius.concentric(outer: metrics.buttonRadius, inset: DSSpacing.xxs))
                                .fill(Color(cgColor: color.cgColor))
                                .overlay {
                                    DSRadius.shape(DSRadius.xs)
                                        .strokeBorder(DSColor.Border.default, lineWidth: DSBorderWidth.hairline)
                                }
                                .padding(DSSpacing.xxs)
                                .frame(width: metrics.button, height: metrics.button)
                                .overlay {
                                    metrics.buttonShape.strokeBorder(
                                        style.color == color ? DSColor.Icon.primary :
                                            hoveredColor == color ? DSColor.Border.strong : DSColor.Border.none,
                                        lineWidth: DSBorderWidth.focus)
                                }
                                .animation(reduceMotion ? nil : DSSizing.feedback, value: hoveredColor == color)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.pressScale)
                        .onHover { over in hoveredColor = over ? color : nil }
                        .accessibilityLabel(color.title)
                        .accessibilityAddTraits(style.color == color ? .isSelected : [])
                        .screenshotTooltip(color.title)
                    }
                    ScreenshotToolbarDivider()
                }
                if tool == .mosaic {
                    ScreenshotToolbarIconButton(metrics: metrics, symbol: "mosaic", tooltip: L10n.text("马赛克"), selected: style.privacy == .pixelate) {
                        session.modify { $0.privacy = .pixelate }
                    }
                    ScreenshotToolbarIconButton(metrics: metrics, symbol: "eye.slash", tooltip: L10n.text("高斯模糊"), selected: style.privacy == .blur) {
                        session.modify { $0.privacy = .blur }
                    }
                    ScreenshotToolbarDivider()
                    ScreenshotToolbarIconButton(metrics: metrics, symbol: "rectangle", tooltip: L10n.text("框选"), selected: !style.brush) {
                        session.modify { $0.brush = false }
                    }
                    ScreenshotToolbarIconButton(metrics: metrics, symbol: "paintbrush", tooltip: L10n.text("笔刷"), selected: style.brush) {
                        session.modify { $0.brush = true }
                    }
                    valueButtons([6, 12, 20, 32], key: \.strength, title: L10n.text("强度"))
                }
                if tool != .text && tool != .stepNumber && (tool != .mosaic || style.brush) {
                    valueButtons([1, 3, 5, 8], key: \.lineWidth, title: L10n.text("粗细"))
                }
                if tool == .rectangle || tool == .roundedRectangle || tool == .ellipse {
                    ScreenshotToolbarIconButton(metrics: metrics, symbol: "stop.fill", tooltip: L10n.text("填充"), selected: style.filled) {
                        session.modify { $0.filled.toggle() }
                    }
                }
                if tool == .roundedRectangle {
                    ScreenshotToolbarDivider()
                    valueButtons([0, 8, 14, 24, 36], key: \.cornerRadius, title: L10n.text("圆角"))
                }
                if tool == .text || tool == .stepNumber {
                    valueButtons([14, 20, 28, 40], key: \.fontSize, title: L10n.text("字号"))
                    if tool != .stepNumber {
                        ScreenshotToolbarIconButton(metrics: metrics, symbol: "rectangle.inset.filled", tooltip: L10n.text("文字背景"), selected: style.textBackground) {
                            session.modify { $0.textBackground.toggle() }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .frame(height: metrics.button)
        .padding(metrics.inset)
        .actionArrowCursor()
        .onHover { if $0 { NSCursor.arrow.set() } }
    }

    private func valueButtons(_ values: [CGFloat], key: WritableKeyPath<ScreenshotAnnotationStyle, CGFloat>,
                              title: String) -> some View {
        HStack(spacing: DSSpacing.xxs) {
            ForEach(values, id: \.self) { value in
                let selected = style[keyPath: key] == value
                let tooltip = "\(title) \(Int(value))"
                Button {
                    session.modify { $0[keyPath: key] = value }
                } label: {
                    Group {
                        if key == \ScreenshotAnnotationStyle.lineWidth {
                            Circle().fill(DSColor.Icon.primary).frame(width: value + 1, height: value + 1)
                        } else {
                            DSLabel(String(Int(value))).dsTextStyle(.caption).monospacedDigit()
                        }
                    }
                    .frame(width: metrics.button, height: metrics.button)
                    .background(selected ? DSColor.Surface.pickerSelection :
                                    hoveredValue == tooltip ? DSColor.Interaction.hover : .clear,
                                in: metrics.buttonShape)
                    .animation(reduceMotion ? nil : DSSizing.feedback, value: hoveredValue == tooltip)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressScale)
                .onHover { over in hoveredValue = over ? tooltip : nil }
                .accessibilityLabel(Text(verbatim: tooltip))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .screenshotTooltip(tooltip)
            }
        }
    }
}

struct ScreenshotAnnotationToolbar: View {
    let session: ScreenshotAnnotationSession
    var isBeautifyActive = false
    var isOCRActive = false
    var onScroll: (() -> Void)? = nil
    var onBeautify: (() -> Void)? = nil
    let onOCR: () -> Void
    var onExitOCRForAnnotation: (() -> Void)? = nil
    let onPin: () -> Void
    let onAskAI: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: DSSpacing.xxs) {
            ForEach(ScreenshotAnnotationTool.allCases, id: \.self) { tool in
                ScreenshotToolbarIconButton(symbol: tool.symbol, tooltip: tool.title, shortcut: tool.shortcut, selected: !isOCRActive && session.tool == tool) {
                    if isOCRActive { (onExitOCRForAnnotation ?? onOCR)() }
                    if session.tool != tool || !isOCRActive { session.activate(tool) }
                }
            }
            ScreenshotToolbarDivider()
            ScreenshotToolbarIconButton(symbol: "corner-up-left", tooltip: L10n.text("撤销"), shortcut: "⌘Z", action: {
                if isOCRActive { (onExitOCRForAnnotation ?? onOCR)() }
                session.undo()
            })
                .disabled(!session.document.canUndo)
            ScreenshotToolbarIconButton(symbol: "corner-up-right", tooltip: L10n.text("重做"), shortcut: "⇧⌘Z", action: {
                if isOCRActive { (onExitOCRForAnnotation ?? onOCR)() }
                session.redo()
            })
                .disabled(!session.document.canRedo)

            ScreenshotToolbarDivider()
            if let onBeautify {
                ScreenshotToolbarIconButton(symbol: "magic-3", tooltip: L10n.text("美化"), selected: isBeautifyActive, action: onBeautify)
            }
            ScreenshotToolbarIconButton(symbol: LauncherFunctionIcon.Kind.screenshotOCR.symbol, tooltip: L10n.text("提取文字"), selected: isOCRActive, action: onOCR)
            ScreenshotToolbarIconButton(symbol: "pin", tooltip: L10n.text("贴图置顶"), shortcut: "P", action: onPin)
            if let onScroll {
                ScreenshotToolbarIconButton(symbol: ScreenshotScrollState.symbol, tooltip: L10n.text("滚动截长图"), action: onScroll)
            }
            ScreenshotToolbarIconButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)

            ScreenshotToolbarDivider()

            ScreenshotToolbarIconButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存到文件夹"), shortcut: "⌘S", action: onSave)
            ScreenshotToolbarIconButton(symbol: "xmark", tooltip: L10n.text("取消"), shortcut: "Esc", action: onCancel)
            ScreenshotToolbarIconButton(symbol: "checkmark", tooltip: L10n.text("完成并复制"), shortcut: isOCRActive ? nil : "↵", isPrimary: true, action: onCopy)
        }
        .padding(ScreenshotBarMetrics.toolbar.inset)
        .actionArrowCursor()
        .onHover { hovering in
            if hovering {
                NSCursor.arrow.set()
            }
        }
    }
}

struct ScreenshotToolbarDivider: View {
    var body: some View {
        Rectangle()
            .fill(DSColor.Border.default)
            .frame(width: DSBorderWidth.regular, height: DSSizing.cellIconSize)
            .padding(.horizontal, DSSpacing.xs)
    }
}

struct ScreenshotToolbarIconButton: View {
    var metrics: ScreenshotBarMetrics = .toolbar
    let symbol: String
    let tooltip: String
    var shortcut: String? = nil
    var selected = false
    var isPrimary = false
    let action: () -> Void

    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var fill: Color {
        if isPrimary { return hovered ? DSColor.Icon.primary : DSColor.Text.primary }
        if selected { return hovered ? DSColor.Interaction.actionHover : DSColor.Surface.pickerSelection }
        return hovered && enabled ? DSColor.Interaction.hover : .clear
    }

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: metrics.icon)
                .foregroundStyle(!enabled ? DSColor.Icon.disabled : isPrimary ? DSColor.Text.inverse : DSColor.Icon.primary)
                .frame(width: metrics.button, height: metrics.button)
                .background(fill, in: metrics.buttonShape)
                .animation(reduceMotion ? nil : DSSizing.feedback, value: hovered)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(verbatim: tooltip))
        .dsActionProbe(tooltip, action: action)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .screenshotTooltip(tooltip, shortcut: shortcut)
    }
}
