import AgentHost
import AppKit
import Carbon.HIToolbox
import Contracts
import SwiftUI
import Theme
import ToolService

private final class QuickActionsPanel: NSPanel {
    var onEscape: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var handleKey: (NSEvent) -> Bool = { _ in false }
    var shortcuts: () -> SettingsPreferences = { SettingsPreferences() }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let hasMarkedText = (firstResponder as? NSTextView)?.hasMarkedText() == true
            if !hasMarkedText {
                if shortcuts().shortcut(.settings).matches(event) {
                    onOpenSettings()
                    return
                }
                if handleKey(event) {
                    return
                }
                if event.keyCode == UInt16(kVK_Escape),
                   event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                    onEscape()
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

@MainActor @Observable
final class QuickActionsController {
    static let windowHeight: CGFloat = 500

    private let app: AppModel
    private let panel: QuickActionsPanel
    private let outsideClickDismissal = OutsideClickDismissal()
    private let toastPanel = SurfacePanel()
    private var blurObserver: NSObjectProtocol?
    private var toastDismissTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var fallbackTask: Task<Void, Never>?
    private var applyTask: Task<Void, Never>?
    private var hiding = false
    private var suppressBlurDismiss = false

    var onContinueInChat: ((String) -> Void)?

    var query = "" {
        didSet {
            if query != oldValue {
                selection = 0
            }
        }
    }
    var selection = 0
    var sourceText = "" {
        didSet {
            if sourceText != oldValue,
               captureContext.selectionSource == .none,
               !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                captureContext.selectionSource = .manual
            }
        }
    }
    var isEditingSourceText = false
    var isReadingFallback = false
    var captureContext: SelectionCaptureContext = .empty
    var sessionState: QuickActionSessionState = .selectingAction

    private var lastExecutedAction: QuickActionDefinition?
    private var lastAdHocInstruction: String?

    var status: String? {
        didSet {
            toastDismissTask?.cancel()
            toastDismissTask = nil
            if status != oldValue { updateToast() }
            guard status != nil else { return }
            toastDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.2))
                guard !Task.isCancelled else { return }
                self?.status = nil
            }
        }
    }

    init(app: AppModel) {
        self.app = app
        panel = QuickActionsPanel(
            contentRect: NSRect(x: 0, y: 0, width: WindowMetrics.launcherWidth, height: Self.windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.title = NSLocalizedString("AI 快捷动作", comment: "")
        toastPanel.ignoresMouseEvents = true

        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.onOpenSettings = { [weak self] in self?.openQuickActionsSettings() }
        panel.handleKey = { [weak self] event in self?.handleKeyEvent(event) ?? false }
        panel.shortcuts = { [weak app] in app?.preferences ?? SettingsPreferences() }

        blurObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleBlur()
            }
        }
    }

    var isVisible: Bool { panel.isVisible }
    var isStreaming: Bool { sessionState.isStreaming }
    var shortcutPreferences: SettingsPreferences { app.preferences }
    var isModelConfigured: Bool { app.isModelConfigured }

    var allActions: [QuickActionDefinition] {
        app.resolvedQuickActions
    }

    var filteredActions: [QuickActionDefinition] {
        QuickActionCatalog.filter(allActions, query: query) { title in
            NSLocalizedString(title, comment: "")
        }
    }

    var adHocPromptCandidate: String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var totalSelectableRows: Int {
        filteredActions.count + (adHocPromptCandidate == nil ? 0 : 1)
    }

    var effectiveSelectionText: String {
        sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var primaryOperation: QuickActionPrimaryOperation {
        captureContext.primaryOperation
    }

    var canReplaceOrInsert: Bool {
        primaryOperation == .replaceSelection
    }

    var needsAccessibilityNotice: Bool {
        !captureContext.accessibilityTrusted
    }

    var canOfferManualFallbackRead: Bool {
        effectiveSelectionText.isEmpty
            && captureContext.canAttemptClipboardFallback
            && !isReadingFallback
    }

    func toggle(preferredExternalPID: pid_t? = nil) {
        if panel.isVisible {
            hide()
        } else {
            show(preferredExternalPID: preferredExternalPID)
        }
    }

    func show(preferredExternalPID: pid_t? = nil) {
        guard app.systemPlugins.active(.quickActions) else {
            openQuickActionsSettings()
            return
        }
        streamTask?.cancel()
        streamTask = nil
        fallbackTask?.cancel()
        fallbackTask = nil
        applyTask?.cancel()
        applyTask = nil
        suppressBlurDismiss = false

        captureContext = SelectionCaptureContext.capture(preferredExternalPID: preferredExternalPID)
        query = ""
        selection = 0
        sourceText = captureContext.selectedText
        isEditingSourceText = effectiveSelectionText.isEmpty
        isReadingFallback = false
        sessionState = .selectingAction
        lastExecutedAction = nil
        lastAdHocInstruction = nil
        status = nil

        presentPanel()

        if effectiveSelectionText.isEmpty,
           app.preferences.quickActionsAllowClipboardFallback,
           captureContext.canAttemptClipboardFallback {
            triggerClipboardFallbackRead()
        }
    }

    private func presentPanel() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let width = min(WindowMetrics.launcherWidth, frame.width - 32)
            let height = min(Self.windowHeight, frame.height - 32)
            let x = (frame.midX - width / 2).rounded()
            let top = (frame.maxY - frame.height * LauncherLayout.topInsetFraction).rounded()
            panel.setFrame(NSRect(x: x, y: max(frame.minY + 16, top - height), width: width, height: height), display: false)
        }
        let host = NSHostingView(rootView: QuickActionsView(controller: self))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: QuickActionsView.cornerRadius)
        if let contentView = panel.contentView {
            WindowSurface.updateCorners(of: contentView, radius: QuickActionsView.cornerRadius, circular: true)
        }
        panel.invalidateShadow()
        panel.level = .floating
        panel.orderFrontRegardless()
        panel.makeKey()
        updateOutsideClickDismissal()
    }

    func stop() {
        applyTask?.cancel()
        applyTask = nil
        if let blurObserver { NotificationCenter.default.removeObserver(blurObserver) }
        blurObserver = nil
        hide()
    }

    func hide(preserveToast: Bool = false) {
        guard !hiding else { return }
        hiding = true
        defer { hiding = false }
        streamTask?.cancel()
        streamTask = nil
        fallbackTask?.cancel()
        fallbackTask = nil
        isReadingFallback = false
        outsideClickDismissal.hide()
        if !preserveToast {
            status = nil
            toastPanel.remove()
        }
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func handleBlur() {
        guard !suppressBlurDismiss, panel.isVisible else { return }
        hide()
    }

    private func updateOutsideClickDismissal() {
        guard panel.isVisible, !suppressBlurDismiss else {
            outsideClickDismissal.hide()
            return
        }
        outsideClickDismissal.show(contains: { [weak self] point in
            guard let self else { return false }
            return self.panel.frame.contains(point)
        }, dismiss: { [weak self] in
            self?.hide()
        })
    }

    private func updateToast() {
        guard let status else {
            toastPanel.remove()
            return
        }
        let shellFrame = panel.frame
        let view = ClipboardStatusToast(message: status)
        let size = SurfacePanel.fittingSize(of: view, maxWidth: max(240, shellFrame.width - 48))
        toastPanel.setSurface(view, size: size, cornerRadius: ClipboardStatusToast.cornerRadius, glass: false)
        toastPanel.setFrameOrigin(NSPoint(x: shellFrame.midX - size.width / 2, y: shellFrame.maxY + 12))
        if panel.isVisible {
            if toastPanel.parent == nil {
                panel.addChildWindow(toastPanel, ordered: .above)
            }
        } else {
            if let parent = toastPanel.parent {
                parent.removeChildWindow(toastPanel)
            }
            toastPanel.orderFrontRegardless()
        }
    }

    func triggerClipboardFallbackRead() {
        guard captureContext.canAttemptClipboardFallback, !isReadingFallback else { return }
        fallbackTask?.cancel()
        isReadingFallback = true
        suppressBlurDismiss = true
        outsideClickDismissal.hide()
        panel.orderOut(nil)

        let context = captureContext
        fallbackTask = Task { @MainActor [weak self] in
            let extracted = await context.readSelectionViaClipboardFallback()
            guard !Task.isCancelled, let self else { return }
            self.isReadingFallback = false
            self.panel.orderFrontRegardless()
            self.panel.makeKey()
            self.suppressBlurDismiss = false
            self.updateOutsideClickDismissal()
            if let extracted, !extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.captureContext.selectedText = extracted
                self.captureContext.selectionSource = .clipboardFallback
                self.sourceText = extracted
                self.isEditingSourceText = false
                self.status = NSLocalizedString("已安全读取选中文本", comment: "")
            } else {
                self.isEditingSourceText = true
                self.status = NSLocalizedString("未读取到选中文本，可直接输入或粘贴内容", comment: "")
            }
        }
    }

    func moveSelection(_ delta: Int) {
        let count = totalSelectableRows
        guard count > 0 else { return }
        selection = min(max(0, selection + delta), count - 1)
    }

    func handleEscape() {
        switch sessionState {
        case .streaming:
            cancelStreaming()
        case .completed, .cancelled, .failed:
            returnToActionPicker()
        case .selectingAction:
            hide()
        }
    }

    func returnToActionPicker() {
        streamTask?.cancel()
        streamTask = nil
        sessionState = .selectingAction
    }

    func cancelStreaming() {
        guard case .streaming(let title, let output) = sessionState else { return }
        streamTask?.cancel()
        streamTask = nil
        sessionState = .cancelled(actionTitle: title, partialOutput: output)
    }

    func runSelectedRow() {
        let actions = filteredActions
        if actions.indices.contains(selection) {
            execute(action: actions[selection])
            return
        }
        if selection == actions.count, let instruction = adHocPromptCandidate {
            executeAdHoc(instruction: instruction)
        }
    }

    func execute(action: QuickActionDefinition) {
        guard !effectiveSelectionText.isEmpty else {
            isEditingSourceText = true
            status = NSLocalizedString("请先选中文本或输入待处理内容", comment: "")
            return
        }
        let title = action.isBuiltIn ? NSLocalizedString(action.title, comment: "") : action.title
        let promptPair = QuickActionPromptBuilder.build(for: action, selectionText: sourceText)
        lastExecutedAction = action
        lastAdHocInstruction = nil
        startStreaming(actionTitle: title, prompt: promptPair)
    }

    func executeAdHoc(instruction: String) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !effectiveSelectionText.isEmpty else {
            isEditingSourceText = true
            status = NSLocalizedString("请先选中文本或输入待处理内容", comment: "")
            return
        }
        let promptPair = QuickActionPromptBuilder.buildAdHoc(instruction: trimmed, selectionText: sourceText)
        lastExecutedAction = nil
        lastAdHocInstruction = trimmed
        startStreaming(actionTitle: trimmed, prompt: promptPair)
    }

    func regenerate() {
        if let action = lastExecutedAction {
            execute(action: action)
        } else if let instruction = lastAdHocInstruction {
            executeAdHoc(instruction: instruction)
        }
    }

    private func startStreaming(actionTitle: String, prompt: QuickActionPromptBuilder.PromptPair) {
        streamTask?.cancel()
        streamTask = nil

        guard let cfg = app.modelConfiguration, app.keychain.contains(account: cfg.credentialRef) else {
            sessionState = .failed(
                actionTitle: actionTitle,
                message: NSLocalizedString("尚未配置模型 API Key，请先前往「设置 › 模型配置」添加模型", comment: ""),
                partialOutput: ""
            )
            return
        }

        sessionState = .streaming(actionTitle: actionTitle, output: "")
        let client = NativeModelClient()
        let appModel = app

        streamTask = Task { @MainActor [weak self] in
            var apiKey: String?
            do {
                guard let key = try await appModel.readModelCredential(account: cfg.credentialRef), !key.isEmpty else {
                    self?.sessionState = .failed(
                        actionTitle: actionTitle,
                        message: NSLocalizedString("未能读取模型 API Key，请前往「设置 › 模型配置」检查", comment: ""),
                        partialOutput: ""
                    )
                    return
                }
                apiKey = key
                let runtimeConfig = RuntimeLaunchConfig(
                    baseURL: cfg.baseURL.absoluteString,
                    model: cfg.modelName,
                    apiKey: key,
                    reasoningEffort: cfg.reasoningEffort
                )
                let completion = try await client.streamQuickAction(
                    config: runtimeConfig,
                    systemPrompt: prompt.systemPrompt,
                    userPrompt: prompt.userPrompt
                ) { [weak self] chunk in
                    Task { @MainActor [weak self] in
                        guard let self, case .streaming(let currentTitle, let currentOutput) = self.sessionState else { return }
                        self.sessionState = .streaming(actionTitle: currentTitle, output: currentOutput + chunk)
                    }
                }
                guard !Task.isCancelled, let self else { return }
                let finalOutput = completion.text.isEmpty ? self.sessionState.outputText : completion.text
                if finalOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.sessionState = .failed(
                        actionTitle: actionTitle,
                        message: ModelFailureReason.emptyResponse.userMessage,
                        partialOutput: ""
                    )
                } else {
                    self.sessionState = .completed(actionTitle: actionTitle, output: finalOutput)
                }
            } catch is CancellationError {
                guard let self else { return }
                if case .streaming(let currentTitle, let currentOutput) = self.sessionState {
                    self.sessionState = .cancelled(actionTitle: currentTitle, partialOutput: currentOutput)
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                let partial = self.sessionState.outputText
                let message = NativeModelError.userMessage(for: error, redacting: apiKey)
                self.sessionState = .failed(actionTitle: actionTitle, message: message, partialOutput: partial)
            }
        }
    }

    func performPrimaryResultAction() {
        guard sessionState.hasUsableOutput else { return }
        switch primaryOperation {
        case .replaceSelection:
            applyResult(mode: .replace)
        case .copyResult:
            copyResult()
        }
    }

    func applyResult(mode: SelectionCaptureContext.ApplyMode) {
        let output = sessionState.outputText
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let context = captureContext
        let originalSelection = captureContext.selectedText
        suppressBlurDismiss = true
        hide(preserveToast: true)
        applyTask?.cancel()
        applyTask = Task { @MainActor [weak self] in
            let result = await context.applyText(output, mode: mode, originalSelection: originalSelection)
            guard !Task.isCancelled, let self else { return }
            self.suppressBlurDismiss = false
            switch result {
            case .posted:
                break
            case .accessibilityRequired:
                _ = ClipboardAccess.copyText(output)
                self.status = NSLocalizedString("已复制结果；原位替换需要辅助功能权限", comment: "")
            case .noInputFocus:
                _ = ClipboardAccess.copyText(output)
                self.status = NSLocalizedString("已复制结果；目标应用未处于可编辑焦点", comment: "")
            case .unavailable:
                _ = ClipboardAccess.copyText(output)
                self.status = NSLocalizedString("未能自动回填，已将结果复制到剪贴板", comment: "")
            }
        }
    }

    func copyResult() {
        let output = sessionState.outputText
        guard !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        _ = ClipboardAccess.copyText(output)
        status = NSLocalizedString("已复制", comment: "")
        hide(preserveToast: true)
    }

    func continueInChat() {
        let title = sessionState.activeActionTitle ?? NSLocalizedString("AI 快捷动作", comment: "")
        let prompt = QuickActionPromptBuilder.continueInChatPrompt(
            actionTitle: title,
            selectionText: sourceText,
            resultText: sessionState.outputText
        )
        hide()
        onContinueInChat?(prompt)
    }

    func openModelSettings() {
        hide()
        app.openSettings(.model)
    }

    func openPermissionsSettings() {
        hide()
        app.openSettings(.permissions)
    }

    func openQuickActionsSettings() {
        hide()
        app.openSettings(.quickActions)
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)

        if sessionState.isSelecting {
            // While editing manual source text, let Return/arrows work inside the text editor except Cmd+Return.
            if isEditingSourceText, let textView = panel.firstResponder as? NSTextView,
               !textView.isFieldEditor {
                if (code == kVK_Return || code == kVK_ANSI_KeypadEnter), modifiers == .command {
                    isEditingSourceText = false
                    runSelectedRow()
                    return true
                }
                return false
            }
            if code == kVK_UpArrow, modifiers.isEmpty {
                moveSelection(-1)
                return true
            }
            if code == kVK_DownArrow, modifiers.isEmpty {
                moveSelection(1)
                return true
            }
            if (code == kVK_Return || code == kVK_ANSI_KeypadEnter), modifiers.isEmpty {
                if !event.isARepeat { runSelectedRow() }
                return true
            }
            return false
        }

        // Result / streaming / error view shortcuts
        if code == kVK_ANSI_R, modifiers == .command {
            if !event.isARepeat { regenerate() }
            return true
        }

        guard sessionState.hasUsableOutput, !sessionState.isStreaming else {
            return false
        }

        if (code == kVK_Return || code == kVK_ANSI_KeypadEnter) {
            if event.isARepeat { return true }
            if modifiers.isEmpty {
                performPrimaryResultAction()
                return true
            }
            if modifiers == .command {
                copyResult()
                return true
            }
            if modifiers == .option, canReplaceOrInsert {
                applyResult(mode: .insertBelow)
                return true
            }
            if modifiers == [.shift, .command] {
                continueInChat()
                return true
            }
        }
        return false
    }
}

