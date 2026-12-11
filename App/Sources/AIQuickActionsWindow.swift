import AppKit
import SwiftUI
import AgentHost
import Carbon.HIToolbox
import Contracts
import Theme
import ToolService

private final class AIQuickActionsPanel: NSPanel {
    var handleKey: (NSEvent) -> Bool = { _ in false }
    var onEscape: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var shortcuts: () -> SettingsPreferences = { SettingsPreferences() }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if shortcuts().shortcut(.settings).matches(event) {
                onOpenSettings()
                return
            }
            if handleKey(event) {
                return
            }
        }
        super.sendEvent(event)
    }
}

@MainActor @Observable
final class AIQuickActionsController {
    static let windowWidth: CGFloat = 620
    static let windowHeight: CGFloat = 460

    private let app: AppModel
    private let panel: AIQuickActionsPanel
    private let outsideClickDismissal = OutsideClickDismissal()
    private let modelClient = NativeModelClient()

    var onContinueInChat: (String) -> Void = { _ in }

    var state = AIQuickActionSessionState()
    var query = "" {
        didSet {
            if query != oldValue {
                selectedIndex = 0
            }
        }
    }
    var selectedIndex = 0
    var isShowingManualInput = false
    var isCapturingFallback = false

    private var pasteTarget: ClipboardPasteTarget = .unavailable
    private var captureTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var writeBackTask: Task<Void, Never>?
    private var hiding = false
    private var suppressBlurDismiss = false

