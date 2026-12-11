import Foundation

/// How the selected text was obtained when opening AI Quick Actions.
public enum SelectionSource: String, Equatable, Sendable {
    case accessibility
    case clipboardFallback
    case manual
    case none
}

/// Structured reason when automatic text selection capture did not return text.
public enum SelectionFailureReason: Equatable, Sendable {
    case accessibilityPermissionRequired
    case noSelection
    case timeout
    case fallbackDisabled
}

/// Snapshot of captured text and frontmost-target editability for an AI Quick Actions session.
public struct CapturedSelection: Equatable, Sendable {
    public let text: String
    public let source: SelectionSource
    public let isEditableTarget: Bool
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let accessibilityAuthorized: Bool
    public let failureReason: SelectionFailureReason?

    public init(
        text: String,
        source: SelectionSource,
        isEditableTarget: Bool,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        accessibilityAuthorized: Bool = true,
        failureReason: SelectionFailureReason? = nil
    ) {
        self.text = text
        self.source = source
        self.isEditableTarget = isEditableTarget
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.accessibilityAuthorized = accessibilityAuthorized
        self.failureReason = failureReason
    }
}

/// Result-stage operations available after an AI Quick Action finishes streaming.
public enum AIQuickActionResultOperation: String, Equatable, Hashable, CaseIterable, Identifiable, Sendable {
    case replace
    case copy
    case insertBelow
    case continueInChat

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .replace: "替换选中文本"
        case .copy: "复制结果"
        case .insertBelow: "插入到下方"
        case .continueInChat: "转入对话继续"
        }
    }

    public var icon: String {
        switch self {
        case .replace: "return"
        case .copy: "doc.on.clipboard"
        case .insertBelow: "arrow.down.to.line"
        case .continueInChat: "bubble.left"
        }
    }
}

/// Lifecycle phase of the AI Quick Actions panel.
public enum AIQuickActionPhase: Equatable, Sendable {
    case selectingAction
    case streaming(action: AIQuickAction, partialText: String)
    case completed(action: AIQuickAction, resultText: String)
    case failed(action: AIQuickAction, message: String, needsModelSetup: Bool)
    case applyingWriteBack(action: AIQuickAction, resultText: String, operation: AIQuickActionResultOperation)
}

/// Side effect emitted by `AIQuickActionSessionState.reduce(_:)`.
public enum AIQuickActionEffect: Equatable, Sendable {
    case startStream(action: AIQuickAction, sourceText: String)
    case cancelStream
}

/// Inputs that drive `AIQuickActionSessionState`.
public enum AIQuickActionEvent: Equatable, Sendable {
    case selectionCaptured(CapturedSelection)
    case manualTextEdited(String)
    case modelConfiguredChanged(Bool)
    case startAction(AIQuickAction)
    case streamDelta(String)
    case streamCompleted(String)
    case streamFailed(message: String, needsModelSetup: Bool)
    case cancelStreaming
    case regenerate
    case backToActions
    case beginWriteBack(AIQuickActionResultOperation)
    case writeBackFinished(success: Bool, message: String?)
}

/// Pure, deterministic state machine governing selection capture, model streaming,
/// cancellation, error states, and editable/read-only write-back options.
public struct AIQuickActionSessionState: Equatable, Sendable {
    public var sourceText: String
    public var selectionSource: SelectionSource
    public var isEditableTarget: Bool
    public var sourceAppName: String?
    public var accessibilityAuthorized: Bool
    public var captureFailure: SelectionFailureReason?
    public var isModelConfigured: Bool
    public var phase: AIQuickActionPhase
    public var lastAction: AIQuickAction?
    public var statusBanner: String?

    public init(
        sourceText: String = "",
        selectionSource: SelectionSource = .none,
        isEditableTarget: Bool = false,
        sourceAppName: String? = nil,
        accessibilityAuthorized: Bool = true,
        captureFailure: SelectionFailureReason? = nil,
        isModelConfigured: Bool = false,
        phase: AIQuickActionPhase = .selectingAction,
        lastAction: AIQuickAction? = nil,
        statusBanner: String? = nil
    ) {
        self.sourceText = sourceText
        self.selectionSource = selectionSource
        self.isEditableTarget = isEditableTarget
        self.sourceAppName = sourceAppName
        self.accessibilityAuthorized = accessibilityAuthorized
        self.captureFailure = captureFailure
        self.isModelConfigured = isModelConfigured
        self.phase = phase
        self.lastAction = lastAction
        self.statusBanner = statusBanner
    }

