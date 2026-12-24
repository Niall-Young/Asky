import AppKit
import ToolService

/// Only user-enabled timers survive between invocations. A refresh never invokes plugin actions.
@MainActor
final class PluginBackground {
    private final class Entry: NSObject {
        let command: PluginLauncherCommand
        let open: (PluginLauncherCommand) -> Void
        var item: NSStatusItem?
        var task: Task<Void, Never>?
        var session: PluginUISession?

        @MainActor func stop() {
            task?.cancel()
            session?.close()
            session = nil
            if let item { NSStatusBar.system.removeStatusItem(item) }
        }

        init(_ command: PluginLauncherCommand, open: @escaping (PluginLauncherCommand) -> Void) {
            self.command = command
            self.open = open
        }
        @objc func show() { open(command) }
    }

    private var entries: [String: Entry] = [:]

    private var stopped = false

    func stop() {
        stopped = true
        for entry in entries.values { entry.stop() }
        entries.removeAll()
    }

    static func scheduled(_ plugins: [InstalledPlugin]) -> [PluginLauncherCommand] {
        plugins.flatMap { plugin in
            plugin.availableCommands.filter {
                $0.command.supportsBackground && plugin.configuration["$background." + $0.command.name]?.boolValue == true
            }
        }
    }

    func sync(model: LauncherModel, plugins: [InstalledPlugin], open: @escaping (PluginLauncherCommand) -> Void) {
        guard !stopped else { return }
        let active = Self.scheduled(plugins)
        for (id, entry) in entries where !active.contains(entry.command) {
            entry.stop()
            entries.removeValue(forKey: id)
        }
        for command in active where entries[command.id] == nil {
            let entry = Entry(command, open: open)
            entries[command.id] = entry
            if command.command.mode == .menuBar {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.button?.title = String(command.command.title.prefix(16))
                item.button?.toolTip = command.pluginName
                item.button?.target = entry
                item.button?.action = #selector(Entry.show)
                entry.item = item
            }
            entry.task = Task { [weak entry, weak model] in
                while !Task.isCancelled {
                    guard let model, let entry else { break }
                    if model.pluginScope?.pluginID != command.pluginID && model.headlessPlugin == nil {
                        let session = PluginUISession(command, model: model)
                        entry.session = session
                        defer { entry.session = nil }
                        do {
                            let title = try await session.runHeadless(background: true)
                            guard !Task.isCancelled else { break }
                            if let title, !title.isEmpty { entry.item?.button?.title = String(title.prefix(16)) }
                            entry.item?.button?.toolTip = command.pluginName
                        } catch {
                            entry.item?.button?.toolTip = error.localizedDescription
                        }
                    } else if command.command.interval == nil {
                        // This command has no next tick. Defer its initial render until idle.
                        do { try await Task.sleep(for: .seconds(1)) } catch { break }
                        continue
                    }
                    guard let interval = command.command.interval else { break }
                    do { try await Task.sleep(for: .seconds(interval)) } catch { break }
                }
            }
        }
    }
}