    init(app: AppModel) {
        self.app = app
        panel = AIQuickActionsPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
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
        panel.onEscape = { [weak self] in self?.handleEscape() }
        panel.handleKey = { [weak self] in self?.handleKeyEvent($0) ?? false }
        panel.onOpenSettings = { [weak self] in self?.openQuickActionsSettings() }
        panel.shortcuts = { [weak app] in app?.preferences ?? SettingsPreferences() }

        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.suppressBlurDismiss else { return }
                self.hide()
            }
        }
    }

    var isVisible: Bool { panel.isVisible }
    var isStreaming: Bool { state.isStreaming }
    var canAttemptClipboardFallback: Bool {
        state.accessibilityAuthorized && pasteTarget.externalApplication != nil
    }
    var shortcutPreferences: SettingsPreferences { app.preferences }

    var filteredActions: [AIQuickAction] {
        let enabled = AIQuickActionCatalog.enabledActions(
            customActions: app.preferences.aiQuickActionsCustomActions,
            disabledBuiltInIDs: app.preferences.aiQuickActionsDisabledBuiltInIDs
        )
        return AIQuickActionCatalog.filter(enabled, query: query)
    }

    var selectedAction: AIQuickAction? {
        let actions = filteredActions
        guard actions.indices.contains(selectedIndex) else { return actions.first }
        return actions[selectedIndex]
    }

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        captureTask?.cancel()
        streamTask?.cancel()
        writeBackTask?.cancel()
        query = ""
        selectedIndex = 0
        isCapturingFallback = false
        suppressBlurDismiss = false
        state = AIQuickActionSessionState(isModelConfigured: app.isModelConfigured)

        let allowFallback = app.preferences.aiQuickActionsAllowClipboardFallback
        captureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await TextSelectionCapture.capture(allowClipboardFallback: allowFallback)
            guard !Task.isCancelled else { return }
            self.pasteTarget = result.pasteTarget
            self.state.reduce(.selectionCaptured(result.selection))
            self.state.reduce(.modelConfiguredChanged(self.app.isModelConfigured))
            self.isShowingManualInput = !self.state.hasSourceText
            self.presentPanel()
        }
    }

    private func presentPanel() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let width = min(Self.windowWidth, frame.width - 32)
            let height = min(Self.windowHeight, frame.height - 32)
            let x = (frame.midX - width / 2).rounded()
            let top = (frame.maxY - frame.height * LauncherLayout.topInsetFraction).rounded()
            panel.setFrame(NSRect(x: x, y: max(frame.minY + 16, top - height), width: width, height: height), display: false)
        }
        let host = NSHostingView(rootView: AIQuickActionsView(controller: self))
        host.sizingOptions = []
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        panel.contentView = WindowSurface.glassContentView(host, cornerRadius: LauncherLayout.shellCornerRadius)
        if let contentView = panel.contentView {
            WindowSurface.updateCorners(of: contentView, radius: LauncherLayout.shellCornerRadius, circular: true)
        }
        panel.invalidateShadow()
        panel.level = .floating
        panel.orderFrontRegardless()
        panel.makeKey()
        updateOutsideClickDismissal()
    }

    func hide() {
        guard !hiding else { return }
        hiding = true
        defer { hiding = false }
        captureTask?.cancel()
        captureTask = nil
        streamTask?.cancel()
        streamTask = nil
        outsideClickDismissal.hide()
        panel.orderOut(nil)
        panel.contentView = nil
    }

    private func updateOutsideClickDismissal() {
        guard panel.isVisible, !suppressBlurDismiss else {
            outsideClickDismissal.hide()
            return
        }
        outsideClickDismissal.show(contains: { [weak self] point in
            self?.panel.frame.contains(point) == true
        }, dismiss: { [weak self] in
            self?.hide()
        })
    }

    func moveSelection(_ delta: Int) {
        let count = filteredActions.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    func submitSearchSelection() {
        guard case .selectingAction = state.phase, let action = selectedAction else { return }
        runAction(action)
    }

    func handleEscape() {
        switch state.phase {
        case .streaming:
            if state.reduce(.cancelStreaming) == .cancelStream {
                streamTask?.cancel()
                streamTask = nil
            }
        case .completed, .failed:
            state.reduce(.backToActions)
        case .applyingWriteBack:
            break
        case .selectingAction:
            if !query.isEmpty {
                query = ""
            } else {
                hide()
            }
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let isReturn = event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)

        if event.keyCode == UInt16(kVK_Escape) {
            if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
            handleEscape()
            return true
        }

        switch state.phase {
        case .selectingAction:
            // Let multiline TextEditor receive Return/Arrows when user is typing manual input.
            if isManualTextEditorFocused() {
                if isReturn && flags == .command {
                    submitSearchSelection()
                    return true
                }
                return false
            }
            if event.keyCode == UInt16(kVK_UpArrow) && flags.isEmpty {
                moveSelection(-1)
                return true
            }
            if event.keyCode == UInt16(kVK_DownArrow) && flags.isEmpty {
                moveSelection(1)
                return true
            }
            if isReturn && flags.isEmpty {
                submitSearchSelection()
                return true
            }
            return false

        case .streaming:
            return false

        case .completed:
            if isReturn && flags.isEmpty {
                performResultOperation(state.primaryOperation)
                return true
            }
            if isReturn && flags == .command {
                performResultOperation(.continueInChat)
                return true
            }
            if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "c" {
                performResultOperation(.copy)
                return true
            }
            if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "r" {
                regenerate()
                return true
            }
            return false

        case .failed:
            if isReturn && flags.isEmpty {
                regenerate()
                return true
            }
            if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "r" {
                regenerate()
                return true
            }
            return false

        case .applyingWriteBack:
            return true
        }
    }

    private func isManualTextEditorFocused() -> Bool {
        guard isShowingManualInput, let textView = panel.firstResponder as? NSTextView else { return false }
        return !textView.isFieldEditor
    }

    func updateManualSourceText(_ text: String) {
        state.reduce(.manualTextEdited(text))
    }

    func triggerClipboardFallbackNow() {
        guard !isCapturingFallback, canAttemptClipboardFallback else { return }
        isCapturingFallback = true
        suppressBlurDismiss = true
        outsideClickDismissal.hide()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isCapturingFallback = false
                self.suppressBlurDismiss = false
                if self.panel.isVisible {
                    self.panel.orderFrontRegardless()
                    self.panel.makeKey()
                    self.updateOutsideClickDismissal()
                }
            }
            if let text = await TextSelectionCapture.captureClipboardFallbackNow(for: self.pasteTarget),
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let updated = CapturedSelection(
                    text: text,
                    source: .clipboardFallback,
                    isEditableTarget: self.state.isEditableTarget,
                    sourceAppName: self.state.sourceAppName,
                    sourceBundleID: nil,
                    accessibilityAuthorized: true,
                    failureReason: nil
                )
                self.state.reduce(.selectionCaptured(updated))
                self.isShowingManualInput = false
            } else {
                self.state.statusBanner = NSLocalizedString("未能读取到选区文本，请确认已选中文字或直接在下方输入", comment: "")
            }
        }
    }

    func runAction(_ action: AIQuickAction) {
        state.reduce(.modelConfiguredChanged(app.isModelConfigured))
        let effect = state.reduce(.startAction(action))
        guard case .startStream(let selectedAction, let sourceText) = effect else { return }
        startStreaming(action: selectedAction, sourceText: sourceText)
    }

    func regenerate() {
        state.reduce(.modelConfiguredChanged(app.isModelConfigured))
        let effect = state.reduce(.regenerate)
        guard case .startStream(let action, let sourceText) = effect else { return }
        startStreaming(action: action, sourceText: sourceText)
    }

    func backToActions() {
        if state.reduce(.backToActions) == .cancelStream {
            streamTask?.cancel()
            streamTask = nil
        }
    }

    private func startStreaming(action: AIQuickAction, sourceText: String) {
        streamTask?.cancel()
        let messages = AIQuickActionCatalog.buildMessages(action: action, selectedText: sourceText)
        let client = modelClient
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let cfg = self.app.modelConfiguration else {
                self.state.reduce(.streamFailed(
                    message: NSLocalizedString("尚未配置模型 API Key，请前往「设置 › 模型配置」完成配置后再试", comment: ""),
                    needsModelSetup: true
                ))
                return
            }
            let apiKey: String
            do {
                guard let key = try await self.app.readModelCredential(account: cfg.credentialRef), !key.isEmpty else {
                    self.state.reduce(.streamFailed(
                        message: NSLocalizedString("尚未配置模型 API Key，请前往「设置 › 模型配置」完成配置后再试", comment: ""),
                        needsModelSetup: true
                    ))
                    return
                }
                apiKey = key
            } catch {
                guard !Task.isCancelled else { return }
                self.state.reduce(.streamFailed(
                    message: NSLocalizedString("无法读取模型 API Key，请在「设置 › 模型配置」中重新保存后再试", comment: ""),
                    needsModelSetup: true
                ))
                return
            }

            let launchConfig = RuntimeLaunchConfig(
                baseURL: cfg.baseURL.absoluteString,
                model: cfg.modelName,
                apiKey: apiKey,
                reasoningEffort: cfg.reasoningEffort
            )

            do {
                let completion = try await client.streamText(
                    config: launchConfig,
                    systemPrompt: messages.system,
                    userPrompt: messages.user
                ) { [weak self] chunk in
                    Task { @MainActor in
                        self?.state.reduce(.streamDelta(chunk))
                    }
                }
                guard !Task.isCancelled else { return }
                self.state.reduce(.streamCompleted(completion.text))
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let message = NativeModelError.userMessage(for: error, redacting: apiKey)
                let needsSetup: Bool = {
                    if let modelError = error as? NativeModelError {
                        return [.authentication, .invalidURL, .modelNotFound].contains(modelError.failureReasonCategory)
                    }
                    return false
                }()
                self.state.reduce(.streamFailed(message: message, needsModelSetup: needsSetup))
            }
        }
    }

    func performResultOperation(_ operation: AIQuickActionResultOperation) {
        guard case .completed(let action, let resultText) = state.phase else { return }
        switch operation {
        case .copy:
            _ = ClipboardAccess.copyText(resultText)
            hide()

        case .continueInChat:
            let handoff = AIQuickActionCatalog.buildConversationHandoffPrompt(
                action: action,
                selectedText: state.sourceText,
                resultText: resultText
            )
            hide()
            onContinueInChat(handoff)

        case .replace, .insertBelow:
            let prep = pasteTarget.prepare()
            switch prep {
            case .accessibilityRequired:
                state.statusBanner = NSLocalizedString("需要辅助功能权限才能自动回填，请授权或点击「复制结果」", comment: "")
                return
            case .noInputFocus, .unavailable:
                state.statusBanner = NSLocalizedString("原窗口焦点不可编辑，请点击「复制结果」手动粘贴", comment: "")
                return
            case .posted:
                break
            }
            state.reduce(.beginWriteBack(operation))
            let mode: TextSelectionCapture.WriteBackMode = operation == .replace ? .replace : .insertBelow
            let target = pasteTarget
            let original = state.sourceText
            suppressBlurDismiss = true
            hide()
            writeBackTask?.cancel()
            writeBackTask = Task { @MainActor [weak self] in
                let result = await TextSelectionCapture.writeBack(
                    resultText,
                    mode: mode,
                    originalSelection: original,
                    to: target
                )
                guard let self, !Task.isCancelled else { return }
                self.suppressBlurDismiss = false
                if result != .posted {
                    _ = ClipboardAccess.copyText(resultText)
                }
            }
        }
    }

    func openModelSettings() {
        hide()
        app.openSettings(.model)
    }

    func openPermissionSettings() {
        hide()
        app.openSettings(.permissions)
    }

    func openQuickActionsSettings() {
        hide()
        app.openSettings(.agent(.quickActions))
    }
}

