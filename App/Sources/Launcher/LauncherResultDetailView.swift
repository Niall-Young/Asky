import AppKit
import Contracts
import DirectActions
import SwiftUI
import Theme
import ToolService

/// Right-hand preview and metadata pane for secondary split launcher views.
struct LauncherResultDetailView: View {
    let model: LauncherModel
    let result: SearchResult

    @State private var loadedFile: LoadedFile?
    @State private var loadedIcon: LoadedIcon?

    private struct LoadedFile {
        let path: String
        let detail: LauncherFileDetail
    }

    private struct LoadedIcon {
        let request: LauncherArtworkRequest
        let image: NSImage
    }

    private var fileBackedPath: String? {
        if result.source == .app { return result.target.identifier }
        if result.source == .file, result.target.kind != LauncherModel.fileSearchKind {
            return result.target.identifier
        }
        if result.target.kind == "launcher-alias", result.primaryAction == .open {
            return result.target.identifier
        }
        return nil
    }

    private var fileDetail: LauncherFileDetail? {
        guard let path = fileBackedPath else { return nil }
        if let loadedFile, loadedFile.path == path { return loadedFile.detail }
        return ToolService.cachedLauncherFileDetail(at: path)
    }

    private var largeIconRequest: LauncherArtworkRequest? {
        if fileBackedPath != nil { return nil }
        if result.source == .shortcut {
            return .application(bundleID: "com.apple.shortcuts")
        }
        if result.target.kind == "launcher-alias", case .runShortcut = result.primaryAction {
            return .application(bundleID: "com.apple.shortcuts")
        }
        if let quicklink = model.quicklink(for: result) {
            if let appPath = quicklink.normalizedApplicationPath {
                return .file(path: appPath)
            }
            if quicklink.targetKind == .localPath, !quicklink.supportsQuery,
               let resolved = try? quicklink.resolve().get() {
                return .file(path: resolved.displayTarget)
            }
            if let resolved = try? quicklink.resolve().get(), resolved.kind != .localPath {
                return .browser(resolved.url)
            }
            return nil
        }
        if result.source == .chromeTab {
            return .application(bundleID: "com.google.Chrome")
        }
        if result.source == .bookmark || result.source == .link {
            if case .openURL(let url) = result.primaryAction { return .browser(url) }
            if let url = URL(string: result.subtitle), url.scheme != nil { return .browser(url) }
        }
        if result.source == .keyword, let keyword = model.keyword(for: result),
           CommandIcon.Brand(rawValue: keyword) == nil,
           case .openURL(let url) = result.primaryAction {
            return .browser(url)
        }
        return nil
    }

    private var largeIcon: NSImage? {
        guard let request = largeIconRequest else { return nil }
        if let loadedIcon, loadedIcon.request == request { return loadedIcon.image }
        return ToolService.cachedLauncherLargeIcon(for: request)
            ?? ToolService.cachedLauncherPresentation(for: request)?.icon
    }

    var body: some View {
        VStack(spacing: 20) {
            previewStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(height: 1)
                .padding(.horizontal, GlassWindowLayout.contentInset)
            metadataSection
                .lineLimit(1)
        }
        .padding(.vertical, GlassWindowLayout.contentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: fileBackedPath) {
            guard let path = fileBackedPath else { loadedFile = nil; return }
            if let cached = ToolService.cachedLauncherFileDetail(at: path) {
                loadedFile = LoadedFile(path: path, detail: cached)
                return
            }
            let detail = await ToolService.loadLauncherFileDetail(at: path)
            guard !Task.isCancelled, let detail else { return }
            loadedFile = LoadedFile(path: path, detail: detail)
        }
        .task(id: largeIconRequest) {
            guard let request = largeIconRequest else { loadedIcon = nil; return }
            if let cached = ToolService.cachedLauncherLargeIcon(for: request) {
                loadedIcon = LoadedIcon(request: request, image: cached)
                return
            }
            let icon = await ToolService.loadLauncherLargeIcon(for: request)
            guard !Task.isCancelled, let icon else { return }
            loadedIcon = LoadedIcon(request: request, image: icon)
        }
    }