    public var trimmedSourceText: String {
        sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasSourceText: Bool {
        !trimmedSourceText.isEmpty
    }

    /// Primary Return action: replaces selection for editable targets, degrades to Copy for read-only targets.
    public var primaryOperation: AIQuickActionResultOperation {
        isEditableTarget ? .replace : .copy
    }

    /// Ordered result operations surfaced in the result footer.
    public var availableOperations: [AIQuickActionResultOperation] {
        if isEditableTarget {
            return [.replace, .copy, .insertBelow, .continueInChat]
        }
        return [.copy, .continueInChat]
    }

    public var isStreaming: Bool {
        if case .streaming = phase { return true }
        return false
    }

    public var activeAction: AIQuickAction? {
        switch phase {
        case .selectingAction:
            return lastAction
        case .streaming(let action, _),
             .completed(let action, _),
             .failed(let action, _, _),
             .applyingWriteBack(let action, _, _):
            return action
        }
    }

    public var displayedOutputText: String {
        switch phase {
        case .streaming(_, let partial):
            return partial
        case .completed(_, let result):
            return result
        case .applyingWriteBack(_, let result, _):
            return result
        case .selectingAction, .failed:
            return ""
        }
    }

    @discardableResult
    public mutating func reduce(_ event: AIQuickActionEvent) -> AIQuickActionEffect? {
        switch event {
        case .selectionCaptured(let captured):
            sourceText = captured.text
            selectionSource = captured.source
            isEditableTarget = captured.isEditableTarget
            sourceAppName = captured.sourceAppName
            accessibilityAuthorized = captured.accessibilityAuthorized
            captureFailure = captured.failureReason
            statusBanner = nil
            return nil

        case .manualTextEdited(let text):
            sourceText = text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if selectionSource == .none {
                    selectionSource = .manual
                }
                captureFailure = nil
            }
            statusBanner = nil
            return nil

        case .modelConfiguredChanged(let configured):
            isModelConfigured = configured
            if configured, case .failed(_, _, true) = phase {
                phase = .selectingAction
            }
            return nil

        case .startAction(let action):
            statusBanner = nil
            lastAction = action
            guard hasSourceText else {
                statusBanner = "未检测到选中文本，请先在下方输入或粘贴需要处理的文字"
                return nil
            }
            guard isModelConfigured else {
                phase = .failed(
                    action: action,
                    message: "尚未配置模型 API Key，请前往「设置 › 模型配置」完成配置后再试",
                    needsModelSetup: true
                )
                return nil
            }
            phase = .streaming(action: action, partialText: "")
            return .startStream(action: action, sourceText: trimmedSourceText)

        case .streamDelta(let chunk):
            guard case .streaming(let action, let partial) = phase else { return nil }
            phase = .streaming(action: action, partialText: partial + chunk)
            return nil

        case .streamCompleted(let finalText):
            guard case .streaming(let action, let partial) = phase else { return nil }
            let resolved = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? partial : finalText
            if resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                phase = .failed(action: action, message: "AI 未能生成有效回复，请重试", needsModelSetup: false)
            } else {
                phase = .completed(action: action, resultText: resolved)
            }
            return nil

        case .streamFailed(let message, let needsModelSetup):
            let action = activeAction ?? AIQuickActionCatalog.builtIn[0]
            phase = .failed(action: action, message: message, needsModelSetup: needsModelSetup)
            return nil

        case .cancelStreaming:
            guard case .streaming = phase else { return nil }
            phase = .selectingAction
            statusBanner = "已取消生成"
            return .cancelStream

        case .regenerate:
            guard let action = activeAction else { return nil }
            return reduce(.startAction(action))

        case .backToActions:
            let wasStreaming = isStreaming
            phase = .selectingAction
            statusBanner = nil
            return wasStreaming ? .cancelStream : nil

        case .beginWriteBack(let operation):
            guard case .completed(let action, let result) = phase else { return nil }
            phase = .applyingWriteBack(action: action, resultText: result, operation: operation)
            statusBanner = nil
            return nil

        case .writeBackFinished(let success, let message):
            if case .applyingWriteBack(let action, let result, _) = phase {
                phase = .completed(action: action, resultText: result)
            }
            if !success, let message, !message.isEmpty {
                statusBanner = message
            } else if success, let message, !message.isEmpty {
                statusBanner = message
            }
            return nil
        }
    }
}
