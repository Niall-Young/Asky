import AppKit
import ScreenshotCore
import SwiftUI
import Theme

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
        case .magnifier: ("image-upscale", L10n.text("放大镜"), "G")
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
    @State private var hoveredColor: ScreenshotAnnotationColor?
    @State private var hoveredValue: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var style: ScreenshotAnnotationStyle { session.style }

    var body: some View {
        HStack(spacing: 3) {
            if let tool = session.editingTool, session.showsInspector {
                if tool != .mosaic {
                    ForEach(ScreenshotAnnotationColor.allCases, id: \.self) { color in
                        Button {
                            session.modify { $0.color = color }
                        } label: {
                            Circle()
                                .fill(Color(cgColor: color.cgColor))
                                .overlay(Circle().stroke(ThemeColor.kBorder, lineWidth: 1))
                                .frame(width: 16, height: 16)
                                .frame(width: 21, height: 21)
                                .overlay(Circle().stroke(ThemeColor.kText, lineWidth: 1.5).opacity(style.color == color ? 1 : (hoveredColor == color ? 0.45 : 0)))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredColor == color)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.pressScale)
                        .onHover { over in hoveredColor = over ? color : nil }
                        .screenshotTooltip(color.title)
                    }
                    ToolbarDivider()
                }
                if tool == .mosaic {
                    ScreenshotToolbarIconButton(symbol: "mosaic", tooltip: L10n.text("马赛克"), selected: style.privacy == .pixelate) {
                        session.modify { $0.privacy = .pixelate }
                    }
                    ScreenshotToolbarIconButton(symbol: "eye.slash", tooltip: L10n.text("高斯模糊"), selected: style.privacy == .blur) {
                        session.modify { $0.privacy = .blur }
                    }
                    ToolbarDivider()
                    ScreenshotToolbarIconButton(symbol: "rectangle", tooltip: L10n.text("框选"), selected: !style.brush) {
                        session.modify { $0.brush = false }
                    }
                    ScreenshotToolbarIconButton(symbol: "paintbrush", tooltip: L10n.text("笔刷"), selected: style.brush) {
                        session.modify { $0.brush = true }
                    }
                    valueButtons([6, 12, 20, 32], key: \.strength, title: L10n.text("强度"))
                }
                if tool != .text && tool != .stepNumber && (tool != .mosaic || style.brush) {
                    valueButtons([1, 3, 5, 8], key: \.lineWidth, title: L10n.text("粗细"))
                }
                if tool == .rectangle || tool == .roundedRectangle || tool == .ellipse {
                    ScreenshotToolbarIconButton(symbol: "stop.fill", tooltip: L10n.text("填充"), selected: style.filled) {
                        session.modify { $0.filled.toggle() }
                    }
                }
                if tool == .roundedRectangle {
                    ToolbarDivider()
                    valueButtons([0, 8, 14, 24, 36], key: \.cornerRadius, title: L10n.text("圆角"))
                }
                if tool == .text || tool == .stepNumber {
                    valueButtons([14, 20, 28, 40], key: \.fontSize, title: L10n.text("字号"))
                    if tool != .stepNumber {
                        ScreenshotToolbarIconButton(symbol: "rectangle.inset.filled", tooltip: L10n.text("文字背景"), selected: style.textBackground) {
                            session.modify { $0.textBackground.toggle() }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 9)
        // Keep the panel and its glass background stable for both 26 pt and 32 pt controls.
        .frame(height: 42)
        .actionArrowCursor()
        .onHover { if $0 { NSCursor.arrow.set() } }
    }

    private func valueButtons(_ values: [CGFloat], key: WritableKeyPath<ScreenshotAnnotationStyle, CGFloat>,
                              title: String) -> some View {
        HStack(spacing: 1) {
            ForEach(values, id: \.self) { value in
                let selected = style[keyPath: key] == value
                let tooltip = "\(title) \(Int(value))"
                Button {
                    session.modify { $0[keyPath: key] = value }
                } label: {
                    Group {
                        if key == \ScreenshotAnnotationStyle.lineWidth {
                            Circle().fill(ThemeColor.kText).frame(width: value + 1, height: value + 1)
                        } else {
                            Text(verbatim: String(Int(value)))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ThemeColor.kText)
                        }
                    }
                    .frame(width: 26, height: 26)
                    .background {
                        Circle()
                            .fill(selected ? ThemeColor.kBackgroundTagSelected : ThemeColor.kInteractionHover)
                            .opacity(selected || hoveredValue == tooltip ? 1 : 0)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hoveredValue == tooltip)
                    .contentShape(Circle())
                }
                .buttonStyle(.pressScale)
                .onHover { over in hoveredValue = over ? tooltip : nil }
                .accessibilityLabel(Text(verbatim: tooltip))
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
        HStack(spacing: 2) {
            ForEach(ScreenshotAnnotationTool.allCases, id: \.self) { tool in
                ScreenshotToolbarIconButton(symbol: tool.symbol, tooltip: tool.title, shortcut: tool.shortcut, selected: !isOCRActive && session.tool == tool) {
                    if isOCRActive { (onExitOCRForAnnotation ?? onOCR)() }
                    if session.tool != tool || !isOCRActive { session.activate(tool) }
                }
            }
            ToolbarDivider()
            ScreenshotToolbarIconButton(symbol: "corner-up-left", tooltip: L10n.text("撤销"), shortcut: "⌘Z", action: {
                if isOCRActive { (onExitOCRForAnnotation ?? onOCR)() }
                session.undo()
            })
                .disabled(!session.document.canUndo)
                .opacity(session.document.canUndo ? 1 : 0.4)
            ScreenshotToolbarIconButton(symbol: "corner-up-right", tooltip: L10n.text("重做"), shortcut: "⇧⌘Z", action: {
                if isOCRActive { (onExitOCRForAnnotation ?? onOCR)() }
                session.redo()
            })
                .disabled(!session.document.canRedo)
                .opacity(session.document.canRedo ? 1 : 0.4)

            ToolbarDivider()
            if let onScroll {
                ScreenshotToolbarIconButton(symbol: "scroll-capture", tooltip: L10n.text("滚动截长图"), action: onScroll)
            }
            if let onBeautify {
                ScreenshotToolbarIconButton(symbol: "magic-3", tooltip: L10n.text("美化"), selected: isBeautifyActive, action: onBeautify)
            }
            ScreenshotToolbarIconButton(symbol: LauncherFunctionIcon.Kind.screenshotOCR.symbol, tooltip: L10n.text("提取文字"), selected: isOCRActive, action: onOCR)
            ScreenshotToolbarIconButton(symbol: "pin", tooltip: L10n.text("贴图置顶"), shortcut: "P", action: onPin)
            ScreenshotToolbarIconButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)

            ToolbarDivider()

            ScreenshotToolbarIconButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存到文件夹"), shortcut: "⌘S", action: onSave)
            ScreenshotToolbarIconButton(symbol: "xmark", tooltip: L10n.text("取消"), shortcut: "Esc", action: onCancel)
            ScreenshotToolbarIconButton(symbol: "checkmark", tooltip: L10n.text("完成并复制"), shortcut: isOCRActive ? nil : "↵", isPrimary: true, action: onCopy)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .actionArrowCursor()
        .onHover { hovering in
            if hovering {
                NSCursor.arrow.set()
            }
        }
    }
}

private struct ToolbarDivider: View {
    var body: some View {
        Rectangle()
            .fill(ThemeColor.kBorder)
            .frame(width: 1, height: 20)
            .padding(.horizontal, 4)
    }
}

struct ScreenshotToolbarIconButton: View {
    let symbol: String
    var iconSize: CGFloat = 18
    let tooltip: String
    var shortcut: String? = nil
    var selected = false
    var isPrimary = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var showHover: Bool { hovered && enabled }

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: iconSize)
                .foregroundStyle(isPrimary ? AnyShapeStyle(SolidWindowPalette.actionForeground(scheme)) : AnyShapeStyle(ThemeColor.kText))
                .frame(minWidth: 28, idealWidth: 32, maxWidth: 32, minHeight: 32, maxHeight: 32)
                .background(
                    Capsule()
                        .fill(backgroundStyle)
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: showHover)
                .contentShape(Capsule())
        }
        .buttonStyle(.pressScale)
        .onHover { hovered = $0 }
        .accessibilityLabel(Text(verbatim: tooltip))
        .screenshotTooltip(tooltip, shortcut: shortcut)
    }

    private var backgroundStyle: AnyShapeStyle {
        if isPrimary {
            let fill = SolidWindowPalette.actionFill(scheme)
            return AnyShapeStyle(showHover ? fill.opacity(0.90) : fill)
        }
        if selected { return AnyShapeStyle(ThemeColor.kBackgroundTagSelected) }
        return showHover ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear)
    }
}
