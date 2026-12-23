import AppKit
import Carbon.HIToolbox
import Contracts
import Foundation
import Search
import SwiftUI
import ToolService

@main @MainActor
private enum LauncherChangelogRegression {
    private static let sampleBody = """
    Asky 0.4.3 新增浮窗记事本。现在可以直接在启动器里查找联系人、管理日程、搜索浏览历史和创建快速链接。

    ## 新功能

    - **记事本**　按 `⌥N` 随手记下内容，边写边看 Markdown 排版。支持任务列表、图片和代码高亮。输入 `ns` 可搜索笔记并在右侧预览。
    - **联系人与日历**　授权后可按姓名或拼音查找联系人，复制联系方式、拨号或写邮件。输入 `cal` 查看日程，`cals` 搜索，`caln` 新建。
    - **快速链接**　输入 `qlc` 直接创建链接，指定打开方式和分类标签。用 `ql` 搜索时可以按标签筛选并预览。

    ## 操作变化与修复

    - 启动器列表改为单击选中、双击打开。切到其他应用或用快捷键收起后，默认保留搜索和未提交的表单 5 分钟。
    - AI 回复按气泡逐条显示，可跨气泡选取和复制。

    [查看完整变更](https://github.com/Niall-Young/Asky/compare/v0.4.2...v0.4.3)
    """

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await verifyChangelogStateMachine()
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    app.appearance = NSAppearance(named: appearance)
                    try await verifyLauncherBadgeAndViewer(appearance: appearance)
                }
                print("PASS: launcher post-update changelog badge, Return trigger, viewer, and offscreen snapshots")
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    static func require(_ condition: Bool, line: Int = #line) throws {
        if !condition {
            throw NSError(
                domain: "LauncherChangelogRegression",
                code: line,
                userInfo: [NSLocalizedDescriptionKey: "Changelog assertion failed at line \(line)"]
            )
        }
    }

    static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: code
        )!
    }

    static func verifyChangelogStateMachine() async throws {
        let suiteName = "app.asky.changelog-test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw CocoaError(.fileNoSuchFile)
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let notesDir = FileManager.default.temporaryDirectory.appending(path: "asky-changelog-state-\(UUID())")
        defer { try? FileManager.default.removeItem(at: notesDir) }

        let notes043 = AppReleaseNotes(
            version: "0.4.3",
            title: "Asky 0.4.3",
            body: sampleBody,
            publishedAt: Date(timeIntervalSince1970: 1_797_952_069),
            pageURL: URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v0.4.3")!
        )

        func makeController() -> AppChangelogController {
            AppChangelogController(
                defaults: defaults,
                loadCached: { version in
                    let file = notesDir.appending(path: "\(AppUpdate.normalizedVersion(version)).json")
                    guard let data = try? Data(contentsOf: file) else { return nil }
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    return try? decoder.decode(AppReleaseNotes.self, from: data)
                },
                saveCached: { notes in
                    try? FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
                    let file = notesDir.appending(path: "\(AppUpdate.normalizedVersion(notes.version)).json")
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    if let data = try? encoder.encode(notes) {
                        try? data.write(to: file, options: .atomic)
                    }
                },
                fetchRemote: { _, _, _ in notes043 }
            )
        }

        // 1. Fresh install records current version without showing an update badge.
        let controller = makeController()
        controller.evaluateLaunch(currentVersion: "0.4.2")
        try require(controller.pendingBadgeVersion == nil)

        // 2. Same-version relaunch stays quiet.
        controller.evaluateLaunch(currentVersion: "0.4.2")
        try require(controller.pendingBadgeVersion == nil)

        // 3. Manual upgrade triggers badge for new version.
        controller.evaluateLaunch(currentVersion: "0.4.3")
        try require(controller.pendingBadgeVersion == "0.4.3")

        // 4. Unread badge survives another relaunch on the same version.
        let relaunched = makeController()
        relaunched.evaluateLaunch(currentVersion: "0.4.3")
        try require(relaunched.pendingBadgeVersion == "0.4.3")

        // 5. Viewing/marking seen clears the badge permanently for that version.
        relaunched.markBadgeSeen()
        try require(relaunched.pendingBadgeVersion == nil)
        let afterSeen = makeController()
        afterSeen.evaluateLaunch(currentVersion: "0.4.3")
        try require(afterSeen.pendingBadgeVersion == nil)

        // 6. In-app update pre-caches release notes and shows badge immediately on relaunch.
        let release044 = AppRelease(
            version: "0.4.4",
            name: "Asky 0.4.4",
            pageURL: URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v0.4.4")!,
            archiveURL: URL(string: "https://github.com/Niall-Young/Asky/releases/download/v0.4.4/Asky-0.4.4-macos-arm64.zip")!,
            checksumURL: nil,
            body: "## 新功能\n\n- 内置更新日志",
            publishedAt: Date(timeIntervalSince1970: 1_798_000_000)
        )
        afterSeen.recordInstalledUpdate(release044)
        let upgraded = makeController()
        upgraded.evaluateLaunch(currentVersion: "0.4.4")
        try require(upgraded.pendingBadgeVersion == "0.4.4")
        try require(upgraded.prefetchedNotes?.version == "0.4.4")
        try require(upgraded.prefetchedNotes?.body.contains("内置更新日志") == true)

        // 7. Downgrade clears stale pending badge.
        let downgraded = makeController()
        downgraded.evaluateLaunch(currentVersion: "0.4.2")
        try require(downgraded.pendingBadgeVersion == nil)
    }

    static func verifyLauncherBadgeAndViewer(appearance: NSAppearance.Name) async throws {
        let suiteName = "app.asky.changelog-ui.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw CocoaError(.fileNoSuchFile)
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sampleNotes = AppReleaseNotes(
            version: "0.4.3",
            title: "Asky 0.4.3",
            body: sampleBody,
            publishedAt: Date(timeIntervalSince1970: 1_797_952_069),
            pageURL: URL(string: "https://github.com/Niall-Young/Asky/releases/tag/v0.4.3")!
        )

        let tempStore = FileManager.default.temporaryDirectory.appending(path: "asky-changelog-store-\(UUID())")
        defer { try? FileManager.default.removeItem(at: tempStore) }
        let appModel = try AppModel(root: tempStore)
        let changelog = AppChangelogController(
            defaults: defaults,
            loadCached: { _ in sampleNotes },
            saveCached: { _ in },
            fetchRemote: { _, _, _ in sampleNotes }
        )
        changelog.evaluateLaunch(currentVersion: "0.4.2")
        changelog.evaluateLaunch(currentVersion: "0.4.3")
        appModel.replaceChangelogForTesting(changelog)

        let model = LauncherModel(app: appModel, searchProviders: [], chromeBookmarkAccessAllowed: false)
        let presentation = LauncherPresentationState()
        presentation.isPresented = true
        presentation.maxShellHeight = LauncherLayout.expandedHeight

        let panel = LauncherPanel()
        panel.appearance = NSAppearance(named: appearance)
        let hosting = NSHostingView(
            rootView: LauncherView(model: model, presentation: presentation)
                .background(Color(nsColor: .windowBackgroundColor))
        )
        panel.contentView = hosting

        func renderSnapshot(_ name: String, height: CGFloat) async throws {
            panel.setContentSize(NSSize(width: LauncherLayout.toolbarWidth, height: height))
            hosting.frame = NSRect(x: 0, y: 0, width: LauncherLayout.toolbarWidth, height: height)
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(160))
            hosting.layoutSubtreeIfNeeded()
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                throw CocoaError(.fileWriteUnknown)
            }
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(filePath: "build/\(name)-\(appearance.rawValue).png")
            )
            try require(!panel.isVisible && !NSApp.isActive)
        }

        // Badge is visible at empty root and opens with Return.
        try require(model.showsUpdateChangelogBadge)
        try require(model.canOpenUpdateChangelogWithReturn)
        try await renderSnapshot("changelog-badge", height: LauncherLayout.inputHeight)

        // Typing hides the badge immediately; clearing restores it.
        model.inputText = "a"
        try require(!model.showsUpdateChangelogBadge)
        try require(!model.canOpenUpdateChangelogWithReturn)
        model.inputText = ""
        try require(model.showsUpdateChangelogBadge)
        try require(model.canOpenUpdateChangelogWithReturn)

        // Pressing Return with empty input & no selection opens the in-Launcher changelog viewer.
        model.submit(.executeSelection)
        guard case .changelog(let viewer) = model.activeForm else {
            throw NSError(domain: "LauncherChangelogRegression", code: 100,
                          userInfo: [NSLocalizedDescriptionKey: "Expected Return to open changelog viewer"])
        }
        try require(viewer.notes?.version == "0.4.3")
        try require(appModel.changelog.pendingBadgeVersion == nil)
        presentation.hasExpanded = true
        try await renderSnapshot("changelog-viewer", height: presentation.maxShellHeight)

        // Plain Return inside the changelog viewer is ignored (⌘Return opens GitHub).
        try require(model.activeForm?.handle(key(UInt16(kVK_Return)), model: model) == false)

        // Pressing Esc returns to the root search bar, with the seen badge now dismissed.
        try require(model.activeForm?.handle(key(UInt16(kVK_Escape)), model: model) == true)
        try require(model.activeForm == nil)
        try require(!model.showsUpdateChangelogBadge)

        // Re-opening from the Launcher app menu opens the viewer again inside the Launcher.
        let actions = LauncherAppMenuActions.standard(
            app: appModel,
            beforeOpen: {},
            openChangelog: { model.openChangelog() }
        )
        let menuItem = LauncherAppMenuCatalog.items(actions: actions).first { $0.id == "changelog" }
        try require(menuItem != nil)
        menuItem?.action()
        guard case .changelog = model.activeForm else {
            throw NSError(domain: "LauncherChangelogRegression", code: 101,
                          userInfo: [NSLocalizedDescriptionKey: "Expected app menu item to open changelog viewer"])
        }
    }
}
