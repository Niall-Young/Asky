import AppKit
import ScreenshotCore
import SwiftUI
import Theme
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
                keywords: ["screenshot", "folder", "save", "desktop", "保存", "文件夹"],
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
    @Environment(\.colorScheme) private var scheme
    @State private var permissionState: PermissionState = .denied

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

    private var displaySaveDirectory: String {
        if let custom = app.preferences.screenshotSaveDirectoryPath, !custom.isEmpty {
            return (custom as NSString).abbreviatingWithTildeInPath
        }
        return L10n.text("桌面（默认）")
    }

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
        SettingsPageScaffold(tab: .screenshot) {
            SettingsForm {
                Section {
                    Toggle(L10n.text("启用"), isOn: $app.preferences.screenshotEnabled)

                    if active && permissionState != .authorized {
                        LabeledContent(L10n.text("屏幕录制权限")) {
                            SettingsButton(L10n.text("前往授权")) {
                                PermissionAuthorizationWindow.shared.show(.screenRecording, colorScheme: scheme)
                            }
                        }
                    }
                }

                Section(L10n.text("保存与导出")) {
                    LabeledContent(L10n.text("导出格式")) {
                        SettingsChoice(
                            selection: $app.preferences.screenshotExportFormat,
                            options: ScreenshotExportFormat.allCases.map { ($0, $0.displayName) }
                        )
                        .fixedSize()
                    }
                    .settingsHighlightTarget("screenshot-format", router: app.settingsRouter)

                    LabeledContent(L10n.text("完成后默认动作")) {
                        SettingsChoice(
                            selection: $app.preferences.screenshotDefaultAction,
                            options: defaultActionOptions
                        )
                        .fixedSize()
                    }

                    LabeledContent(L10n.text("保存位置")) {
                        HStack(spacing: 8) {
                            Text(displaySaveDirectory)
                                .font(.system(size: 12))
                                .foregroundStyle(ThemeColor.kTextSubtle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 220, alignment: .trailing)

                            SettingsButton(L10n.text("选择文件夹")) {
                                chooseSaveDirectory()
                            }

                            if app.preferences.screenshotSaveDirectoryPath != nil {
                                SettingsButton(L10n.text("恢复默认")) {
                                    app.preferences.screenshotSaveDirectoryPath = nil
                                }
                            }
                        }
                    }
                    .settingsHighlightTarget("screenshot-folder", router: app.settingsRouter)
                }
                .disabled(!active)
                .opacity(active ? 1 : 0.5)

                Section(L10n.text("捕获与浮窗")) {
                    Toggle(L10n.text("窗口截图保留阴影"), isOn: $app.preferences.screenshotIncludeWindowShadow)
                    Toggle(L10n.text("截图包含鼠标指针"), isOn: $app.preferences.screenshotIncludeCursor)
                    Toggle(L10n.text("截完显示可拖拽预览浮窗"), isOn: previewEnabledBinding)
                        .settingsHighlightTarget("screenshot-preview", router: app.settingsRouter)

                    if app.preferences.screenshotPreviewPosition.isEnabled {
                        ScreenshotPreviewPositionSetting(selection: $app.preferences.screenshotPreviewPosition)

                        LabeledContent(L10n.text("预览浮窗停留时长")) {
                            SettingsChoice(
                                selection: $app.preferences.screenshotPreviewAutoDismissSeconds,
                                options: previewDismissOptions
                            )
                            .fixedSize()
                        }
                    }
                }
                .disabled(!active)
                .opacity(active ? 1 : 0.5)

                Section(L10n.text("指令与快捷键")) {
                    ForEach(ScreenshotCommand.allCommandIDs, id: \.self) { id in
                        LauncherSearchCommandRow(app: app, commandID: id)
                    }
                }
                .disabled(!active)
                .opacity(active ? 1 : 0.5)
            }
        }
        .onAppear {
            refreshPermissionStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStatus()
        }
    }

    private func refreshPermissionStatus() {
        Task {
            permissionState = await SystemPermissions.state(.screenRecording)
        }
    }

    private func chooseSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("选择")
        if let existing = app.preferences.screenshotSaveDirectoryPath {
            panel.directoryURL = URL(filePath: existing)
        } else {
            panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        }
        if panel.runModal() == .OK, let url = panel.url {
            app.preferences.screenshotSaveDirectoryPath = url.path
        }
    }
}

private struct ScreenshotPreviewPositionSetting: View {
    @Binding var selection: ScreenshotPreviewPosition

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            Text(L10n.text("预览浮窗位置"))
            Spacer(minLength: 16)
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    card(.topLeft, L10n.text("左上角"))
                    card(.topRight, L10n.text("右上角"))
                }
                HStack(spacing: 14) {
                    card(.bottomLeft, L10n.text("左下角"))
                    card(.bottomRight, L10n.text("右下角"))
                }
            }
        }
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
        SettingsIllustrationCard(assetName: assetName, title: title, selected: selected, showsCaption: true, action: action)
            .accessibilityIdentifier("screenshot-preview-position-\(position.rawValue)")
    }
}