private struct AIQuickActionsView: View {
    @Bindable var controller: AIQuickActionsController
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredActionID: String?

    private var brandAccent: Color {
        BrandTheme.shared.color.color(for: scheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            divider
            sourceContextBar
            bannersSection
            mainContent
            divider
            footerBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var headerBar: some View {
        HStack(spacing: 10) {
            if case .selectingAction = controller.state.phase {
                Image(mingCute: "sparkles", size: 18)
                    .foregroundStyle(brandAccent)
                    .frame(width: 24, height: 24)
                LauncherSearchField(
                    text: $controller.query,
                    fontSize: 15,
                    textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                    accessibilityLabel: NSLocalizedString("搜索 AI 快捷动作", comment: ""),
                    placeholder: NSLocalizedString("搜索快捷动作（支持关键词或拼音）", comment: ""),
                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                    backspaceOnEmpty: { false },
                    move: { controller.moveSelection($0) },
                    submit: { _ in controller.submitSearchSelection() },
                    shortcuts: controller.shortcutPreferences,
                    shortcutScope: "launcher",
                    automaticallyFocus: !controller.isShowingManualInput
                )
                .frame(maxWidth: .infinity)
                .frame(height: 26)
            } else {
                Button {
                    controller.backToActions()
                } label: {
                    HStack(spacing: 4) {
                        Image(mingCute: "chevron.left", size: 14)
                        Text(NSLocalizedString("返回", comment: ""))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(ThemeColor.kBackgroundNeutral)
                    )
                }
                .buttonStyle(.pressless)

                if let action = controller.state.activeAction {
                    HStack(spacing: 6) {
                        Image(mingCute: AIQuickActionCatalog.sanitizedIcon(action.icon), size: 15)
                            .foregroundStyle(brandAccent)
                        Text(action.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if controller.state.isStreaming {
                    ProgressView()
                        .controlSize(.small)
                    Button {
                        controller.handleEscape()
                    } label: {
                        HStack(spacing: 4) {
                            Image(mingCute: "stop.fill", size: 11)
                            Text(NSLocalizedString("停止", comment: ""))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(ThemeColor.kTextNegative)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(ThemeColor.kBackgroundNeutral)
                        )
                    }
                    .buttonStyle(.pressless)
                } else {
                    Button {
                        controller.regenerate()
                    } label: {
                        HStack(spacing: 4) {
                            Image(mingCute: "arrow.clockwise", size: 12)
                            Text(NSLocalizedString("重新生成", comment: ""))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(ThemeColor.kBackgroundNeutral)
                        )
                    }
                    .buttonStyle(.pressless)
                }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .contentShape(Rectangle())
        .compatibleWindowDrag()
    }

    private var divider: some View {
        Rectangle()
            .fill(ThemeColor.kBorder)
            .frame(height: LauncherLayout.dividerHeight)
            .padding(.horizontal, 18)
    }

    @ViewBuilder
    private var sourceContextBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let appName = controller.state.sourceAppName, !appName.isEmpty {
                    Text(appName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(ThemeColor.kBackgroundNeutral)
                        )
                }
                Text(controller.state.isEditableTarget
                     ? NSLocalizedString("可回填替换", comment: "")
                     : NSLocalizedString("只读选区（复制模式）", comment: ""))
                    .font(.system(size: 11.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                Spacer(minLength: 8)
                if !controller.state.hasSourceText, controller.canAttemptClipboardFallback {
                    Button {
                        controller.triggerClipboardFallbackNow()
                    } label: {
                        Text(controller.isCapturingFallback
                             ? NSLocalizedString("读取中…", comment: "")
                             : NSLocalizedString("临时复制读取选区", comment: ""))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(brandAccent)
                    }
                    .buttonStyle(.pressless)
                    .disabled(controller.isCapturingFallback)
                }
                Button {
                    controller.isShowingManualInput.toggle()
                } label: {
                    Text(controller.isShowingManualInput
                         ? NSLocalizedString("收起输入", comment: "")
                         : (controller.state.hasSourceText
                            ? NSLocalizedString("编辑原文", comment: "")
                            : NSLocalizedString("手动输入", comment: "")))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtle)
                }
                .buttonStyle(.pressless)
            }

            if controller.isShowingManualInput {
                TextEditor(text: Binding(
                    get: { controller.state.sourceText },
                    set: { controller.updateManualSourceText($0) }
                ))
                .font(.system(size: 13))
                .foregroundStyle(ThemeColor.kText)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 68)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ThemeColor.kBackgroundNeutral)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(ThemeColor.kBorder, lineWidth: 0.75)
                )
            } else if controller.state.hasSourceText {
                Text(controller.state.trimmedSourceText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var bannersSection: some View {
        VStack(spacing: 6) {
            if !controller.state.accessibilityAuthorized {
                bannerRow(
                    icon: "warning",
                    tint: ThemeColor.kWarning,
                    text: NSLocalizedString("未授予辅助功能权限，无法自动读取选区或原位回填，你仍可手动输入文本", comment: ""),
                    buttonTitle: NSLocalizedString("前往系统权限", comment: ""),
                    action: { controller.openPermissionSettings() }
                )
            }
            if !controller.state.isModelConfigured {
                bannerRow(
                    icon: "warning",
                    tint: ThemeColor.kWarning,
                    text: NSLocalizedString("尚未配置模型 API Key，请先配置模型后再执行 AI 快捷动作", comment: ""),
                    buttonTitle: NSLocalizedString("前往模型配置", comment: ""),
                    action: { controller.openModelSettings() }
                )
            }
            if let status = controller.state.statusBanner, !status.isEmpty {
                bannerRow(
                    icon: "info.circle",
                    tint: ThemeColor.kTextSubtle,
                    text: status,
                    buttonTitle: nil,
                    action: nil
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, (controller.state.accessibilityAuthorized && controller.state.isModelConfigured && controller.state.statusBanner == nil) ? 0 : 6)
    }

    private func bannerRow(
        icon: String,
        tint: ThemeColor,
        text: String,
        buttonTitle: String?,
        action: (() -> Void)?
    ) -> some View {
        HStack(spacing: 8) {
            Image(mingCute: icon, size: 14)
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(ThemeColor.kText)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let buttonTitle, let action {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(brandAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(ThemeColor.kBackgroundNeutral)
                        )
                }
                .buttonStyle(.pressless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ThemeColor.kBackgroundNeutral)
        )
    }

    @ViewBuilder
    private var mainContent: some View {
        switch controller.state.phase {
        case .selectingAction:
            actionListView
        case .streaming(_, let partial):
            resultStreamView(text: partial, isStreaming: true)
        case .completed(_, let result):
            resultStreamView(text: result, isStreaming: false)
        case .applyingWriteBack(_, let result, _):
            resultStreamView(text: result, isStreaming: false)
        case .failed(_, let message, let needsModelSetup):
            errorStateView(message: message, needsModelSetup: needsModelSetup)
        }
    }

    @ViewBuilder
    private var actionListView: some View {
        let actions = controller.filteredActions
        if actions.isEmpty {
            VStack(spacing: 8) {
                Text(NSLocalizedString("没有匹配的快捷动作", comment: ""))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ThemeColor.kText)
                Text(NSLocalizedString("尝试换个关键词或拼音，或在设置中新建自定义动作", comment: ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                            actionRow(action, isSelected: index == controller.selectedIndex)
                                .id(action.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .onChange(of: controller.selectedIndex) { _, next in
                    if actions.indices.contains(next) {
                        proxy.scrollTo(actions[next].id, anchor: .center)
                    }
                }
            }
        }
    }

    private func actionRow(_ action: AIQuickAction, isSelected: Bool) -> some View {
        let hovered = hoveredActionID == action.id
        return Button {
            controller.runAction(action)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? brandAccent.opacity(0.18) : ThemeColor.kBackgroundNeutral.color(for: scheme))
                        .frame(width: 28, height: 28)
                    Image(mingCute: AIQuickActionCatalog.sanitizedIcon(action.icon), size: 15)
                        .foregroundStyle(isSelected ? brandAccent : ThemeColor.kIconSubtle.color(for: scheme))
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(action.title)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(ThemeColor.kText)
                            .lineLimit(1)
                        if !action.isBuiltIn {
                            Text(NSLocalizedString("自定义", comment: ""))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule().fill(ThemeColor.kBackgroundNeutral)
                                )
                        }
                    }
                    if !action.subtitle.isEmpty {
                        Text(action.subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtlest)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Text("⏎")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ThemeColor.kTextSubtlest)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected
                          ? ThemeColor.kBackgroundSelected.color(for: scheme)
                          : (hovered ? ThemeColor.kInteractionHover.color(for: scheme) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressless)
        .onHover { isHovering in
            hoveredActionID = isHovering ? action.id : (hoveredActionID == action.id ? nil : hoveredActionID)
        }
    }

    @ViewBuilder
    private func resultStreamView(text: String, isStreaming: Bool) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    if text.isEmpty && isStreaming {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(NSLocalizedString("正在生成结果…", comment: ""))
                                .font(.system(size: 13))
                                .foregroundStyle(ThemeColor.kTextSubtlest)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(text)
                            .font(.system(size: 13.5))
                            .foregroundStyle(ThemeColor.kText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !isStreaming {
                HStack(spacing: 8) {
                    ForEach(controller.state.availableOperations) { op in
                        let isPrimary = op == controller.state.primaryOperation
                        Button {
                            controller.performResultOperation(op)
                        } label: {
                            HStack(spacing: 5) {
                                Image(mingCute: op.icon, size: 13)
                                Text(NSLocalizedString(op.title, comment: ""))
                                    .font(.system(size: 12.5, weight: isPrimary ? .semibold : .medium))
                                if isPrimary {
                                    Text("⏎")
                                        .font(.system(size: 11))
                                        .opacity(0.85)
                                }
                            }
                            .foregroundStyle(isPrimary ? BrandTheme.shared.color.foreground(for: scheme) : ThemeColor.kText.color(for: scheme))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isPrimary ? brandAccent : ThemeColor.kBackgroundNeutral.color(for: scheme))
                            )
                        }
                        .buttonStyle(.pressless)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }
        }
    }

    private func errorStateView(message: String, needsModelSetup: Bool) -> some View {
        VStack(spacing: 12) {
            Image(mingCute: "warning", size: 22)
                .foregroundStyle(ThemeColor.kTextNegative)
            Text(message)
                .font(.system(size: 13.5))
                .foregroundStyle(ThemeColor.kText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 10) {
                if needsModelSetup {
                    Button {
                        controller.openModelSettings()
                    } label: {
                        Text(NSLocalizedString("前往模型配置", comment: ""))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(BrandTheme.shared.color.foreground(for: scheme))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(brandAccent)
                            )
                    }
                    .buttonStyle(.pressless)
                }
                Button {
                    controller.regenerate()
                } label: {
                    Text(NSLocalizedString("重试", comment: ""))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(ThemeColor.kText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(ThemeColor.kBackgroundNeutral)
                        )
                }
                .buttonStyle(.pressless)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Text(footerHintText)
                .font(.system(size: 11.5))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button {
                controller.openQuickActionsSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(mingCute: "gearshape", size: 12)
                    Text(NSLocalizedString("管理动作", comment: ""))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(ThemeColor.kTextSubtle)
            }
            .buttonStyle(.pressless)
        }
        .padding(.horizontal, 18)
        .frame(height: 36)
    }

    private var footerHintText: String {
        switch controller.state.phase {
        case .selectingAction:
            return NSLocalizedString("↑↓ 选择 · ⏎ 执行 · Esc 关闭", comment: "")
        case .streaming:
            return NSLocalizedString("正在流式生成 · Esc 取消", comment: "")
        case .completed:
            return controller.state.isEditableTarget
                ? NSLocalizedString("⏎ 替换选中文本 · ⌘C 复制 · ⌘⏎ 转入对话 · Esc 返回", comment: "")
                : NSLocalizedString("⏎ 复制结果 · ⌘⏎ 转入对话 · ⌘R 重新生成 · Esc 返回", comment: "")
        case .failed:
            return NSLocalizedString("⏎ 重试 · Esc 返回", comment: "")
        case .applyingWriteBack:
            return NSLocalizedString("正在回填文本…", comment: "")
        }
    }
}
