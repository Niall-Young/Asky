import AppKit
import Contracts
import SwiftUI
import ToolService

/// Both hosts edit a private snapshot. Only explicit submission publishes it.
@MainActor @Observable
final class WindowRoomCaptureForm {
    let direct: Bool
    let initial: WindowRoom?
    var room: WindowRoom
    var selectedID: UUID?
    private var emptyDisplay: WindowRoomDisplayTarget = .primary

    var selectedItem: WindowRoomItem? { room.items.first { $0.id == selectedID } }
    var previewDisplay: WindowRoomDisplayTarget { selectedItem?.display ?? emptyDisplay }

    func browse(_ screen: WindowRoomScreen, in screens: [WindowRoomScreen]) {
        emptyDisplay = Self.target(for: screen, in: screens)
        selectedID = room.items.first {
            WindowRoomEngine.resolveScreen(for: $0.display, in: screens)?.screen.id == screen.id
        }?.id
    }

    static func target(for screen: WindowRoomScreen, in screens: [WindowRoomScreen]) -> WindowRoomDisplayTarget {
        guard !screen.isPrimary else { return .primary }
        let ordered = WindowTilingEngine.orderedScreens(screens.map(\.tilingScreen))
        return .display(id: screen.id, localizedName: screen.localizedName,
                        orderedIndex: ordered.firstIndex { $0.id == screen.id } ?? 0)
    }

    func removeSelected(in screens: [WindowRoomScreen]) {
        guard let index = room.items.firstIndex(where: { $0.id == selectedID }) else { return }
        let removed = room.items.remove(at: index)
        if let screen = WindowRoomEngine.resolveScreen(for: removed.display, in: screens)?.screen {
            browse(screen, in: screens)
        } else {
            selectedID = nil
        }
        if selectedID == nil { selectedID = room.items.first?.id }
    }

    var capturing = false
    var needsAccessibility = false
    var captureError: String?
    private var captureOnOpen: Bool
    private let capture: @MainActor () async throws -> [WindowRoomCapturedWindow]
    private var defaultGap = true

    init(app: AppModel, direct: Bool = true, initial: WindowRoom? = nil, captureOnOpen: Bool = true,
         capture: @escaping @MainActor () async throws -> [WindowRoomCapturedWindow] = { try await ToolService.captureWindowRoomCandidates() }) {
        self.direct = direct
        self.initial = initial
        self.capture = capture
        self.captureOnOpen = initial == nil && captureOnOpen
        room = initial ?? WindowRoom(name: captureOnOpen ? L10n.format("场景 %d", app.preferences.windowRooms.count + 1) : "")
        defaultGap = room.items.first?.usesPreferredGap ?? true
        selectedID = room.items.first?.id
    }

    // A menu can outlive the view transaction that opened it. Resolve its item against
    // the current draft on every read/write, even after other windows were removed.
    func binding(for item: WindowRoomItem) -> Binding<WindowRoomItem> {
        Binding(get: { self.room.items.first { $0.id == item.id } ?? item }, set: { updated in
            guard let index = self.room.items.firstIndex(where: { $0.id == item.id }) else { return }
            self.room.items[index] = updated
        })
    }

    var canSave: Bool {
        !capturing && !room.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !room.items.isEmpty
    }

    var usesGap: Bool {
        get { room.items.isEmpty ? defaultGap : room.items.allSatisfy(\.usesPreferredGap) }
        set {
            defaultGap = newValue
            for index in room.items.indices { room.items[index].usesPreferredGap = newValue }
        }
    }

    func start() async {
        guard captureOnOpen else { return }
        captureOnOpen = false
        await appendCapturedWindows()
    }

    func appendCapturedWindows() async {
        guard !capturing, ToolAccess.denial(for: .windowManagement) == nil else { return }
        capturing = true
        defer { capturing = false }
        needsAccessibility = false
        captureError = nil
        do {
            let windows = try await capture().filter { !$0.isFullScreen }
            guard !Task.isCancelled else { return }
            guard !windows.isEmpty else {
                captureError = L10n.text("未检测到可捕获的可见应用窗口")
                return
            }
            append(WindowRoomEngine.buildItems(from: windows))
        } catch WindowSearchError.accessibility {
            needsAccessibility = true
        } catch {
            captureError = L10n.text("无法读取当前桌面窗口，请稍后重试")
        }
    }

    let addMenu = SettingsListMenu()

