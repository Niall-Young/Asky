import AppKit
import Router
import Search

/// Live Spotlight acceptance against the indexed parent of this checkout.
@main @MainActor
private enum LauncherFileSearchRegression {
    static func main() {
        let application = NSApplication.shared
        let offscreen = CommandLine.arguments.contains("--offscreen")
        application.setActivationPolicy(offscreen ? .prohibited : .accessory)
        Task { @MainActor in
            do {
                let checkout = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).deletingLastPathComponent()
                let root = (offscreen ? URL(filePath: "/private/tmp") : FileManager.default.temporaryDirectory).appending(path: "Asky-file-search-\(UUID())")
                defer { try? FileManager.default.removeItem(at: root) }
                let expected = offscreen ? root.appending(path: "Scope/AskyFixtureFolder") : checkout
                let outside = root.appending(path: "OutsideIndex.pdf")
                if offscreen {
                    try FileManager.default.createDirectory(at: expected, withIntermediateDirectories: true)
                    try Data().write(to: outside)
                }
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    application.appearance = NSAppearance(named: appearance)
                    let app = try AppModel(root: root.appending(path: appearance.rawValue))
                    if offscreen {
                        app.settings.fileScopes = [expected.deletingLastPathComponent().path]
                        // The default **/tmp/** rule would exclude the isolated fixture itself.
                        app.settings.excludedDirectories = []
                    }
                    let model = LauncherModel(app: app, chromeBookmarkAccessAllowed: false)
                    let controller = offscreen ? nil : LauncherController(model: model)
                    if offscreen { model.prepareForPresentation() }
                    controller?.show()
                    if !offscreen {
                        if let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) as? LauncherPanel {
                            panel.onBlur = {}
                            panel.resignKey()
                        }
                        application.deactivate()
                    }
                    // Default: showFilesInRootSearch is ON and backed by LocalFileIndex.
                    // Wait for the initial mmap index + app index warm-up on this temporary store.
                    for _ in 0..<80 {
                        if model.files.localIndex.hasReadySnapshot,
                           model.apps.searchCached("orca", limit: 1) != nil {
                            break
                        }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    guard model.files.localIndex.hasReadySnapshot else {
                        throw NSError(domain: "LiveFileSearch", code: 9,
                                      userInfo: [NSLocalizedDescriptionKey: "LocalFileIndex did not finish initial snapshot"])
                    }

                    // Once warm, typing a 3+ char query MUST surface the folder synchronously on the very same tick (0ms delay).
                    model.query = ""
                    model.query = expected.lastPathComponent
                    guard let index = model.results.firstIndex(where: { $0.source == .file && $0.target.identifier == expected.path }) else {
                        throw NSError(domain: "LiveFileSearch", code: 13,
                                      userInfo: [NSLocalizedDescriptionKey: "Expected synchronous 0ms inline file hit for \(expected.path), got: \(model.results.map(\.title))"])
                    }
                    guard !model.results.contains(where: { $0.target.kind == LauncherModel.fileSearchKind }) else {
                        throw NSError(domain: "LiveFileSearch", code: 14,
                                      userInfo: [NSLocalizedDescriptionKey: "file-search shortcut must hide when inline root file search is enabled"])
                    }
                    model.selection = index
                    guard model.canEnterSelectedFolder else { throw NSError(domain: "LiveFileSearch", code: 2) }
                    try await Task.sleep(for: .milliseconds(350))
                    if !offscreen, let panel = NSApp.windows.first(where: { $0 is LauncherPanel && $0.isVisible }) {
                        let capture = Process()
                        capture.executableURL = URL(filePath: "/usr/sbin/screencapture")
                        capture.arguments = ["-x", "-l", String(panel.windowNumber), "build/file-search-\(appearance.rawValue).png"]
                        try capture.run()
                        capture.waitUntilExit()
                        guard capture.terminationStatus == 0 else { throw NSError(domain: "LiveFileSearch", code: 3) }
                    }
                    print("\(appearance.rawValue): \(model.results.filter { $0.source == .file }.map(\.target.identifier))")

                    // Also verify turning showFilesInRootSearch OFF switches to the secondary file-search entry row.
                    app.preferences.showFilesInRootSearch = false
                    model.setFilter(.all, query: expected.lastPathComponent)
                    // Generic search entries stay hidden until the other providers finish.
                    for _ in 0..<100 where model.isSearching {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    guard let entryIndex = model.results.firstIndex(where: { $0.target.kind == LauncherModel.fileSearchKind }) else {
                        throw NSError(domain: "LiveFileSearch", code: 10,
                                      userInfo: [NSLocalizedDescriptionKey: "Missing file-search entry when showFilesInRootSearch is off: \(model.results.map(\.title))"])
                    }
                    guard !model.results.contains(where: { $0.source == .file && $0.target.kind != LauncherModel.fileSearchKind }) else {
                        throw NSError(domain: "LiveFileSearch", code: 11,
                                      userInfo: [NSLocalizedDescriptionKey: "Root search must not inline files when showFilesInRootSearch is off"])
                    }
                    model.selection = entryIndex
                    model.submit(.executeSelection)
                    guard model.filter == .files, model.inputText == expected.lastPathComponent,
                          model.results.contains(where: { $0.source == .file && $0.target.identifier == expected.path }) else {
                        throw NSError(domain: "LiveFileSearch", code: 12,
                                      userInfo: [NSLocalizedDescriptionKey: "Scoped file search must resolve \(expected.path) synchronously from warm index"])
                    }
                    if offscreen {
                        model.query = expected.path
                        precondition(model.results.contains { $0.source == .file && $0.target.identifier == expected.path })
                        let directPath = outside.standardizedFileURL.path
                        model.query = directPath
                        for _ in 0..<100 where !model.results.contains(where: {
                            $0.source == .file && $0.target.identifier == directPath
                        }) {
                            try await Task.sleep(for: .milliseconds(20))
                        }
                        guard let directHit = model.results.first(where: { $0.source == .file && $0.target.identifier == directPath }),
                              let url = model.commandLinkURL(for: directHit),
                              AskyURLRoute.parse(url) == .success(.command(.init(.command, "files", query: directPath)))
                        else { throw NSError(domain: "LiveFileSearch", code: 14) }
                        precondition(!NSApp.isActive)
                    }
                    controller?.hide()
                }
                print("Live file search regression passed")
                exit(0)
            } catch {
                fputs("Live file search failed: \(error)\n", stderr)
                exit(1)
            }
        }
        application.run()
    }
}