    // MARK: - Top Preview Stage

    @ViewBuilder
    private var previewStage: some View {
        if let path = fileBackedPath {
            filePreviewStage(path: path)
        } else if result.target.kind == "calculator-history" {
            calculatorHistoryPreviewStage
        } else if result.source == .shortcut || isShortcutAlias {
            shortcutPreviewStage
        } else if let quicklink = model.quicklink(for: result) {
            quicklinkPreviewStage(quicklink)
        } else if result.source == .chromeTab || result.source == .bookmark || result.source == .link {
            browserPreviewStage
        } else {
            commandPreviewStage
        }
    }

    @ViewBuilder
    private func filePreviewStage(path: String) -> some View {
        if let cgImage = fileDetail?.imageThumbnail {
            Image(decorative: cgImage, scale: 1)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, GlassWindowLayout.contentInset)
        } else if let excerpt = fileDetail?.textExcerpt {
            LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
                Text(excerpt)
                    .font(fileDetail?.isMonospacedExcerpt == true
                        ? .system(size: 12.5, design: .monospaced)
                        : .system(size: 14))
                    .foregroundStyle(ThemeColor.kText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
            }
        } else if let icon = fileDetail?.largeIcon
            ?? ToolService.cachedLauncherPresentation(for: .file(path: path, includeType: result.source == .file))?.icon
            ?? ToolService.cachedLauncherPresentation(for: .file(path: path))?.icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: 136, maxHeight: 136)
                .padding(.horizontal, GlassWindowLayout.contentInset)
        } else {
            Color.clear
        }
    }

    private var calculatorHistoryPreviewStage: some View {
        let parsed = calculatorParts
        return VStack(spacing: 12) {
            Text(parsed.expression)
                .font(.system(size: 16))
                .foregroundStyle(ThemeColor.kTextSubtle)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .textSelection(.enabled)
            Text(parsed.result)
                .font(.system(size: 32, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(ThemeColor.kText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .textSelection(.enabled)
            if let equation = parsed.equation, equation != "\(parsed.expression) = \(parsed.result)" {
                Text(equation)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }

    private var shortcutPreviewStage: some View {
        VStack(spacing: 14) {
            if let icon = largeIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 104, height: 104)
            } else {
                LauncherFunctionIcon(kind: .shortcuts)
                    .scaleEffect(2.4)
                    .frame(width: 64, height: 64)
            }
            Text(shortcutDisplayName)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .textSelection(.enabled)
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }

    private func quicklinkPreviewStage(_ quicklink: Quicklink) -> some View {
        VStack(spacing: 14) {
            if let icon = largeIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 88, height: 88)
            } else {
                LauncherFunctionIcon(kind: quicklink.targetKind == .localPath ? .files : .quickLinks)
                    .scaleEffect(2.4)
                    .frame(width: 60, height: 60)
            }
            if !result.subtitle.isEmpty {
                Text(result.subtitle)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }

    private var browserPreviewStage: some View {
        VStack(spacing: 12) {
            if let icon = largeIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 84, height: 84)
            } else {
                LauncherFunctionIcon(kind: result.source == .chromeTab ? .tabs : result.source == .bookmark ? .bookmark : .link)
                    .scaleEffect(2.4)
                    .frame(width: 60, height: 60)
            }
            Text(result.title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .textSelection(.enabled)
            if !result.subtitle.isEmpty {
                Text(result.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }

    private var commandPreviewStage: some View {
        VStack(spacing: 14) {
            if let keyword = model.keyword(for: result), CommandIcon.Brand(rawValue: keyword) != nil {
                CommandIcon(keyword: keyword)
                    .scaleEffect(2.4)
                    .frame(width: 60, height: 60)
            } else if let icon = largeIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 88, height: 88)
            } else if result.target.kind == "search-command" {
                LauncherFunctionIcon(kind: .searchCommand(result.target.identifier))
                    .scaleEffect(2.4)
                    .frame(width: 60, height: 60)
            } else {
                LauncherFunctionIcon(kind: .link)
                    .scaleEffect(2.4)
                    .frame(width: 60, height: 60)
            }
            Text(result.title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ThemeColor.kText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if !result.subtitle.isEmpty {
                Text(result.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
    }

    // MARK: - Bottom Metadata Section

    @ViewBuilder
    private var metadataSection: some View {
        if let path = fileBackedPath {
            fileMetadata(path: path)
        } else if result.target.kind == "calculator-history" {
            calculatorHistoryMetadata
        } else if result.source == .shortcut || isShortcutAlias {
            shortcutMetadata
        } else if let quicklink = model.quicklink(for: result) {
            quicklinkMetadata(quicklink)
        } else if result.source == .chromeTab || result.source == .bookmark || result.source == .link {
            browserMetadata
        } else {
            commandMetadata
        }
    }

    @ViewBuilder
    private func fileMetadata(path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let displayName = fileDetail?.name ?? url.lastPathComponent
        let wherePath = fileDetail?.parentDisplayPath
            ?? (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let isApp = result.source == .app || (fileDetail?.isPackage == true && url.pathExtension.lowercased() == "app")
        let kindText = fileDetail?.kindDescription
            ?? L10n.text(isApp ? "应用" : "文件", table: .launcher)

        if isApp {
            PreviewInformation(
                .init(L10n.text("名称")) {
                    Text(result.source == .app ? result.title : displayName)
                        .fileNameLineLimit(1)
                },
                .init(L10n.text("位置", table: .launcher)) {
                    Text(wherePath)
                        .fileNameLineLimit(1)
                },
                .init(L10n.text("类型")) {
                    Text(kindText)
                },
                fileDetail?.appVersion.map { version in
                    .init(L10n.text("版本", table: .launcher)) { Text(version) }
                } ?? model.configuredAlias(for: result).map { alias in
                    .init(L10n.text("别名", table: .launcher)) { Text(alias) }
                },
                fileDetail?.modifiedAt.map { date in
                    .init(L10n.text("修改时间", table: .launcher)) {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    }
                }
            )
        } else {
            let sizeText = formattedFileSize
            PreviewInformation(
                .init(L10n.text("名称")) {
                    Text(displayName)
                        .fileNameLineLimit(1)
                },
                .init(L10n.text("位置", table: .launcher)) {
                    Text(wherePath)
                        .fileNameLineLimit(1)
                },
                .init(L10n.text("类型")) {
                    Text(kindText)
                },
                sizeText.map { text in
                    .init(L10n.text("大小", table: .launcher)) { Text(text) }
                } ?? fileDetail?.createdAt.map { date in
                    .init(L10n.text("创建时间", table: .launcher)) {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    }
                },
                fileDetail?.modifiedAt.map { date in
                    .init(L10n.text("修改时间", table: .launcher)) {
                        Text(date, format: .dateTime.year().month().day().hour().minute())
                    }
                }
            )
        }
    }

    private var formattedFileSize: String? {
        guard let bytes = fileDetail?.byteSize else { return fileDetail?.pixelDimensions }
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        if let dims = fileDetail?.pixelDimensions {
            return "\(dims) · \(formatted)"
        }
        return formatted
    }

    private var calculatorHistoryMetadata: some View {
        let parsed = calculatorParts
        return PreviewInformation(
            .init(L10n.text("表达式", table: .launcher)) {
                Text(parsed.expression)
            },
            .init(L10n.text("结果", table: .launcher)) {
                Text(parsed.result).monospacedDigit()
            },
            .init(L10n.text("类型")) {
                Text(L10n.text(parsed.equation == nil ? "计算" : "单位换算", table: .launcher))
            },
            parsed.createdAt.map { date in
                .init(L10n.text("记录时间", table: .launcher)) {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                }
            }
        )
    }

    private var shortcutMetadata: some View {
        PreviewInformation(
            .init(L10n.text("名称")) {
                Text(shortcutDisplayName)
            },
            model.configuredAlias(for: result).map { alias in
                .init(L10n.text("别名", table: .launcher)) { Text(alias) }
            },
            .init(L10n.text("类型")) {
                Text(L10n.text("快捷指令", table: .launcher))
            },
            .init(L10n.text("来源")) {
                Text(L10n.text("快捷指令", table: .launcher))
            }
        )
    }

    private func quicklinkMetadata(_ quicklink: Quicklink) -> some View {
        PreviewInformation(
            .init(L10n.text("名称")) {
                Text(quicklink.name)
            },
            quicklink.normalizedKeyword.map { kw in
                .init(L10n.text("关键词")) { Text(kw) }
            },
            .init(L10n.text("类型")) {
                Text(L10n.text("快速链接", table: .launcher))
            },
            quicklink.normalizedApplicationPath.map { appPath in
                .init(L10n.text("打开方式", table: .launcher)) {
                    Text(URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent)
                        .fileNameLineLimit(1)
                }
            },
            !result.subtitle.isEmpty ? .init(L10n.text("目标", table: .launcher)) {
                Text(result.subtitle)
                    .fileNameLineLimit(1)
            } : nil
        )
    }

    private var browserMetadata: some View {
        let host = URL(string: result.subtitle)?.host.flatMap { $0.isEmpty ? nil : $0 }
        let typeText: String = switch result.source {
        case .chromeTab: L10n.text("标签页", table: .launcher)
        case .bookmark: L10n.text("书签", table: .launcher)
        default: L10n.text("链接", table: .launcher)
        }
        return PreviewInformation(
            .init(L10n.text("名称")) {
                Text(result.title)
            },
            host.map { value in
                .init(L10n.text("域名", table: .launcher)) { Text(value) }
            },
            .init(L10n.text("类型")) {
                Text(typeText)
            },
            !result.subtitle.isEmpty ? .init(L10n.text("链接", table: .launcher)) {
                Text(result.subtitle)
                    .fileNameLineLimit(1)
            } : nil
        )
    }

    private var commandMetadata: some View {
        PreviewInformation(
            .init(L10n.text("名称")) {
                Text(result.title)
            },
            model.keyword(for: result).map { kw in
                .init(L10n.text("关键词")) { Text(kw) }
            },
            .init(L10n.text("类型")) {
                Text(L10n.text("命令", table: .launcher))
            },
            !result.subtitle.isEmpty ? .init(L10n.text("目标", table: .launcher)) {
                Text(result.subtitle)
                    .fileNameLineLimit(1)
            } : nil
        )
    }

    // MARK: - Helpers

    private var isShortcutAlias: Bool {
        if result.target.kind == "launcher-alias", case .runShortcut = result.primaryAction {
            return true
        }
        return false
    }

    private var shortcutDisplayName: String {
        if isShortcutAlias, !result.subtitle.isEmpty {
            return result.subtitle
        }
        return result.title
    }

    private var calculatorParts: (expression: String, result: String, equation: String?, createdAt: Date?) {
        if let record = model.calculatorHistoryRecord(for: result) {
            return (record.expression, record.result, record.equation, record.createdAt)
        }
        let parts = result.title.components(separatedBy: " = ")
        if parts.count >= 2 {
            let rhs = parts.last ?? ""
            let lhs = parts.dropLast().joined(separator: " = ")
            return (lhs, rhs, nil, nil)
        }
        if case .copy(let copied) = result.primaryAction {
            return (result.title, copied, nil, nil)
        }
        return (result.title, "", nil, nil)
    }
}
