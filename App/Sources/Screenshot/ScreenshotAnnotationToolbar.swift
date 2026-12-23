import AppKit
import ScreenshotCore
import SwiftUI
import Theme

extension ScreenshotAnnotationTool {
    private var presentation: (symbol: String, title: String, shortcut: String) {
        switch self {
        case .select: ("cursor_3", L10n.text("选择标注"), "V")
        case .rectangle: ("rectangle", L10n.text("矩形"), "R")
        case .roundedRectangle: ("square", L10n.text("圆角矩形"), "U")
        case .ellipse: ("round", L10n.text("椭圆"), "O")
        case .line: ("line", L10n.text("直线"), "L")
        case .arrow: ("arrow.up.right", L10n.text("箭头"), "A")
        case .pen: ("pencil", L10n.text("画笔"), "P")
        case .highlighter: ("paintbrush", L10n.text("荧光笔"), "H")
        case .text: ("text-2", L10n.text("文本"), "T")
        case .stepNumber: ("hashtag", L10n.text("步骤序号"), "N")
        case .mosaic: ("square.grid.3x3", L10n.text("马赛克"), "M")
        case .spotlight: ("sun.max", L10n.text("聚光灯"), "S")
        case .magnifier: ("plus.magnifyingglass", L10n.text("放大镜"), "G")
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

private extension ScreenshotAnnotationStyle.Arrow {
    var presentation: (symbol: String, title: String) {
        switch self {
        case .solid: ("arrow.right", L10n.text("实心箭头"))
        case .hollow: ("shift", L10n.text("空心箭头"))
        case .curve: ("share_forward", L10n.text("曲线箭头"))
        case .elbow: ("return", L10n.text("折线箭头"))
        case .callout: ("bubble.left", L10n.text("文字引导线"))
        }
    }
}

struct ScreenshotAnnotationInspector: View {
    let session: ScreenshotAnnotationSession
    @State private var hoveredColor: ScreenshotAnnotationColor?
    @State private var hoveredValue: String?
    private var tool: ScreenshotAnnotationTool { session.editingTool }
    private var style: ScreenshotAnnotationStyle { session.style }

    var body: some View {
        HStack(spacing: 3) {
            if session.showsInspector {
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
                                .contentShape(Circle())
                        }
                        .buttonStyle(.pressless)
                        .onHover { over in hoveredColor = over ? color : nil }
                        .screenshotTooltip(color.title)
                    }
                    ToolbarDivider()
                }
                if tool == .mosaic {
                    ToolbarIconButton(symbol: "square.grid.3x3", tooltip: L10n.text("马赛克"), emphasized: style.privacy == .pixelate) {
                        session.modify { $0.privacy = .pixelate }
                    }
                    ToolbarIconButton(symbol: "eye.slash", tooltip: L10n.text("高斯模糊"), emphasized: style.privacy == .blur) {
                        session.modify { $0.privacy = .blur }
                    }
                    ToolbarDivider()
                    ToolbarIconButton(symbol: "rectangle", tooltip: L10n.text("框选"), emphasized: !style.brush) {
                        session.modify { $0.brush = false }
                    }
                    ToolbarIconButton(symbol: "paintbrush", tooltip: L10n.text("笔刷"), emphasized: style.brush) {
                        session.modify { $0.brush = true }
                    }
                    valueButtons([6, 12, 20, 32], key: \.strength, title: L10n.text("强度"))
                }
                if tool != .text && tool != .stepNumber && (tool != .mosaic || style.brush) {
                    valueButtons([1, 3, 5, 8], key: \.lineWidth, title: L10n.text("粗细"))
                }
                if tool == .rectangle || tool == .roundedRectangle || tool == .ellipse {
                    ToolbarIconButton(symbol: "stop.fill", tooltip: L10n.text("填充"), emphasized: style.filled) {
                        session.modify { $0.filled.toggle() }
                    }
                }
                if tool == .arrow {
                    ToolbarDivider()
                    ForEach(ScreenshotAnnotationStyle.Arrow.allCases, id: \.self) { arrow in
                        ToolbarIconButton(symbol: arrow.presentation.symbol, tooltip: arrow.presentation.title,
                                          emphasized: arrow == style.arrow) {
                            session.modify { $0.arrow = arrow }
                        }
                    }
                }
                if tool == .text || tool == .stepNumber || (tool == .arrow && style.arrow == .callout) {
                    valueButtons([14, 20, 28, 40], key: \.fontSize, title: L10n.text("字号"))
                    if tool != .stepNumber {
                        ToolbarIconButton(symbol: "rectangle.inset.filled", tooltip: L10n.text("文字背景"), emphasized: style.textBackground) {
                            session.modify { $0.textBackground.toggle() }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .actionArrowCursor()
        .onHover { if $0 { NSCursor.arrow.set() } }
    }

    private func valueButtons(_ values: [CGFloat], key: WritableKeyPath<ScreenshotAnnotationStyle, CGFloat>,
                              title: String) -> some View {
        HStack(spacing: 1) {
            ForEach(values, id: \.self) { value in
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
                    .background(Circle().fill(ThemeColor.kInteractionHover).opacity(style[keyPath: key] == value ? 1 : (hoveredValue == tooltip ? 0.55 : 0)))
                    .contentShape(Circle())
                }
                .buttonStyle(.pressless)
                .onHover { over in hoveredValue = over ? tooltip : nil }
                .screenshotTooltip(tooltip)
            }
        }
    }
}

struct ScreenshotAnnotationToolbar: View {
    let session: ScreenshotAnnotationSession
    var isEditor = false
    let onOCR: () -> Void
    let onPin: () -> Void
    let onAskAI: () -> Void
    let onSave: () -> Void
    let onCancel: () -> Void
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ScreenshotAnnotationTool.allCases, id: \.self) { tool in
                ToolbarIconButton(symbol: tool.symbol, tooltip: tool.title, shortcut: tool.shortcut, emphasized: session.tool == tool) {
                    session.activate(tool)
                }
            }
            ToolbarDivider()
            ToolbarIconButton(symbol: "corner-up-left", tooltip: L10n.text("撤销"), shortcut: "⌘Z", action: session.undo)
                .disabled(!session.document.canUndo)
                .opacity(session.document.canUndo ? 1 : 0.4)
            ToolbarIconButton(symbol: "corner-up-right", tooltip: L10n.text("重做"), shortcut: "⇧⌘Z", action: session.redo)
                .disabled(!session.document.canRedo)
                .opacity(session.document.canRedo ? 1 : 0.4)

            ToolbarDivider()
            ToolbarIconButton(symbol: "text.cursor", tooltip: L10n.text("提取文字"), action: onOCR)
            ToolbarIconButton(symbol: "pin", tooltip: L10n.text("贴图置顶"), action: onPin)
            ToolbarIconButton(symbol: "sparkles", tooltip: L10n.text("问 Asky"), action: onAskAI)

            ToolbarDivider()

            ToolbarIconButton(symbol: "arrow.down.to.line", tooltip: L10n.text("保存到文件夹"), shortcut: "⌘S", action: onSave)
            ToolbarIconButton(symbol: "xmark", tooltip: L10n.text("取消"), shortcut: "Esc", action: onCancel)
            ToolbarIconButton(symbol: isEditor ? "copy" : "checkmark",
                              tooltip: isEditor ? L10n.text("复制") : L10n.text("完成并复制"),
                              shortcut: isEditor ? "⌘C" : "↵", emphasized: true, action: onCopy)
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

private struct ToolbarIconButton: View {
    let symbol: String
    var iconSize: CGFloat = 18
    let tooltip: String
    var shortcut: String? = nil
    var emphasized = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(mingCute: symbol, size: iconSize)
                .foregroundStyle(emphasized ? AnyShapeStyle(SolidWindowPalette.actionForeground(scheme)) : AnyShapeStyle(ThemeColor.kText))
                .frame(minWidth: 28, idealWidth: 32, maxWidth: 32, minHeight: 32, maxHeight: 32)
                .background(
                    Capsule()
                        .fill(backgroundStyle)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.pressless)
        .onHover { hovered = $0 }
        .screenshotTooltip(tooltip, shortcut: shortcut)
    }

    private var backgroundStyle: AnyShapeStyle {
        if emphasized {
            let fill = SolidWindowPalette.actionFill(scheme)
            return AnyShapeStyle(hovered ? fill.opacity(0.90) : fill)
        }
        return hovered ? AnyShapeStyle(ThemeColor.kInteractionHover) : AnyShapeStyle(Color.clear)
    }
}
