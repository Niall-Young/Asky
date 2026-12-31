import AppKit
import ScreenshotCore
import SwiftUI
import ToolService

struct ScreenshotExtensionDescriptor: SettingsExtensionDescriptor {
    let id: SettingsExtensionID = .screenshot
    let titleKey = "截图"
    let subtitleKey = "区域、窗口与长图截图，支持标注、贴图、取字和 AI 联动"
    var iconAsset: String { id.sidebarTab.iconAsset }

    func searchItems(app: AppModel, hubBreadcrumb: String) -> [SettingsSearchItem] {
        [
            SettingsSearchItem(
                id: "screenshot-format",
                title: L10n.text("导出格式"),
                breadcrumb: title,
                iconAsset: iconAsset,
                keywords: ["screenshot", "png", "jpeg", "heic", "截图", "格式"],
                destination: .extensionModule(id, highlightID: "screenshot-format")
            ),
            SettingsSearchItem(
                id: "screenshot-folder",
                title: L10n.text("保存位置"),
                breadcrumb: title,
                iconAsset: iconAsset,
                keywords: ["screenshot", "folder", "save", "downloads", "保存", "文件夹", "下载"],
                destination: .extensionModule(id, highlightID: "screenshot-folder")
            ),
            SettingsSearchItem(
                id: "screenshot-preview",
                title: L10n.text("预览浮窗位置"),
                breadcrumb: title,
                iconAsset: iconAsset,
                keywords: ["screenshot", "preview", "overlay", "drag", "position", "corner", "off",
                           "预览", "浮窗", "拖拽", "位置", "角落", "关闭"],
                destination: .extensionModule(id, highlightID: "screenshot-preview")
            ),
        ]
    }
}

struct ScreenshotSettingsView: View {
    @Bindable var app: AppModel

    @State private var lastPreviewCorner: ScreenshotPreviewPosition = .bottomLeft

    private var previewEnabledBinding: Binding<Bool> {
        Binding(
            get: { app.preferences.screenshotPreviewPosition.isEnabled },
            set: { enabled in
                let current = app.preferences.screenshotPreviewPosition
                guard current.isEnabled != enabled else { return }
                if !enabled { lastPreviewCorner = current }
                app.preferences.screenshotPreviewPosition = enabled ? lastPreviewCorner : .off
            }
        )
    }

    private var active: Bool { app.preferences.screenshotEnabled }

    private var previewDismissOptions: [(Double, String)] {
        [
            (3.0, L10n.text("3 秒")),
            (6.0, L10n.text("6 秒")),
            (10.0, L10n.text("10 秒")),
            (0.0, L10n.text("保持显示")),
        ]
    }

    private var defaultActionOptions: [(ScreenshotDefaultAction, String)] {
        [
            (.copyOnly, L10n.text("仅复制到剪贴板")),
            (.saveOnly, L10n.text("仅保存到文件夹")),
            (.copyAndSave, L10n.text("复制并保存")),
        ]
    }

    var body: some View {
        let ids = ScreenshotCommand.allCommandIDs
        LauncherCatalogPage(app: app, tab: .screenshot, commands: ids) {
            DSFormCardBlock {
                FeatureSwitchRow(title: L10n.text("启用"), isOn: $app.preferences.screenshotEnabled)

                if active {
                    FeaturePermissionCell(permission: .screenRecording, toast: app.settingsToast)
                }
            }

            DSFormCardBlock(heading: L10n.text("保存与导出")) {
                DSCell(title: L10n.text("导出格式")) {
                    DSSelect(
                        selection: $app.preferences.screenshotExportFormat,
                        options: ScreenshotExportFormat.allCases.map { ($0, $0.displayName) }
                    )
                    .fixedSize()
                }
                .settingsHighlightTarget("screenshot-format", router: app.settingsRouter)

                DSCell(title: L10n.text("完成后默认动作")) {
                    DSSelect(
                        selection: $app.preferences.screenshotDefaultAction,
                        options: defaultActionOptions
                    )
                    .fixedSize()
                }

                DSCell(title: L10n.text("保存位置")) {
                    let directory = app.preferences.resolvedScreenshotSaveDirectory
                    FeatureDirectoryField(title: L10n.text("保存位置"), value: PathInputMode.display(directory),
                                          mode: .output(.downloadsDirectory)) { value in
                        let path = PathInputMode.absolute(value)
                        let isDefault = path == URL.downloadsDirectory.standardizedFileURL.path
                        app.preferences.screenshotSaveDirectoryPath = isDefault ? nil : path
                        app.settingsToast.showSuccess(isDefault ? L10n.text("已恢复默认") : L10n.text("已保存"))
                    }
                }
                .settingsHighlightTarget("screenshot-folder", router: app.settingsRouter)
            }
            .disabled(!active)

            DSFormCardBlock(heading: L10n.text("捕获与浮窗")) {
                FeatureSwitchRow(title: L10n.text("窗口截图保留阴影"), isOn: $app.preferences.screenshotIncludeWindowShadow)
                FeatureSwitchRow(title: L10n.text("截图包含鼠标指针"), isOn: $app.preferences.screenshotIncludeCursor)
                FeatureSwitchRow(title: L10n.text("截完显示可拖拽预览浮窗"), isOn: previewEnabledBinding)
                    .settingsHighlightTarget("screenshot-preview", router: app.settingsRouter)

                if app.preferences.screenshotPreviewPosition.isEnabled {
                    ScreenshotPreviewPositionSetting(selection: $app.preferences.screenshotPreviewPosition)

                    DSCell(title: L10n.text("预览浮窗停留时长")) {
                        DSSelect(
                            selection: $app.preferences.screenshotPreviewAutoDismissSeconds,
                            options: previewDismissOptions
                        )
                        .fixedSize()
                    }
                }
            }
            .disabled(!active)
            LauncherCatalogCommands(app: app, ids: ids)
        }
    }
}

private struct ScreenshotPreviewPositionSetting: View {
    @Binding var selection: ScreenshotPreviewPosition

    var body: some View {
        HStack(alignment: .top, spacing: DSSpacing.xxl) {
            DSLabel(L10n.text("预览浮窗位置")).dsTextStyle(.cellTitle)
            Spacer(minLength: DSSpacing.lg)
            VStack(spacing: DSSpacing.md) {
                HStack(spacing: DSSpacing.lg) {
                    card(.topLeft, L10n.text("左上角"))
                    card(.topRight, L10n.text("右上角"))
                }
                HStack(spacing: DSSpacing.lg) {
                    card(.bottomLeft, L10n.text("左下角"))
                    card(.bottomRight, L10n.text("右下角"))
                }
            }
        }
        .padding(.horizontal, DSSpacing.cardRowHorizontalPadding).padding(.vertical, DSSpacing.md)
        .dsRowBoundary()
    }

    private func card(_ position: ScreenshotPreviewPosition, _ title: String) -> some View {
        ScreenshotPreviewPositionCard(position: position, title: title, selected: selection == position) {
            selection = position
        }
    }
}

private struct ScreenshotPreviewPositionCard: View {
    let position: ScreenshotPreviewPosition
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var assetName: String {
        let corner = position.rawValue.prefix(1).uppercased() + position.rawValue.dropFirst()
        return "ScreenshotPreview\(corner)\(scheme == .dark ? "Dark" : "Light")"
    }

    var body: some View {
        SettingsIllustrationCard(assetName: assetName, title: title, selected: selected, action: action)
            .accessibilityIdentifier("screenshot-preview-position-\(position.rawValue)")
    }
}
