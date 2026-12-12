import AppKit
import SwiftUI
import Contracts

@MainActor @Observable
private final class PanelState {
    var showing = false
    var mounted = false
}

@main @MainActor
enum ComposerModelRegression {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try AppModel(root: root)
        let model = AgentModel(app: app)
        let profiles = ModelProviderPreset.all.flatMap { preset in
            preset.models.map { name in
                ModelProfile(provider: preset.id, configuration: ModelConfiguration(
                    baseURL: URL(string: preset.baseURL)!, modelName: name, credentialRef: "test"))
            }
        }
        let glm = profiles.first { $0.provider == "glm" }!
        let fixed = profiles.first { $0.provider == "openai" }!
        let deepSeek = profiles.filter { $0.provider == "deepseek" }
        let choices = [glm] + deepSeek + [fixed]
        app.modelProfileCatalog = ModelProfileCatalog(profiles: choices, activeID: glm.id)
        let icons = ModelProviderPreset.all.map(\.id) + LocalAIProvider.allCases.map(\.rawValue)
        for name in icons {
            precondition(NSImage(named: "ModelProvider-" + name)?.isTemplate == true, name)
        }
        precondition(deepSeek.count >= 2 && deepSeek[0].providerIcon === deepSeek[1].providerIcon)
        precondition(deepSeek[0].providerIcon === NSImage(named: "ModelProvider-deepseek"))
        for provider in LocalAIProvider.allCases {
            var local = glm
            local.configuration.localProvider = provider
            precondition(local.providerIcon === NSImage(named: "ModelProvider-" + provider.rawValue))
        }
        precondition(model.reasoningEffort == .low)
        let control = NSHostingView(rootView: ReasoningEffortPicker(model: model, showing: .constant(false)))
        let size = control.fittingSize
        precondition(size.width < 100 && size.height == 28, "Compact picker grew to \(size)")

        // Exercise the real menus in a window that is never ordered on screen.
        let state = PanelState()
        @Bindable var panel = state
        let content = ReasoningEffortPicker(model: model, showing: $panel.showing)
            .padding(24)
            .frame(width: 524, height: 430, alignment: .bottomTrailing)
            .modifier(ReasoningEffortMenuPresentation(model: model, showing: $panel.showing, isOverlayMounted: $panel.mounted))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 524, height: 430),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: content)
        window.contentView = host
        func wait() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            precondition(!window.isVisible)
        }
        func anchor(_ view: NSView) -> SettingsChoiceAnchorView? {
            if let choice = view as? SettingsChoiceAnchorView { return choice }
            return view.subviews.lazy.compactMap { anchor($0) }.first
        }
        try await wait()
        precondition(anchor(host) == nil)
        state.showing = true
        try await wait()
        precondition(state.mounted)
        let presenter = SettingsChoicePresenter.shared
        guard let button = anchor(host) else { fatalError("Missing expanded model header") }
        button.openMenu()
        try await wait()
        guard let menu = presenter.activeOverlay?.model else { fatalError("Missing nested menu") }
        precondition(menu.selectedIndex == 0 && menu.searchable && menu.options.allSatisfy { $0.image != nil })
        menu.searchQuery = "deepseek"
        precondition(menu.filteredOptions.map(\.title) == deepSeek.map(\.menuTitle))
        menu.onRequestClose()
        try await wait()
        precondition(state.mounted && state.showing && presenter.activeOverlay == nil)

        button.openMenu()
        try await wait()
        presenter.activeOverlay!.model.onSelect(1)
        try await wait()
        precondition(model.modelCatalog.activeID == deepSeek[0].id && model.reasoningEffort == .off && state.mounted)
        model.reasoningEffort = .high
        try await wait()
        anchor(host)!.openMenu()
        try await wait()
        presenter.activeOverlay!.model.onSelect(choices.count - 1)
        try await wait()
        precondition(!state.mounted && !state.showing && model.reasoningEffort == nil)
        anchor(host)!.openMenu()
        try await wait()
        presenter.activeOverlay!.model.onSelect(1)
        try await wait()
        precondition(model.reasoningEffort == .high && !state.mounted && presenter.activeOverlay == nil)
        app.activeConversationIDs.insert("busy")
        await model.switchModel(to: fixed.id)
        precondition(model.modelCatalog.activeID == deepSeek[0].id)
        print("Offscreen composer model checks passed, compact size \(size)")
    }
}
