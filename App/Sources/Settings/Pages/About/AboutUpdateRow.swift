import SwiftUI
import Theme
import ToolService

struct AboutUpdateRow: View {
    let updater: AppUpdater
    let toast: SettingsToastModel
    @State private var feedbackID: UUID?

    private var current: String {
        #if DEBUG
        if updater.previewing, updater.status != .checking { return "0.4.9" }
        #endif
        return ToolService.currentAppVersion
    }

    private func target(_ status: AppUpdater.Status) -> String? {
        switch status {
        case .downloading(let version, _): version
        case .ready(let staged): staged.release.version
        #if DEBUG
        case .previewReady: "0.5.0"
        #endif
        default: nil
        }
    }

    var body: some View {
        DSActivitySnapshot(value: updater.status, busy: updater.isBusy, fallback: .idle) { sample, visible in
            row(sample).dsActivityFade(visible)
        }
        .onChange(of: updater.status) { _, status in
            switch status {
            case .upToDate: feedbackID = toast.showSuccess(L10n.text("已是最新版本"))
            case .failed(let message): feedbackID = toast.showError(message)
            default: break
            }
        }
    }

    private func row(_ sample: AppUpdater.Status) -> some View {
        HStack(spacing: DSSpacing.sm) {
            DSLabel("v\(current)").dsTextStyle(.cellTitle)
                .accessibilityIdentifier("about-version")
            if let target = target(sample) {
                Image(mingCute: "arrow.right", size: DSSizing.glyph)
                    .foregroundStyle(DSColor.Icon.tertiary)
                    .accessibilityHidden(true)
                DSLabel("v\(target)").dsTextStyle(.cellTitle)
            }
            Spacer(minLength: 0)
            if case .downloading(_, let step) = sample {
                AboutUpdateProgressView(step: step)
            } else if sample == .installing {
                AboutUpdateProgressView(step: .unpacking)
            } else if sample.isReady {
                DSButton(title: L10n.text("重启并更新"), style: .primaryAccent) {
                    updater.restartToInstall()
                }
                .disabled(updater.isBusy).accessibilityIdentifier("about-restart")
            } else {
                DSButton(title: L10n.text("检查更新"), loading: updater.isBusy,
                         activityVisible: sample == .checking) {
                    if let feedbackID { toast.dismiss(id: feedbackID) }
                    #if DEBUG
                    if NSApp.currentEvent?.modifierFlags.contains(.option) == true {
                        updater.previewDownload()
                        return
                    }
                    #endif
                    updater.startCheck()
                }
                .accessibilityLabel(sample == .checking ? L10n.text("检查中…") : L10n.text("检查更新"))
                .accessibilityIdentifier("about-check")
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding)
        .frame(height: DSSizing.cellSingleHeight)
        .dsRowBoundary()
    }
}
