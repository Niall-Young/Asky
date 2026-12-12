import AgentHost
import Contracts
import NaturalLanguage
import SwiftUI
import Theme
import ToolService
import Translation

@MainActor @Observable
final class QuickActionRunner: NSObject, NSWindowDelegate {
    private var task: Task<Void, Never>?
    private var panel: NSPanel?
    private weak var app: AppModel?
    private var selection: ClipboardPasteTarget.Selection?
    private var action = QuickAction()
    private(set) var result = ""
    private(set) var message = ""
    private(set) var running = false
    private(set) var recovery: SettingsTab?
    private(set) var canReplace = false
    var canRetry: Bool { selection != nil && !running }

    func run(_ action: QuickAction, target: ClipboardPasteTarget, app: AppModel) {
        dismiss()
        self.app = app
        self.action = action
        do {
            let snapshot = try target.captureSelection()
            guard snapshot.text.utf8.count <= 32_768 else {
                return fail(L10n.text("选中文本超过 32 KB，请缩短后重试", table: .quickActions))
            }
            guard !snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return fail(L10n.text("未读取到选中文本", table: .quickActions))
            }
            selection = snapshot
            generate(replace: action.replacesSelection)
        } catch ClipboardPasteTarget.SelectionError.accessibilityRequired {
            fail(L10n.text("需要辅助功能权限"), recovery: .permissions)
        } catch {
            fail(L10n.text("未读取到选中文本", table: .quickActions))
        }
    }

    func generate(replace: Bool = false) {
        guard !running, let app, let selection else { return }
        let settings = app.preferences.quickActions
        let action = action
        running = true
        message = ""
        recovery = nil
        result = ""
        canReplace = false
        present()
        task = Task {
            guard !Task.isCancelled else { return }
            do {
                let output: String
                if action.preset == .translate, settings.useAppleTranslation {
                    guard #available(macOS 26, *) else {
                        return fail(L10n.text("请检查 Apple 翻译的语言包或切换到 AI 模型", table: .quickActions), recovery: .quickActions)
                    }
                    do {
                        output = try await Self.translate(selection.text, to: settings.targetLanguage)
                    } catch {
                        guard !Task.isCancelled else { return }
                        return fail(L10n.text("请检查 Apple 翻译的语言包或切换到 AI 模型", table: .quickActions), recovery: .quickActions)
                    }
                } else {
                    let profileID = settings.modelID(for: action)
                    let profile = app.modelProfileCatalog.profiles.first { $0.id == profileID }
                    guard let cfg = profileID.isEmpty ? app.modelConfiguration : profile?.configuration else {
                        return fail(L10n.text("尚未配置模型"), recovery: profileID.isEmpty ? .model : .quickActions)
                    }
                    guard let key = try await app.readModelCredential(account: cfg.credentialRef), !key.isEmpty else {
                        throw AgentHostError.credentialMissing
                    }
                    try Task.checkCancellation()
                    let config = RuntimeLaunchConfig(baseURL: cfg.baseURL.absoluteString, model: cfg.modelName,
                                                     apiKey: key, reasoningEffort: action.profileID.isEmpty
                                                        ? settings.effort ?? cfg.reasoningEffort : cfg.reasoningEffort)
                    let prompt = action.preset == .translate
                        ? "Translate the text to \(settings.targetLanguage). Preserve formatting and line breaks."
                        : action.instructions
                    let (stream, continuation) = AsyncStream<String>.makeStream()
                    let preview = Task { @MainActor in
                        for await delta in stream {
                            guard !Task.isCancelled else { break }
                            self.result += delta
                        }
                    }
                    defer { continuation.finish(); preview.cancel() }
                    output = try await withTaskCancellationHandler {
                        try await NativeModelClient().transform(config: config, instructions: prompt, selection: selection.text) {
                            continuation.yield($0)
                        }
                    } onCancel: { continuation.finish(); preview.cancel() }
                }
                try Task.checkCancellation()
                guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw NativeModelError.failure(.emptyResponse)
                }
                result = output
                running = false
                canReplace = action.preset != .summarize
                if replace { replaceSelection() }
            } catch {
                guard !Task.isCancelled else { return }
                fail(NativeModelError.userMessage(for: error), recovery: .model)
            }
        }
    }

    func replaceSelection() {
        guard canReplace, !running else { return }
        if selection?.replace(with: result) == true {
            dismiss()
        } else {
            canReplace = false
            message = L10n.text("无法替换原选区，请复制结果", table: .quickActions)
        }
    }

    func copy() {
        if ToolService.copyPluginText(result) { dismiss() }
    }

    func openSettings() {
        guard let recovery, let app else { return }
        dismiss()
        app.settingsRouter.navigate(to: .tab(recovery))
        app.openSettings()
    }

    func dismiss() {
        task?.cancel()
        task = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        selection = nil
        action = QuickAction()
        running = false
        canReplace = false
        result = ""
        message = ""
        recovery = nil
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSPanel, closing === panel { dismiss() }
    }

    private func fail(_ message: String, recovery: SettingsTab? = nil) {
        self.message = message
        self.recovery = recovery
        running = false
        result = ""
        present()
    }

    private func present() {
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: selection == nil ? 118 : 264),
                            styleMask: [.titled, .closable, .nonactivatingPanel, .resizable],
                            backing: .buffered, defer: false)
        panel.title = action.title
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 400, height: 118)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: QuickActionResultView(runner: self))
        panel.center()
        self.panel = panel
        panel.orderFrontRegardless()
    }

    @available(macOS 26, *)
    private nonisolated static func translate(_ text: String, to language: String) async throws -> String {
        guard let code = NLLanguageRecognizer.dominantLanguage(for: text) else { throw SelectionFailure.language }
        let source = Locale.Language(identifier: code.rawValue)
        let target = Locale.Language(identifier: language)
        if source.minimalIdentifier == target.minimalIdentifier { return text }
        guard await LanguageAvailability().status(from: source, to: target) == .installed else {
            throw SelectionFailure.language
        }
        return try await TranslationSession(installedSource: source, target: target).translate(text).targetText
    }

    private enum SelectionFailure: Error { case language }
}

private struct QuickActionResultView: View {
    let runner: QuickActionRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !runner.result.isEmpty {
                        Text(verbatim: runner.result).textSelection(.enabled)
                            .font(.system(size: 15)).lineSpacing(4)
                    }
                    if !runner.message.isEmpty {
                        Text(runner.message).foregroundStyle(ThemeColor.kTextSubtle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if runner.running {
                    ProgressView().controlSize(.small)
                } else if runner.canRetry {
                    SettingsButton(L10n.text("重试")) { runner.generate() }
                }
                Spacer()
                if runner.recovery != nil {
                    SettingsButton(L10n.text("打开设置")) { runner.openSettings() }
                }
                if !runner.running && !runner.result.isEmpty {
                    SettingsButton(L10n.text("复制"), isProminent: !runner.canReplace) { runner.copy() }
                    if runner.canReplace {
                        SettingsButton(L10n.text("替换", table: .quickActions), isProminent: true) { runner.replaceSelection() }
                    }
                } else {
                    SettingsButton(L10n.text(runner.running ? "取消" : "关闭")) { runner.dismiss() }
                }
            }
        }
        .padding(16)
    }
}
