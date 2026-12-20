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

    private struct LoadedFile {
        let path: String
        let detail: LauncherFileDetail
    }

    private var fileBackedPath: String? {
        result.source == .file ? result.target.identifier : nil
    }

    private var fileDetail: LauncherFileDetail? {
        guard let path = fileBackedPath else { return nil }
        if let loadedFile, loadedFile.path == path { return loadedFile.detail }
        return ToolService.cachedLauncherFileDetail(at: path)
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
    }

    // MARK: - Top Preview Stage

    @ViewBuilder
    private var previewStage: some View {
        if let path = fileBackedPath {
            filePreviewStage(path: path)
        } else if let link = model.quicklink(for: result) {
            LauncherScrollView(topInset: GlassWindowLayout.contentInset, continuousText: true) {
                Text(verbatim: link.template)
                    .textStyle(.resultPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
            }
        } else if result.target.kind == "calculator-history" {
            calculatorHistoryPreviewStage
        } else if let entry = model.colorEntry(for: result) {
            ColorPreviewCard(color: entry.color.previewColor, text: result.title)
                .padding(.horizontal, GlassWindowLayout.contentInset)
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

    // MARK: - Bottom Metadata Section

    @ViewBuilder
    private var metadataSection: some View {
        if let path = fileBackedPath {
            fileMetadata(path: path)
        } else if let link = model.quicklink(for: result) {
            quicklinkMetadata(link)
        } else if result.target.kind == "calculator-history" {
            calculatorHistoryMetadata
        } else if let entry = model.colorEntry(for: result) {
            let preferred = model.app.preferences.screenColorFormat
            let formats = [preferred] + ScreenColorFormat.allCases.filter { $0 != preferred }
            PreviewInformation(rows: formats.map { format in
                .init(format.rawValue) {
                    Text(entry.color.formatted(format)).monospacedDigit().textSelection(.enabled)
                }
            } + [.init(L10n.text("记录时间", table: .launcher)) {
                Text(entry.date, format: .dateTime.year().month().day().hour().minute())
            }])
        }
    }

    private func quicklinkMetadata(_ link: Quicklink) -> some View {
        PreviewInformation(
            .init(L10n.text("名称")) { Text(verbatim: link.name).truncationMode(.middle).foregroundStyle(ThemeColor.kText) },
            link.tag.map { tag in
                .init(L10n.text("分类", table: .snippets)) { LauncherTagChip(text: tag) }
            },
            link.normalizedKeyword.map { keyword in
                .init(L10n.text("关键词")) { Text(verbatim: keyword).foregroundStyle(ThemeColor.kText) }
            },
            .init(L10n.text("打开方式", table: .commands)) {
                let appName = link.normalizedApplicationPath.map { URL(filePath: $0).deletingPathExtension().lastPathComponent }
                Text(appName ?? L10n.text("默认应用…", table: .commands))
                    .fileNameLineLimit(1)
                    .foregroundStyle(ThemeColor.kText)
            },
            model.app.preferences.quicklinkHotKeys?[link.id.uuidString].map { shortcut in
                .init(L10n.text("快捷键")) { LauncherActionKeyCap(value: shortcut.label) }
            }
        )
    }

    @ViewBuilder
    private func fileMetadata(path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let displayName = fileDetail?.name ?? url.lastPathComponent
        let wherePath = fileDetail?.parentDisplayPath
            ?? (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        let isApp = fileDetail?.isPackage == true && url.pathExtension.lowercased() == "app"
        let kindText = fileDetail?.kindDescription
            ?? L10n.text(isApp ? "应用" : "文件", table: .launcher)

        if isApp {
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
                fileDetail?.appVersion.map { version in
                    .init(L10n.text("版本", table: .launcher)) { Text(version) }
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
                Text(L10n.text(parsed.category.title, table: .launcher))
            },
            parsed.createdAt.map { date in
                .init(L10n.text("记录时间", table: .launcher)) {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                }
            }
        )
    }

    private var calculatorParts: (expression: String, result: String, equation: String?, createdAt: Date?, category: LauncherFilter) {
        if let record = model.calculatorHistoryRecord(for: result) {
            return (record.expression, record.result, record.equation, record.createdAt, record.launcherCategory)
        }
        let parts = result.title.components(separatedBy: " = ")
        if parts.count >= 2 {
            let rhs = parts.last ?? ""
            let lhs = parts.dropLast().joined(separator: " = ")
            return (lhs, rhs, nil, nil, .calculator)
        }
        if case .copy(let copied) = result.primaryAction {
            return (result.title, copied, nil, nil, .calculator)
        }
        return (result.title, "", nil, nil, .calculator)
    }
}