    func openAddMenu(app: AppModel) {
        let provider = app.launcherApps
        addMenu.openGrouped { [weak self] in
            guard let self else { return [] }
            let catalog = Task.detached(priority: .userInitiated) {
                provider.applicationCatalog().compactMap { entry -> WindowRoomApplicationPick? in
                    guard let id = Bundle(path: entry.path)?.bundleIdentifier, !id.isEmpty else { return nil }
                    return WindowRoomApplicationPick(bundleIdentifier: id, name: entry.name, path: entry.path)
                }
            }
            var windows: [WindowRoomCapturedWindow] = []
            if ToolAccess.denial(for: .windowManagement) == nil {
                windows = (try? await capture().filter { !$0.isFullScreen }) ?? []
            }
            return await insertionRows(windows: windows, apps: catalog.value)
        }
    }

    func insertionRows(windows: [WindowRoomCapturedWindow], apps: [WindowRoomApplicationPick]) -> [SettingsListMenu.Item] {
        let current = L10n.text("已打开的窗口", table: .windowManagement)
        let all = L10n.text("全部应用", table: .windowManagement)
        var rows = [SettingsListMenu.Item(id: "capture", title: L10n.text("追加当前窗口"), icon: .windowManagement,
                                          group: current, insert: { [weak self] in
            guard !windows.isEmpty else {
                Task { await self?.appendCapturedWindows() }
                return
            }
            self?.append(WindowRoomEngine.buildItems(from: windows))
        })]
        for window in windows {
            let detail = window.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            rows.append(.init(id: "window-" + window.id, title: window.applicationName, group: current,
                              detail: detail.isEmpty || detail == window.applicationName ? nil : detail, artwork: {
                AnyView(WindowRoomAppIcon(bundleID: window.bundleIdentifier, path: window.applicationPath))
            }, insert: { [weak self] in
                self?.append(WindowRoomEngine.buildItems(from: [window]))
            }))
        }
        for app in apps {
            rows.append(.init(id: "app-" + app.path, title: app.name, group: all, artwork: {
                AnyView(WindowRoomAppIcon(bundleID: app.bundleIdentifier, path: app.path))
            }, insert: { [weak self] in
                guard let self else { return }
                let preset: WindowTilingCommandID = room.items.count.isMultiple(of: 2) ? .leftHalf : .rightHalf
                append([WindowRoomItem(bundleIdentifier: app.bundleIdentifier, applicationName: app.name,
                                       applicationPath: app.path, display: previewDisplay, placement: .preset(preset))])
            }))
        }
        return rows
    }

    private func append(_ items: [WindowRoomItem]) {
        captureError = nil
        needsAccessibility = false
        let gap = usesGap
        for var item in items {
            item.usesPreferredGap = gap
            room.items.append(item)
        }
        selectedID = items.first?.id
    }

    func validatedRoom(in app: AppModel) -> WindowRoom? {
        guard canSave, app.preferences.windowManagementEnabled else { return nil }
        var saved = room
        if let initial {
            guard let current = app.preferences.windowRooms.first(where: { $0.id == initial.id }) else { return nil }
            saved.keyword = current.keyword
            saved.isEnabled = current.isEnabled
            if saved.hotKey == initial.hotKey { saved.hotKey = current.hotKey }
        }
        if saved.isEnabled, let key = saved.hotKey, key != initial?.hotKey,
           case .rejected(let message) = app.shortcutCoordinator.validateWindowRoomDraftHotKey(
            saved.id, code: key.code, modifiers: key.modifiers) {
            captureError = message
            return nil
        }
        saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var counts: [String: Int] = [:]
        for index in saved.items.indices {
            let bundle = saved.items[index].bundleIdentifier
            saved.items[index].windowIndex = counts[bundle, default: 0]
            counts[bundle, default: 0] += 1
        }
        return saved
    }

    func submit(_ model: LauncherModel) {
        guard case .capture(let current) = model.activeForm, current === self,
              initial.map({ model.app.preferences.enabledWindowRoom(id: $0.id) != nil }) ?? true,
              let saved = validatedRoom(in: model.app) else { return }
        model.app.preferences.upsertWindowRoom(saved)
        model.closeForm()
        let message = L10n.format("已保存场景「%@」", saved.name)
        if direct {
            WindowRoomHUD.shared.show(message)
        } else {
            model.update()
            if let index = model.results.firstIndex(where: { $0.target.identifier == saved.id.uuidString }) {
                model.selection = index
            }
            model.showToast(message, kind: .success)
        }
    }
}

struct WindowRoomCaptureView: View {
    let model: LauncherModel
    let form: WindowRoomCaptureForm

    var body: some View {
        WindowRoomEditor(app: model.app, form: form, launcher: true, close: model.closeForm,
                         submit: { form.submit(model) })
    }
}
