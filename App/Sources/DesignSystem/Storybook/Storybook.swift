#if DEBUG
import SwiftUI
import Contracts

@MainActor
final class StorybookWindow: NSObject, NSWindowDelegate {
    static let shared = StorybookWindow()
    static let key = "debug.storybookWindowOpen"
    private(set) var window: NSWindow?
    var onWillOpen: (() -> Void)?
    var onOpenChange: ((Bool) -> Void)?

    private static let address = "asky://design-system"
    static let url = URL(string: address)
    static let launcherResult = SearchResult(source: .keyword,
        target: TargetRef(kind: "debug-storybook", identifier: "design-system"),
        title: "Design System", subtitle: "设计系统画廊  ⌃⌥⌘D", actions: [.open])

    static func handles(_ url: URL) -> Bool {
        [address, address + "/"].contains(url.absoluteString.lowercased())
    }

    static func matches(_ query: String) -> Bool {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key.count >= 2 && ["design system", "storybook", "设计系统画廊", "tokens"].contains {
            $0.contains(key)
        }
    }

    static func menuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Design System", action: #selector(openGallery), keyEquivalent: "d")
        item.keyEquivalentModifierMask = [.control, .option, .command]
        item.target = shared
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .hidden }
        return item
    }

    /// A background relaunch can prewarm the gallery, but only a user request may order it.
    func restore() {
        if UserDefaults.standard.bool(forKey: Self.key) || ProcessInfo.processInfo.environment["ASKY_OPEN_STORYBOOK"] == "1" {
            _ = prepareWindow()
        }
    }

    @objc func openGallery() {
        onWillOpen?()
        guard WindowPresentation.prepareForPresentation() else { return }
        let panel = prepareWindow()
        onOpenChange?(true)
        UserDefaults.standard.set(true, forKey: Self.key)
        // Settings' presenter handles deminiaturization, activation and key focus.
        WindowPresentation.shared.show(panel)
        panel.orderFrontRegardless()
    }

    private func prepareWindow() -> NSWindow {
        if let window { return window }
        let panel = SettingsEditingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        panel.title = "Asky Design System"
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: DSStorybook())
        panel.contentMinSize = NSSize(width: 1050, height: 520)
        panel.center()
        panel.setFrameAutosaveName("AskyDebugStorybook")
        window = panel
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        onOpenChange?(false)
        UserDefaults.standard.set(false, forKey: Self.key)
        window = nil
    }
}

struct DSStorybook: View {
    enum Tab: String, CaseIterable { case tokens = "Tokens", settings = "Settings", launcher = "Launcher", ai = "AI", dialogs = "Dialogs" }
    enum SettingsPage: String, CaseIterable { case components = "Components", blocks = "Blocks & Templates" }
    enum Appearance: String, CaseIterable { case light = "Light", dark = "Dark", split = "Split" }
    @State var tab: Tab = .settings
    @State var settingsPage: SettingsPage = .components
    @State var appearance: Appearance = .split
    @State var glass = true
    @State var metrics = false
    var exporting = false
    @State var scene = DSLauncherScene.window
    var exportScenes: [DSLauncherScene] = []
    @State var launcher = DSLauncherSamples()

    var body: some View {
        VStack(spacing: DSSpacing.none) {
            HStack(spacing: DSSpacing.lg) {
                DSSegmentedControl(selection: $tab, options: Tab.allCases.map { ($0, $0.rawValue) })
                Spacer()
                DSSegmentedControl(selection: $appearance, options: Appearance.allCases.map { ($0, $0.rawValue) })
                inspector("Liquid Glass", $glass)
                inspector("Metrics", $metrics)
            }
            .padding(.horizontal, DSSpacing.xl).padding(.vertical, DSSpacing.md)
            .background(DSColor.Background.grouped)
            if tab == .settings {
                DSSegmentedControl(selection: $settingsPage, options: SettingsPage.allCases.map { ($0, $0.rawValue) })
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, DSSpacing.xl).padding(.vertical, DSSpacing.accessoryGap)
                    .background(DSColor.Background.grouped)
            } else if tab == .launcher && !exporting {
                DSSegmentedControl(selection: $scene, options: DSLauncherScene.allCases.map { ($0, $0.rawValue) })
                    .padding(.vertical, DSSpacing.md)
            }
            if tab == .ai {
                DSAIGallery(appearance: appearance, metrics: metrics)
            } else if tab == .dialogs {
                DSDialogGallery(appearance: appearance, exporting: exporting)
                    .environment(\.dsShowMetrics, metrics)
            } else if exporting {
                pages
            } else {
                AskyScrollView(fadesBottom: false) { pages }
                    .background(DSColor.Background.canvas)
                    .environment(\.colorScheme, appearance == .dark ? .dark : .light)
                    .id(tab).id(settingsPage).id(scene)
            }
        }
        .background(DSColor.Background.canvas)
        .environment(\.dsGlassOverride, glass)
    }

    private func inspector(_ label: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: DSSpacing.sm) {
            DSLabel(label).dsTextStyle(.control)
            DSSwitch(title: label, isOn: value)
        }
    }

    private var pages: some View {
        HStack(alignment: .top, spacing: DSSpacing.none) {
            if appearance != .dark { pane(.light) }
            if appearance != .light { pane(.dark) }
        }
        .environment(\.dsShowMetrics, metrics)
    }

    private func pane(_ scheme: ColorScheme) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.sectionGap) {
            HStack {
                DSLabel(tab == .settings ? settingsPage.rawValue : tab.rawValue).dsTextStyle(.heroTitle)
                Spacer()
                DSTag(title: scheme == .dark ? "Dark" : "Light")
            }
            switch tab {
            case .tokens: DSTokenGallery()
            case .settings:
                switch settingsPage {
                case .components: DSComponentGallery()
                case .blocks: DSBlockGallery(exporting: exporting)
                }
            case .launcher:
                let gallery = DSLauncherGallery(samples: launcher, scenes: exportScenes.isEmpty ? [scene] : exportScenes)
                    .frame(width: DSLauncherSizing.width)
                if exporting {
                    gallery
                } else {
                    ViewThatFits(in: .horizontal) {
                        gallery
                        AskyScrollView(.horizontal) { gallery }
                    }
                }
            case .ai, .dialogs: EmptyView()
            }
        }
        .frame(maxWidth: tab == .launcher ? DSLauncherSizing.width :
                tab == .settings && settingsPage == .blocks ? SettingsMetrics.windowWidth : DSSizing.readingWidth)
        .padding(DSSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DSColor.Background.canvas)
        .environment(\.colorScheme, scheme)
    }
}
#endif
