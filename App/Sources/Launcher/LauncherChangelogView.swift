import AppKit
import Carbon.HIToolbox
import SwiftUI
import Theme
import ToolService

/// State and keyboard handler for the in-Launcher single-page Release Notes viewer.
@MainActor @Observable
final class LauncherChangelogViewer {
    let requestedVersion: String?
    let fallbackToLatest: Bool
    let direct: Bool

    private(set) var notes: AppReleaseNotes?
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    @ObservationIgnored private var loadRevision: UInt64 = 0

    init(
        version: String?,
        fallbackToLatest: Bool = true,
        direct: Bool = false,
        initialNotes: AppReleaseNotes? = nil
    ) {
        let normalized = version.map(AppUpdate.normalizedVersion)
        self.requestedVersion = normalized?.isEmpty == false ? normalized : nil
        self.fallbackToLatest = fallbackToLatest
        self.direct = direct
        self.notes = initialNotes
    }

    var pageURL: URL {
        if let notes { return notes.pageURL }
        if let requestedVersion { return AppUpdate.releasePageURL(forVersion: requestedVersion) }
        return LauncherAppMenuCatalog.changelogURL
    }

    func load(using controller: AppChangelogController, forceRefresh: Bool = false) async {
        loadRevision &+= 1
        let revision = loadRevision
        if !forceRefresh, notes != nil { return }
        if !forceRefresh, let requestedVersion, let cached = controller.cachedNotes(forVersion: requestedVersion) {
            notes = cached
            errorMessage = nil
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let loaded = try await controller.loadNotes(
                forVersion: requestedVersion,
                fallbackToLatest: fallbackToLatest,
                ignoreCache: forceRefresh
            )
            guard revision == loadRevision, !Task.isCancelled else { return }
            notes = loaded
            isLoading = false
        } catch {
            guard revision == loadRevision, !Task.isCancelled, !AppUpdate.isCancellation(error) else { return }
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    func openInGitHub(model: LauncherModel) {
        if ToolService.openLauncherURL(pageURL) {
            model.onHide()
        } else {
            model.showToast(L10n.text("无法打开链接，请检查默认浏览器设置", table: .launcher), kind: .error)
        }
    }

    func handle(_ event: NSEvent, model: LauncherModel) -> Bool {
        guard event.type == .keyDown, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else {
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch Int(event.keyCode) {
        case kVK_Escape:
            if !event.isARepeat { model.closeForm() }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard modifiers == .command else { return false }
            if !event.isARepeat { openInGitHub(model: model) }
            return true
        default:
            return false
        }
    }
}

/// Trailing grey container shown inside an empty Launcher search bar after an app update.
/// Pressing Return with nothing selected (or clicking the pill) opens the changelog in-place.
struct LauncherUpdateChangelogBadge: View {
    let version: String
    let opensWithReturn: Bool
    let open: () -> Void
    let dismiss: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: open) {
            HStack(spacing: 8) {
                Image(mingCute: "sparkles", size: 14)
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                    .accessibilityHidden(true)
                Text(L10n.format("v%@ 更新日志", table: .launcher, version))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                    .lineLimit(1)
                if opensWithReturn {
                    LauncherActionKeyCap(value: "↵")
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, opensWithReturn ? 7 : 10)
            .frame(height: 32)
            .background(
                (isHovered ? ThemeColor.kBackgroundTagSelected : ThemeColor.kBackgroundTag).color(for: colorScheme),
                in: shape
            )
            .overlay(shape.strokeBorder(ThemeColor.kBorder.color(for: colorScheme), lineWidth: 1))
            .contentShape(shape)
        }
        .fixedSize()
        .buttonStyle(.pressless)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button(L10n.text("查看更新日志", table: .launcher), action: open)
            Button(L10n.text("不再提示此版本", table: .launcher), action: dismiss)
        }
        .accessibilityIdentifier("launcher-update-changelog-badge")
        .accessibilityLabel(L10n.format("v%@ 更新日志", table: .launcher, version))
        .help(
            opensWithReturn
                ? L10n.text("按回车查看更新日志", table: .launcher)
                : L10n.text("查看更新日志", table: .launcher)
        )
    }
}

/// Full-width single-page Markdown release notes viewer presented inside the Launcher shell.
struct LauncherChangelogView: View {
    let model: LauncherModel
    @Bindable var viewer: LauncherChangelogViewer
    @State private var reloadTrigger = 0
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                LauncherBackButton(action: model.closeForm)
                Spacer()
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.secondaryHeaderHeight)
            .background(WindowSnapDragArea(placement: .launcher))
            .contentShape(Rectangle())
            .zIndex(1)

            contentStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) {
            footer
        }
        .task(id: reloadTrigger) {
            await viewer.load(using: model.app.changelog, forceRefresh: reloadTrigger > 0)
        }
    }

    @ViewBuilder
    private var contentStage: some View {
        if let notes = viewer.notes {
            LauncherScrollView(
                headerHeight: LauncherLayout.secondaryHeaderHeight,
                footerHeight: LauncherLayout.actionBarHeight,
                continuousText: true
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    heroHeader(notes)
                    Rectangle()
                        .fill(ThemeColor.kBorder.color(for: colorScheme))
                        .frame(height: 1)
                        .padding(.vertical, 16)
                    if notes.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(L10n.text("当前版本暂无更新说明", table: .launcher))
                            .font(.system(size: 14))
                            .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 12)
                    } else {
                        ChatMarkdownView(text: notes.body, fileDirectory: model.app.store.root)
                            .environment(\.chatMarkdownSurface, .glass)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, LauncherLayout.actionBarHeight + 20)
            }
            .environment(\.openURL, OpenURLAction { url in
                guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
                return ToolService.openLauncherURL(url) ? .handled : .discarded
            })
        } else if viewer.isLoading {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L10n.text("正在加载更新日志", table: .launcher))
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
            }
            .padding(.top, LauncherLayout.secondaryHeaderHeight)
            .padding(.bottom, LauncherLayout.actionBarHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Text(viewer.errorMessage ?? L10n.text("无法加载更新日志", table: .launcher))
                    .font(.system(size: 14))
                    .foregroundStyle(ThemeColor.kTextSubtle.color(for: colorScheme))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button {
                    reloadTrigger += 1
                } label: {
                    LauncherActionLabel(title: "重试", shortcut: nil, tableName: "Localizable")
                }
                .buttonStyle(LauncherActionButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.top, LauncherLayout.secondaryHeaderHeight)
            .padding(.bottom, LauncherLayout.actionBarHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func heroHeader(_ notes: AppReleaseNotes) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image("AskyLogo")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: notes.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(ThemeColor.kText.color(for: colorScheme))
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    LauncherCommandTag(text: "v\(notes.version)")
                    if let publishedAt = notes.publishedAt {
                        Text(publishedAt, format: .dateTime.year().month().day())
                            .font(.system(size: 12))
                            .foregroundStyle(ThemeColor.kTextSubtlest.color(for: colorScheme))
                            .monospacedDigit()
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            LauncherAppMenuTriggerPlaceholder()
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                Button(action: model.closeForm) {
                    LauncherActionLabel(title: "返回", shortcut: "Esc", tableName: "Localizable")
                }
                Button {
                    viewer.openInGitHub(model: model)
                } label: {
                    LauncherActionLabel(title: "在 GitHub 查看", shortcut: "⌘ ↵", tableName: "Launcher")
                }
            }
            .buttonStyle(LauncherActionButtonStyle())
        }
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }
}
