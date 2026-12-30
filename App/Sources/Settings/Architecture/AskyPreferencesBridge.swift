import Adapters
import Contracts
import CryptoKit
import DirectActions
import Foundation
import LocalStore
import ToolService

/// Host implementation of `AskyPreferencesBridge` backed by `SettingsPreferences` on `@MainActor`.
///
/// Every mutation checks optimistic concurrency (`expectedRevision`), validates the whitelisted key
/// and value, routes through `AppModel.preferences` (so `AppAppearance`, `BrandTheme`,
/// `SurfaceCompatibility` and cloud sync update via the formal path), and reads back both the
/// persisted store and the live state. Any persistence failure rolls back with zero side effects.
final class AppPreferencesBridge: AskyPreferencesBridge, @unchecked Sendable {
    private static let appearanceValues = ["system", "light", "dark"]
    private static let orderedKeys = [
        "appearance",
        "brandColor",
        "liquidGlass",
        "useNumberGroupingSeparator",
        "defaultCurrencyCode",
        "defaultTimeZoneIdentifier",
        "screenColorFormat",
    ]

    private let store: LocalStore
    private let readLive: @MainActor @Sendable () -> SettingsPreferences?
    private let applyLive: @MainActor @Sendable (SettingsPreferences) throws -> SettingsPreferences

    init(
        store: LocalStore,
        readLive: @escaping @MainActor @Sendable () -> SettingsPreferences?,
        applyLive: @escaping @MainActor @Sendable (SettingsPreferences) throws -> SettingsPreferences
    ) {
        self.store = store
        self.readLive = readLive
        self.applyLive = applyLive
    }

    func descriptors() async -> [AskyPreferenceDescriptor] {
        await MainActor.run {
            let prefs = currentPreferences()
            let rev = Self.revision(for: prefs)
            return Self.orderedKeys.compactMap { Self.descriptor(for: $0, in: prefs, revision: rev) }
        }
    }

    func set(key: String, value: JSONValue, expectedRevision: String?) async throws -> AskyPreferenceMutation {
        try await mutate(key: key, expectedRevision: expectedRevision) { prefs in
            try Self.apply(key: key, value: value, to: &prefs)
        }
    }

    func reset(key: String, expectedRevision: String?) async throws -> AskyPreferenceMutation {
        let defaults = SettingsPreferences()
        guard let defaultValue = Self.value(for: key, in: defaults) else {
            throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
        }
        return try await mutate(key: key, expectedRevision: expectedRevision) { prefs in
            try Self.apply(key: key, value: defaultValue, to: &prefs)
        }
    }

    // MARK: - Mutation pipeline

    private func mutate(
        key: String,
        expectedRevision: String?,
        edit: @Sendable @escaping (inout SettingsPreferences) throws -> Void
    ) async throws -> AskyPreferenceMutation {
        try await MainActor.run {
            guard AskyPreferencesTool.allowedKeys.contains(key) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
            }
            let before = currentPreferences()
            let beforeRevision = Self.revision(for: before)
            if let expectedRevision {
                let trimmed = expectedRevision.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed == beforeRevision else {
                    throw ToolError(.conflict, CoreLocalization.text("偏好已被其他操作更新，请重新读取后再试"))
                }
            }
            guard let oldValue = Self.value(for: key, in: before) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
            }