private struct QuickActionsView: View {
    static let cornerRadius = LauncherLayout.shellCornerRadius
    @Bindable var controller: QuickActionsController
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(height: LauncherLayout.dividerHeight)
                .padding(.horizontal, 28)

            if controller.sessionState.isSelecting {
                actionPickerBody
            } else {
                resultBody
            }

            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(height: LauncherLayout.dividerHeight)
                .padding(.horizontal, 20)

            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(ThemeColor.kText)
        .windowSurfaceBackground(in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .circular))
    }

    // MARK: - Header

    @ViewBuilder
    private var headerBar: some View {
        HStack(spacing: LauncherLayout.inputSpacing) {
            if controller.sessionState.isSelecting {
                Image(systemName: "sparkles")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ThemeColor.kIcon)
                    .accessibilityHidden(true)

                LauncherSearchField(
                    text: $controller.query,
                    fontSize: 16,
                    textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                    accessibilityLabel: NSLocalizedString("搜索快捷动作或输入自定义提示词", comment: ""),
                    placeholder: NSLocalizedString("搜索快捷动作（支持拼音）或直接输入提示词…", comment: ""),
                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                    backspaceOnEmpty: { false },
                    move: { controller.moveSelection($0) },
                    submit: { _ in controller.runSelectedRow() },
                    shortcuts: controller.shortcutPreferences,
                    shortcutScope: "launcher",
                    automaticallyFocus: !controller.isEditingSourceText
                )
                .frame(maxWidth: .infinity)
                .frame(height: 26)
            } else {
                Button {
                    controller.returnToActionPicker()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(ThemeColor.kIcon)
                        .frame(width: 26, height: 26)
                        .background(ThemeColor.kBackgroundNeutral, in: Circle())
                }
                .buttonStyle(.pressless)
                .accessibilityLabel(NSLocalizedString("返回动作列表", comment: ""))

                Text(controller.sessionState.activeActionTitle ?? NSLocalizedString("AI 快捷动作", comment: ""))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .lineLimit(1)

                if controller.isStreaming {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 14, height: 14)
                }

                Spacer(minLength: 8)

                Button {
                    controller.regenerate()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(NSLocalizedString("重新生成", comment: ""))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(ThemeColor.kBackgroundNeutral, in: Capsule())
                }
                .buttonStyle(.pressless)
                .disabled(controller.isStreaming)
                .opacity(controller.isStreaming ? 0.5 : 1)
            }

            if let sourceApp = controller.captureContext.sourceAppName, !sourceApp.isEmpty {
                Text(sourceApp)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(ThemeColor.kBackgroundNeutral, in: Capsule())
            }
        }
        .padding(.leading, LauncherLayout.inputLeadingPadding)
        .padding(.trailing, LauncherLayout.inputTrailingPadding)
        .frame(height: LauncherLayout.inputHeight)
        .contentShape(Rectangle())
        .compatibleWindowDrag()
    }

    // MARK: - Action Picker Body

    private var actionPickerBody: some View {
        VStack(spacing: 10) {
            statusBanners
            sourceTextCard
            actionList
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var statusBanners: some View {
        if !controller.isModelConfigured {
            inlineNoticeBanner(
                icon: "exclamationmark.triangle",
                title: NSLocalizedString("尚未配置模型 API Key，请先在模型设置中完成配置", comment: ""),
                buttonTitle: NSLocalizedString("前往模型配置", comment: ""),
                action: { controller.openModelSettings() }
            )
        } else if controller.needsAccessibilityNotice {
            inlineNoticeBanner(
                icon: "hand.raised",
                title: NSLocalizedString("未授予辅助功能权限，无法自动读取选区或原位替换，仍可手动输入并复制结果", comment: ""),
                buttonTitle: NSLocalizedString("前往系统权限", comment: ""),
                action: { controller.openPermissionsSettings() }
            )
        } else if controller.canOfferManualFallbackRead {
            inlineNoticeBanner(
                icon: "doc.on.clipboard",
                title: NSLocalizedString("未通过辅助功能读取到选区，可授权临时复制读取（自动恢复原剪贴板）", comment: ""),
                buttonTitle: NSLocalizedString("临时复制读取", comment: ""),
                action: { controller.triggerClipboardFallbackRead() }
            )
        }
    }

    private func inlineNoticeBanner(
        icon: String,
        title: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ThemeColor.kWarning)
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: action) {
                Text(buttonTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(ThemeColor.kBackgroundNeutral, in: Capsule())
            }
            .buttonStyle(.pressless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(ThemeColor.kBackgroundWarningSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var sourceTextCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(sourceLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(ThemeColor.kTextSubtlest)

                if controller.isReadingFallback {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer(minLength: 8)

                if !controller.effectiveSelectionText.isEmpty {
                    Text(String(format: NSLocalizedString("%d 字", comment: ""), controller.effectiveSelectionText.count))
                        .font(.system(size: 11))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                        .monospacedDigit()
                }

                Button {
                    controller.isEditingSourceText.toggle()
                } label: {
                    Text(NSLocalizedString(controller.isEditingSourceText ? "收起输入" : "编辑文本", comment: ""))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                .buttonStyle(.pressless)
            }

            if controller.isEditingSourceText {
                ZStack(alignment: .topLeading) {
                    if controller.sourceText.isEmpty {
                        Text(NSLocalizedString("在此输入或粘贴待处理的文本…", comment: ""))
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $controller.sourceText)
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kText)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 58, maxHeight: 84)
                }
            } else {
                Text(controller.sourceText)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var sourceLabel: String {
        switch controller.captureContext.selectionSource {
        case .accessibility, .localEditor:
            return controller.canReplaceOrInsert
                ? NSLocalizedString("已读取选中文本（可原位替换）", comment: "")
                : NSLocalizedString("已读取选中文本（只读来源）", comment: "")
        case .clipboardFallback:
            return controller.canReplaceOrInsert
                ? NSLocalizedString("已通过临时复制读取选区（可原位替换）", comment: "")
                : NSLocalizedString("已通过临时复制读取选区（只读来源）", comment: "")
        case .manual, .none:
            return NSLocalizedString("待处理文本（手动输入）", comment: "")
        }
    }

    private var actionList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    let actions = controller.filteredActions
                    ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                        actionRow(
                            index: index,
                            symbol: action.sfSymbol,
                            title: action.isBuiltIn ? NSLocalizedString(action.title, comment: "") : action.title,
                            subtitle: action.keywords.prefix(4).joined(separator: " · "),
                            badge: action.isBuiltIn ? nil : NSLocalizedString("自定义", comment: "")
                        ) {
                            controller.execute(action: action)
                        }
                        .id(index)
                    }

                    if let customInstruction = controller.adHocPromptCandidate {
                        let adHocIndex = actions.count
                        actionRow(
                            index: adHocIndex,
                            symbol: "text.bubble",
                            title: String(format: NSLocalizedString("使用自定义提示执行「%@」", comment: ""), customInstruction),
                            subtitle: NSLocalizedString("直接按当前输入内容处理选区文本", comment: ""),
                            badge: nil
                        ) {
                            controller.executeAdHoc(instruction: customInstruction)
                        }
                        .id(adHocIndex)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .onChange(of: controller.selection) { _, selected in
                proxy.scrollTo(selected, anchor: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func actionRow(
        index: Int,
        symbol: String,
        title: String,
        subtitle: String,
        badge: String?,
        action: @escaping () -> Void
    ) -> some View {
        let selected = controller.selection == index
        return Button(action: action) {
            HStack(spacing: 10) {
                LauncherFunctionIcon(kind: .quickAction(symbol))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if let badge {
                    Text(badge)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(ThemeColor.kBackgroundNeutral, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(
                selected ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear,
                in: RoundedRectangle(cornerRadius: LauncherLayout.rowCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { hovering in
            if hovering {
                controller.selection = index
            }
        }
    }

    // MARK: - Streaming / Result Body

    private var resultBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorMessage = controller.sessionState.errorMessage {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ThemeColor.kTextNegative)
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeColor.kText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if !controller.isModelConfigured {
                            Button {
                                controller.openModelSettings()
                            } label: {
                                LauncherActionLabel(title: "前往模型配置", shortcut: nil, tableName: "Localizable")
                            }
                            .buttonStyle(LauncherActionButtonStyle())
                        }
                        Button {
                            controller.regenerate()
                        } label: {
                            LauncherActionLabel(title: "重试", shortcut: "⌘ R", tableName: "Localizable")
                        }
                        .buttonStyle(LauncherActionButtonStyle())
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if controller.isStreaming && controller.sessionState.outputText.isEmpty {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                    Text(NSLocalizedString("正在生成结果…", comment: ""))
                        .font(.system(size: 13))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !controller.sessionState.outputText.isEmpty {
                ScrollView {
                    Text(controller.sessionState.outputText)
                        .font(.system(size: 14))
                        .foregroundStyle(ThemeColor.kText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ThemeColor.kBackgroundNeutral, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if case .cancelled = controller.sessionState {
                VStack(spacing: 8) {
                    Text(NSLocalizedString("已取消生成", comment: ""))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                    Text(NSLocalizedString("按 ⌘R 重新生成或按 Esc 返回动作列表", comment: ""))
                        .font(.system(size: 12))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Footer Action Bar

    private var footerBar: some View {
        HStack(spacing: 8) {
            if controller.sessionState.isSelecting {
                Button {
                    controller.runSelectedRow()
                } label: {
                    LauncherActionLabel(title: "执行动作", shortcut: "↵", tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())
                .disabled(controller.totalSelectableRows == 0)

                Spacer(minLength: 8)

                Button {
                    controller.openQuickActionsSettings()
                } label: {
                    LauncherActionLabel(title: "管理动作", shortcut: "⌘ ,", tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())
            } else if controller.isStreaming {
                Button {
                    controller.cancelStreaming()
                } label: {
                    LauncherActionLabel(title: "取消生成", shortcut: "Esc", tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())

                Spacer(minLength: 8)
            } else if controller.sessionState.hasUsableOutput {
                if controller.canReplaceOrInsert {
                    Button {
                        controller.applyResult(mode: .replace)
                    } label: {
                        LauncherActionLabel(title: "替换选中文本", shortcut: "↵", tableName: "Localizable")
                    }
                    .buttonStyle(LauncherActionButtonStyle())

                    Button {
                        controller.copyResult()
                    } label: {
                        LauncherActionLabel(title: "复制结果", shortcut: "⌘ ↵", tableName: "Localizable")
                    }
                    .buttonStyle(LauncherActionButtonStyle())

                    Button {
                        controller.applyResult(mode: .insertBelow)
                    } label: {
                        LauncherActionLabel(title: "插入到下方", shortcut: "⌥ ↵", tableName: "Localizable")
                    }
                    .buttonStyle(LauncherActionButtonStyle())
                } else {
                    Button {
                        controller.copyResult()
                    } label: {
                        LauncherActionLabel(title: "复制结果", shortcut: "↵", tableName: "Localizable")
                    }
                    .buttonStyle(LauncherActionButtonStyle())
                }

                Spacer(minLength: 8)

                Button {
                    controller.continueInChat()
                } label: {
                    LauncherActionLabel(title: "转入对话继续", shortcut: "⇧⌘ ↵", tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())
            } else {
                Button {
                    controller.returnToActionPicker()
                } label: {
                    LauncherActionLabel(title: "返回列表", shortcut: "Esc", tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())

                Spacer(minLength: 8)

                Button {
                    controller.continueInChat()
                } label: {
                    LauncherActionLabel(title: "转入对话继续", shortcut: nil, tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }
}
