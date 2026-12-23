import Foundation
import ToolService

/// Tracks post-update "What's New" badge visibility and prefetches release notes
/// so pressing Return in an empty Launcher opens the changelog immediately.
@MainActor @Observable
final class AppChangelogController {
    typealias CachedNotesLoader = @Sendable (String) -> AppReleaseNotes?
    typealias CachedNotesSaver = @Sendable (AppReleaseNotes) -> Void
    typealias RemoteNotesLoader = @Sendable (String?, Bool, Bool) async throws -> AppReleaseNotes

    private enum Keys {
        static let lastLaunchedVersion = "Asky.changelog.lastLaunchedVersion"
        static let pendingVersion = "Asky.changelog.pendingVersion"
        static let installedVersion = "Asky.changelog.installedVersion"
    }

    private(set) var pendingBadgeVersion: String?
    private(set) var prefetchedNotes: AppReleaseNotes?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let loadCached: CachedNotesLoader
    @ObservationIgnored private let saveCached: CachedNotesSaver
    @ObservationIgnored private let fetchRemote: RemoteNotesLoader
    @ObservationIgnored private var prefetchTask: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        loadCached: @escaping CachedNotesLoader = { ToolService.cachedAppReleaseNotes(forVersion: $0) },
        saveCached: @escaping CachedNotesSaver = { ToolService.cacheAppReleaseNotes($0) },
        fetchRemote: @escaping RemoteNotesLoader = { version, fallbackToLatest, ignoreCache in
            try await ToolService.fetchAppReleaseNotes(
                forVersion: version,
                fallbackToLatest: fallbackToLatest,
                ignoreCache: ignoreCache
            )
        }
    ) {
        self.defaults = defaults
        self.loadCached = loadCached
        self.saveCached = saveCached
        self.fetchRemote = fetchRemote
    }

    /// Called right before installing a staged update so the relaunched version
    /// knows it just updated and already has release notes cached locally.
    func recordInstalledUpdate(_ release: AppRelease) {
        let version = AppUpdate.normalizedVersion(release.version)
        guard !version.isEmpty else { return }
        defaults.set(version, forKey: Keys.installedVersion)
        if let notes = release.releaseNotes {
            saveCached(notes)
        }
    }

    /// Evaluates whether the running app was just updated since its last launch.
    /// Fresh installs only record the current version and never show an update badge.
    func evaluateLaunch(
        currentVersion: String = ToolService.currentAppVersion,
        previewVersion: String? = nil
    ) {
        prefetchTask?.cancel()
        prefetchTask = nil

        #if DEBUG
        let debugPreview = (previewVersion ?? ProcessInfo.processInfo.environment["ASKY_PREVIEW_UPDATE_VERSION"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let debugPreview, !debugPreview.isEmpty {
            let normalized = AppUpdate.normalizedVersion(debugPreview)
            pendingBadgeVersion = normalized
            prefetchedNotes = loadCached(normalized)
            prefetchNotes(forVersion: normalized, fallbackToLatest: true)
            return
        }
        #endif

        let current = AppUpdate.normalizedVersion(currentVersion)
        guard !current.isEmpty else {
            pendingBadgeVersion = nil
            prefetchedNotes = nil
            return
        }

        let lastLaunched = defaults.string(forKey: Keys.lastLaunchedVersion)
        let installed = defaults.string(forKey: Keys.installedVersion)
        let storedPending = defaults.string(forKey: Keys.pendingVersion)

        if installed != nil {
            defaults.removeObject(forKey: Keys.installedVersion)
        }

        let upgradedInApp = installed.map { AppUpdate.normalizedVersion($0) == current } ?? false
        let upgradedManually = lastLaunched.map { AppUpdate.isNewer(current, than: $0) } ?? false

        if upgradedInApp || upgradedManually {
            pendingBadgeVersion = current
            defaults.set(current, forKey: Keys.pendingVersion)
        } else if let storedPending, AppUpdate.normalizedVersion(storedPending) == current {
            pendingBadgeVersion = current
        } else {
            pendingBadgeVersion = nil
            defaults.removeObject(forKey: Keys.pendingVersion)
        }

        defaults.set(current, forKey: Keys.lastLaunchedVersion)

        if let pending = pendingBadgeVersion {
            prefetchedNotes = loadCached(pending)
            if prefetchedNotes == nil {
                prefetchNotes(forVersion: pending, fallbackToLatest: false)
            }
        } else {
            prefetchedNotes = nil
        }
    }

    func markBadgeSeen() {
        pendingBadgeVersion = nil
        defaults.removeObject(forKey: Keys.pendingVersion)
    }

    func cachedNotes(forVersion version: String) -> AppReleaseNotes? {
        let normalized = AppUpdate.normalizedVersion(version)
        if let prefetchedNotes, AppUpdate.normalizedVersion(prefetchedNotes.version) == normalized {
            return prefetchedNotes
        }
        return loadCached(normalized)
    }

    func loadNotes(forVersion version: String?, fallbackToLatest: Bool, ignoreCache: Bool = false) async throws -> AppReleaseNotes {
        if !ignoreCache, let version, let cached = cachedNotes(forVersion: version) {
            return cached
        }
        let notes = try await fetchRemote(version, fallbackToLatest, ignoreCache)
        if let pending = pendingBadgeVersion, AppUpdate.normalizedVersion(notes.version) == pending {
            prefetchedNotes = notes
        }
        return notes
    }

    private func prefetchNotes(forVersion version: String, fallbackToLatest: Bool) {
        prefetchTask?.cancel()
        prefetchTask = Task { [weak self] in
            guard let self else { return }
            guard let notes = try? await self.fetchRemote(version, fallbackToLatest, false),
                  !Task.isCancelled else { return }
            self.prefetchedNotes = notes
        }
    }
}
