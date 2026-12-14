import AppKit
import SwiftUI
import Theme

struct AgentHeaderAvatar: View {
    @Binding var selection: AgentAvatarSelection
    @Binding var showingPicker: Bool

    var body: some View {
        AvatarPickerButton(selection: $selection, showingPicker: $showingPicker) {
            AgentAvatarBadge(selection: selection)
        }
        .accessibilityIdentifier("agent-header-avatar-trigger")
    }
}

struct AgentAvatarBadge: View {
    let selection: AgentAvatarSelection
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: -AgentLayout.avatarTagOverlap) {
            AgentAvatarPortrait(avatar: selection, size: AgentLayout.avatarDiameter)
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.28 : 0.08), radius: 8, y: 3)

            Text("Asky")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ThemeColor.kText.color(for: scheme))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: AgentLayout.avatarTagHeight)
                .nativeGlassBackground(in: Capsule(), interactive: true)
                .glassHoverFeedback(in: Capsule())
                .shadow(color: Color.black.opacity(scheme == .dark ? 0.30 : 0.10), radius: 6, y: 2)
                .zIndex(1)
        }
        .fixedSize()
    }
}

struct AgentAvatarSettingsPicker: View {
    @Binding var selection: AgentAvatarSelection
    @State private var showingPicker = false

    var body: some View {
        AvatarPickerButton(selection: $selection, showingPicker: $showingPicker) {
            HStack(spacing: 10) {
                AgentAvatarPortrait(avatar: selection, size: 42)
                Text(NSLocalizedString("切换虚拟形象", comment: ""))
                Image(mingCute: "chevron.right", size: 16)
            }
            .padding(.trailing, 12)
            .glassHoverFeedback(in: Capsule())
        }
    }
}

private struct AvatarPickerButton<Label: View>: View {
    @Binding var selection: AgentAvatarSelection
    @Binding var showingPicker: Bool
    @ViewBuilder var label: () -> Label
    @State private var presenter = AvatarPickerPresenter()

    var body: some View {
        Button { showingPicker = true } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .actionArrowCursor()
        .accessibilityLabel(String(format: NSLocalizedString("虚拟形象：%@", comment: ""), selection.title))
        .accessibilityHint(NSLocalizedString("点击切换虚拟形象", comment: ""))
        .help(NSLocalizedString("切换虚拟形象", comment: ""))
        .background(AvatarPickerAnchorReader(presenter: presenter).allowsHitTesting(false))
        .onChange(of: showingPicker) { _, shown in
            if shown {
                presenter.show(selection: $selection, showing: $showingPicker)
            } else {
                presenter.dismiss()
            }
        }
        .onDisappear { presenter.dismiss() }
    }
}

private struct AvatarPickerAnchorReader: NSViewRepresentable {
    let presenter: AvatarPickerPresenter
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { presenter.anchor = view }
}

private final class AvatarPickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The overlay has its own key window so the underlying composer never handles picker keystrokes.
@MainActor
private final class AvatarPickerPresenter: NSObject, NSWindowDelegate {
    weak var anchor: NSView?
    private var panel: AvatarPickerPanel?
    private var showing: Binding<Bool>?
    private var choosingFile = false

    func show(selection: Binding<AgentAvatarSelection>, showing: Binding<Bool>) {
        guard panel == nil else { return }
        guard let owner = anchor?.window, let screen = owner.screen else {
            showing.wrappedValue = false
            return
        }
        self.showing = showing
        let overlay = AvatarPickerPanel(contentRect: screen.frame, styleMask: [.borderless, .fullSizeContentView],
                                        backing: .buffered, defer: false)
        panel = overlay
        overlay.isReleasedWhenClosed = false
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.isMovable = false
        overlay.hidesOnDeactivate = true
        overlay.level = .statusBar
        overlay.appearance = owner.effectiveAppearance
        overlay.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        overlay.animationBehavior = .none
        overlay.delegate = self
        let host = NSHostingView(rootView: AgentAvatarPicker(
            draft: selection.wrappedValue,
            chooseFile: { [weak self, weak overlay] completion in
                guard let self, let overlay else { return }
                self.choosingFile = true
                let dialog = NSOpenPanel()
                dialog.allowedContentTypes = [.png]
                dialog.message = NSLocalizedString("透明背景 PNG，宽高各 128–2048 像素，最大 5 MB", comment: "")
                dialog.beginSheetModal(for: overlay) { [weak self] response in
                    self?.choosingFile = false
                    if response == .OK, let url = dialog.url { completion(url) }
                }
            },
            finish: { [weak self] result in
                guard let self, self.panel != nil else { return }
                if let result { selection.wrappedValue = result }
                self.dismiss()
            }
        ))
        host.sizingOptions = []
        overlay.contentView = host
        overlay.setFrame(screen.frame, display: false)
        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
            center.addObserver(self, selector: #selector(ownerDidChange(_:)), name: name, object: owner)
        }
        center.addObserver(self, selector: #selector(ownerDidChange(_:)), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        overlay.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel, !choosingFile, panel.attachedSheet == nil else { return }
        dismiss()
    }

    func windowWillClose(_ notification: Notification) { dismiss() }

    @objc private func ownerDidChange(_ notification: Notification) { dismiss() }

    func dismiss() {
        guard let overlay = panel else { return }
        panel = nil
        choosingFile = false
        NotificationCenter.default.removeObserver(self)
        overlay.delegate = nil
        if let sheet = overlay.attachedSheet { overlay.endSheet(sheet, returnCode: .cancel) }
        overlay.orderOut(nil)
        overlay.contentView = nil
        showing?.wrappedValue = false
        showing = nil
    }
}
