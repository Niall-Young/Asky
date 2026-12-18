import AppKit
import Carbon.HIToolbox

@MainActor
enum KeyboardInputSources {
    static let enabledDidChange = Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)
    static let selectionDidChange = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    private static func enabled() -> [TISInputSource] {
        let filter: [String: Any] = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsSelectCapable as String: true
        ]
        return TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    }

    private static func string(_ key: CFString, of source: TISInputSource) -> String? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    static func choices() -> [(String, String)] {
        enabled().compactMap { source in
            guard let id = string(kTISPropertyInputSourceID, of: source),
                  let name = string(kTISPropertyLocalizedName, of: source) else { return nil }
            return (id, name)
        }
    }

    static func currentID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return string(kTISPropertyInputSourceID, of: source)
    }

    static func select(_ id: String) -> Bool {
        guard let source = enabled().first(where: { string(kTISPropertyInputSourceID, of: $0) == id }) else { return false }
        return TISSelectInputSource(source) == noErr
    }
}

/// Only undo a switch made by this presentation. A manual switch, even back
/// to the configured source, relinquishes restoration until the next open.
@MainActor
final class LauncherInputSourceSession {
    private let currentID: @MainActor () -> String?
    private let select: @MainActor (String) -> Bool
    private var pending: (original: String, target: String)?
    private var restoration: (original: String, target: String)?
    private var observer: NSObjectProtocol?

    init(currentID: @escaping @MainActor () -> String? = KeyboardInputSources.currentID,
         select: @escaping @MainActor (String) -> Bool = KeyboardInputSources.select) {
        self.currentID = currentID
        self.select = select
    }

    func prepare(target: String?) {
        guard let target, let original = currentID() else { return }
        pending = (original, target)
    }

    func searchFieldDidFocus() {
        guard let request = pending else { return }
        pending = nil
        guard let current = currentID(), current != request.target, select(request.target),
              request.original != request.target else { return }
        restoration = request
        observer = DistributedNotificationCenter.default().addObserver(
            forName: KeyboardInputSources.selectionDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.selectionDidChange() }
        }
    }

    func selectionDidChange() {
        guard let restoration, currentID() != restoration.target else { return }
        stopObserving()
    }

    func finish() {
        pending = nil
        let request = restoration
        stopObserving()
        guard let request, currentID() == request.target else { return }
        _ = select(request.original)
    }

    private func stopObserving() {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        restoration = nil
    }
}
