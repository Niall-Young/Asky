import AppKit
import SwiftUI
import Theme

enum PathInputMode: Sendable {
    case output(URL), workingDirectory, pluginDirectory, file, folder

    static func absolute(_ text: String) -> String {
        (text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
    }

    static func display(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    private static func existingAncestor(_ url: URL, skipFiles: Bool) -> URL? {
        var candidate = url
        while true {
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &directory) {
                if directory.boolValue { return candidate }
                if !skipFiles { return nil }
            }
            let parent = candidate.deletingLastPathComponent()
            guard parent.path != candidate.path else { return nil }
            candidate = parent
        }
    }

    func initialDirectory(_ text: String) async -> URL {
        await Task.detached(priority: .userInitiated) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let path = Self.absolute(text)
            if path.hasPrefix("/") {
                let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
                if let directory = Self.existingAncestor(url, skipFiles: true) {
                    if case .workingDirectory = self, directory.path != url.path { return home }
                    if directory.path != "/" || url.path == "/" { return directory }
                }
            }
            if case .output(let fallback) = self {
                return Self.existingAncestor(fallback, skipFiles: true) ?? home
            }
            return home
        }.value
    }

    static func validatedOutput(_ text: String, defaultDirectory: URL) async -> URL? {
        await Task.detached(priority: .userInitiated) {
            let path = absolute(text)
            if path.isEmpty { return defaultDirectory }
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
            let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
            guard let parent = existingAncestor(url, skipFiles: false),
                  FileManager.default.isWritableFile(atPath: parent.path) else { return nil }
            return url
        }.value
    }

    var isFile: Bool { if case .file = self { true } else { false } }

    @MainActor func choose(_ text: String, in window: NSWindow) async -> URL? {
        let initial = await initialDirectory(text)
        #if DEBUG
        if let selection = SettingsFileSelectionFixture.pathSelection { return selection(initial, isFile) }
        #endif
        guard window.attachedSheet == nil, window.isVisible else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = isFile
        panel.canChooseDirectories = !isFile
        panel.allowsMultipleSelection = false
        switch self {
        case .output, .workingDirectory: panel.canCreateDirectories = true
        default: panel.canCreateDirectories = false
        }
        panel.directoryURL = initial
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }
}

struct PathInput: View {
    let title: String
    @Binding var text: String
    let mode: PathInputMode
    let focus: FocusState<String?>.Binding
    let index: String
    var initialPath: String?
    var onChoosing: (Bool) -> Void = { _ in }
    var onSelection: ((URL) -> Void)?
    @Environment(\.colorScheme) private var scheme
    @State private var choosing = false
    @State private var accessoryHovered = false
    @State private var anchor = AppDialogWeakViewBox()

    private var buttonID: String {
        if case .pluginDirectory = mode { return "plugin-choose-local-directory" }
        return index + "-choose-path"
    }

    var body: some View {
        let action = mode.isFile ? L10n.text("选择文件…") : L10n.text("选择文件夹…")
        HStack(spacing: 0) {
            TextField(title, text: $text, prompt: Text(title).foregroundStyle(ThemeColor.kTextSubtlest))
                .labelsHidden().textFieldStyle(.plain).font(.system(size: 14))
                .singleLineInputOpticalCenter()
                .focused(focus, equals: index).accessibilityLabel(title)
                .padding(.leading, SettingsMetrics.inputHorizontalPadding)
                .padding(.trailing, 8)
            Rectangle().fill(ThemeColor.kBorder).frame(width: 1, height: 18)
            Button(action: choose) {
                LauncherEditorAccessoryLabel(width: SettingsMetrics.rowActionSize) {
                    Image(mingCute: "folder.open", size: 16).foregroundStyle(ThemeColor.kIconSubtle)
                }
            }
            .buttonStyle(.pressScale).focusable(false)
            .background(FormButtonAnchor(action: choose))
            .accessibilityIdentifier(buttonID)
            .accessibilityLabel(action).help(action)
            .frame(width: SettingsMetrics.controlHeight)
            .onHover { accessoryHovered = $0 }
        }
        .settingsInputSurface(scheme: scheme, focused: focus.wrappedValue == index, horizontalPadding: 0,
                              hoverEnabled: !accessoryHovered)
        .background(AppDialogViewReader(box: anchor).allowsHitTesting(false))
    }

    private func choose() {
        guard !choosing, let window = anchor.view?.window else { return }
        choosing = true
        onChoosing(true)
        let path = initialPath ?? text
        Task {
            let result: URL?
            if let launcher = window as? LauncherPanel {
                result = await launcher.selectPath { await mode.choose(path, in: launcher) }
            } else {
                result = await mode.choose(path, in: window)
            }
            if let result {
                if let onSelection { onSelection(result) }
                else { text = result.path }
            }
            focus.wrappedValue = index
            choosing = false
            onChoosing(false)
        }
    }
}
