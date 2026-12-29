import SwiftUI
import Theme
import ToolService

struct AboutUpdateRow: View {
    let updater: AppUpdater
    let toast: SettingsToastModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var action
    @State private var finished = false
    @State private var feedbackID: UUID?

    private var finishing: Bool { updater.status.isReady && !finished && !reduceMotion }

    private var current: String {
        #if DEBUG
        if updater.previewing, updater.status != .checking { return "0.4.9" }
        #endif
        return ToolService.currentAppVersion
    }

    private var target: String? {
        switch updater.status {
        case .downloading(let version, _): version
        case .ready(let staged): staged.release.version
        #if DEBUG
        case .previewReady: "0.5.0"
        #endif
        default: nil
        }
    }

    private var progress: AppUpdateProgress? {
        if case .downloading(_, let step) = updater.status { return step }
        if finishing || updater.status == .installing { return .unpacking }
        return nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: "v\(current)")
                .accessibilityIdentifier("about-version")
            if let target {
                Image(mingCute: "arrow.right", size: 14)
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .accessibilityHidden(true)
                Text(verbatim: "v\(target)")
            }
            Spacer(minLength: 0)
            if let progress {
                AboutUpdateProgressView(step: progress, finishing: finishing)
                    .matchedGeometryEffect(id: "action", in: action, anchor: .trailing)
            } else if updater.status.isReady {
                SettingsButton(L10n.text("重启并更新"), isProminent: true, horizontalPadding: 14) {
                    updater.restartToInstall()
                }
                .accessibilityIdentifier("about-restart")
                .matchedGeometryEffect(id: "action", in: action, anchor: .trailing)
            } else {
                SettingsButton(L10n.text("检查更新"), isLoading: updater.status == .checking,
                               indicatorOnlyWhenLoading: true, horizontalPadding: 14) {
                    if let feedbackID { toast.dismiss(id: feedbackID) }
                    #if DEBUG
                    if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                        updater.previewDownload()
                        return
                    }
                    #endif
                    updater.startCheck()
                }
                .accessibilityLabel(updater.status == .checking ? L10n.text("检查中…") : L10n.text("检查更新"))
                .accessibilityIdentifier("about-check")
                .matchedGeometryEffect(id: "action", in: action, anchor: .trailing)
            }
        }
        .font(.system(size: 14, weight: .medium).monospacedDigit())
        .foregroundStyle(ThemeColor.kText)
        .lineLimit(1)
        .animation(reduceMotion ? nil : .spring(response: 0.29, dampingFraction: 0.85), value: progress != nil)
        .onChange(of: updater.status) { _, status in
            switch status {
            case .upToDate: feedbackID = toast.showSuccess(L10n.text("已是最新版本"))
            case .failed(let message): feedbackID = toast.showError(message)
            default: break
            }
        }
        .task(id: updater.status.isReady) {
            guard updater.status.isReady else { finished = false; return }
            if !reduceMotion { try? await Task.sleep(for: .milliseconds(330)) }
            if !Task.isCancelled { finished = true }
        }
    }
}