            var updated = before
            try edit(&updated)
            guard let expectedNewValue = Self.value(for: key, in: updated) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
            }

            let liveAfter: SettingsPreferences
            do {
                liveAfter = try applyLive(updated)
            } catch let error as ToolError {
                throw error
            } catch {
                throw ToolError(.adapterFailure, error.localizedDescription)
            }

            let persistedPrefs = store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self)
            let persistedValue = persistedPrefs.flatMap { Self.value(for: key, in: $0) }
            guard persistedValue == expectedNewValue else {
                _ = try? applyLive(before)
                throw ToolError(.adapterFailure, CoreLocalization.text("偏好持久化失败，已回滚"))
            }

            let liveValue = Self.value(for: key, in: liveAfter)
            let applied = (liveValue == expectedNewValue) && Self.isAppliedLive(key: key, expected: expectedNewValue, prefs: liveAfter)
            let afterRevision = Self.revision(for: liveAfter)
            return AskyPreferenceMutation(
                key: key,
                oldValue: oldValue,
                newValue: expectedNewValue,
                persisted: true,
                applied: applied,
                revision: afterRevision,
                restartRequired: false
            )
        }
    }

    @MainActor
    private func currentPreferences() -> SettingsPreferences {
        if let live = readLive() { return live }
        return store.codableSetting(SettingsPreferences.key, as: SettingsPreferences.self) ?? SettingsPreferences()
    }

    // MARK: - Whitelisted schema & validation

    private static func descriptor(
        for key: String,
        in prefs: SettingsPreferences,
        revision: String
    ) -> AskyPreferenceDescriptor? {
        let defaults = SettingsPreferences()
        guard let current = value(for: key, in: prefs),
              let defaultValue = value(for: key, in: defaults) else { return nil }
        switch key {
        case "appearance":
            return AskyPreferenceDescriptor(
                key: key,
                type: "string",
                allowedValues: appearanceValues.map(JSONValue.string),
                value: current,
                defaultValue: defaultValue,
                revision: revision
            )
        case "brandColor":
            return AskyPreferenceDescriptor(
                key: key,
                type: "string",
                allowedValues: BrandColor.allCases.map { .string($0.rawValue) },
                value: current,
                defaultValue: defaultValue,
                revision: revision
            )
        case "liquidGlass", "useNumberGroupingSeparator":
            return AskyPreferenceDescriptor(
                key: key,
                type: "boolean",
                allowedValues: [.bool(false), .bool(true)],
                value: current,
                defaultValue: defaultValue,
                revision: revision
            )
        case "defaultCurrencyCode":
            return AskyPreferenceDescriptor(
                key: key,
                type: "string",
                allowedValues: CurrencyPresentation.allCodes.map(JSONValue.string),
                value: current,
                defaultValue: defaultValue,
                revision: revision
            )
        case "defaultTimeZoneIdentifier":
            return AskyPreferenceDescriptor(
                key: key,
                type: "string",
                allowedValues: nil,
                value: current,
                defaultValue: defaultValue,
                revision: revision
            )
        case "screenColorFormat":
            return AskyPreferenceDescriptor(
                key: key,
                type: "string",
                allowedValues: ScreenColorFormat.allCases.map { .string($0.rawValue) },
                value: current,
                defaultValue: defaultValue,
                revision: revision
            )
        default:
            return nil
        }
    }

    private static func value(for key: String, in prefs: SettingsPreferences) -> JSONValue? {
        switch key {
        case "appearance": .string(prefs.appearance)
        case "brandColor": .string(prefs.brandColor)
        case "liquidGlass": .bool(prefs.liquidGlass)
        case "useNumberGroupingSeparator": .bool(prefs.useNumberGroupingSeparator)
        case "defaultCurrencyCode": .string(prefs.defaultCurrencyCode)
        case "defaultTimeZoneIdentifier": .string(prefs.defaultTimeZoneIdentifier)
        case "screenColorFormat": .string(prefs.screenColorFormat.rawValue)
        default: nil
        }
    }

    private static func apply(key: String, value: JSONValue, to prefs: inout SettingsPreferences) throws {
        switch key {
        case "appearance":
            guard let text = value.stringValue, appearanceValues.contains(text) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", key))
            }
            prefs.appearance = text
        case "brandColor":
            guard let text = value.stringValue, BrandColor(rawValue: text) != nil else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", key))
            }
            prefs.brandColor = text
        case "liquidGlass":
            guard let flag = value.boolValue else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值类型不受支持：%@", key))
            }
            prefs.liquidGlass = flag
        case "useNumberGroupingSeparator":
            guard let flag = value.boolValue else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值类型不受支持：%@", key))
            }
            prefs.useNumberGroupingSeparator = flag
        case "defaultCurrencyCode":
            guard let text = value.stringValue, CurrencyPresentation.allCodes.contains(text) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", key))
            }
            prefs.defaultCurrencyCode = text
        case "defaultTimeZoneIdentifier":
            guard let text = value.stringValue, TimeZone.knownTimeZoneIdentifiers.contains(text) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", key))
            }
            prefs.defaultTimeZoneIdentifier = text
        case "screenColorFormat":
            guard let text = value.stringValue, let format = ScreenColorFormat(rawValue: text) else {
                throw ToolError(.invalidArguments, CoreLocalization.format("偏好值不在允许范围内：%@", key))
            }
            prefs.screenColorFormat = format
        default:
            throw ToolError(.invalidArguments, CoreLocalization.format("不支持的偏好键：%@", key))
        }
    }

    @MainActor
    private static func isAppliedLive(key: String, expected: JSONValue, prefs: SettingsPreferences) -> Bool {
        switch key {
        case "brandColor":
            return expected.stringValue == BrandTheme.shared.color.rawValue
        case "liquidGlass":
            return expected.boolValue == SurfaceCompatibility.state.liquidGlassEnabled
        default:
            return value(for: key, in: prefs) == expected
        }
    }

    static func revision(for prefs: SettingsPreferences) -> String {
        let canonical = [
            "appearance=\(prefs.appearance)",
            "brandColor=\(prefs.brandColor)",
            "liquidGlass=\(prefs.liquidGlass)",
            "useNumberGroupingSeparator=\(prefs.useNumberGroupingSeparator)",
            "defaultCurrencyCode=\(prefs.defaultCurrencyCode)",
            "defaultTimeZoneIdentifier=\(prefs.defaultTimeZoneIdentifier)",
            "screenColorFormat=\(prefs.screenColorFormat.rawValue)",
        ].joined(separator: "\n")
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
