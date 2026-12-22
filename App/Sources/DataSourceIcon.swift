import SwiftUI
import Contracts
import ToolService

/// Application identities share native artwork across search, settings and tool records.
struct DataSourceIcon: View {
    let source: DataSourceID

    @State private var loaded: (LauncherArtworkRequest, NSImage)?

    var body: some View {
        let request = artworkRequest
        let warm = request.flatMap { ToolService.cachedLauncherPresentation(for: $0)?.icon }
        Group {
            if let icon = warm ?? (loaded?.0 == request ? loaded?.1 : nil) {
                Image(nsImage: icon).renderingMode(.original).resizable().scaledToFit()
            } else {
                Image(mingCute: fallbackSymbol).resizable().scaledToFit()
            }
        }
        .task(id: request) {
            guard let request, let image = await ToolService.loadLauncherPresentation(for: request)?.icon,
                  !Task.isCancelled else { return }
            loaded = (request, image)
        }
    }

    private var artworkRequest: LauncherArtworkRequest? {
        switch source {
        case .calendar: .application(bundleID: "com.apple.iCal")
        case .reminders: .application(bundleID: "com.apple.reminders")
        case .notes: .application(bundleID: "com.apple.Notes")
        case .contacts: .application(bundleID: "com.apple.AddressBook")
        case .chrome: .application(bundleID: SearchBrowser.chrome.bundleID)
        case .shortcuts: .application(bundleID: "com.apple.shortcuts")
        case .messages: .application(bundleID: "com.apple.MobileSMS")
        case .maps: .application(bundleID: "com.apple.Maps")
        case .terminal: .application(bundleID: "com.apple.Terminal")
        case .memory, .askySettings, .conversations, .launcher: .file(path: Bundle.main.bundlePath)
        default: nil
        }
    }

    private var fallbackSymbol: String {
        switch source {
        case .calendar: "calendar"
        case .reminders: "checklist"
        case .notes: "note.text"
        case .contacts: "person.crop.circle"
        case .chrome: "globe"
        case .shortcuts: "square.stack.3d.up"
        case .messages: "message"
        case .terminal: "terminal"
        case .maps: "map"
        case .web: "globe"
        case .clipboard: "doc.on.clipboard"
        case .plugins: "puzzlepiece.extension"
        case .memory: "brain"
        case .snippets: "doc.text"
        case .quicklinks: "link"
        case .windowManagement: "layout_4_line"
        case .systemActions: "bolt"
        case .askySettings: "gearshape"
        case .notepad: "note.text"
        case .conversations: "bubble.left"
        case .launcher: "magnifyingglass"
        }
    }
}
