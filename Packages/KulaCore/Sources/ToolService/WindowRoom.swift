import Contracts
import CoreGraphics
import Foundation

/// Normalized rectangle in Accessibility display visible-frame coordinates (`0.0...1.0`, top-left origin, +Y down).
public struct WindowRoomNormalizedRect: Codable, Equatable, Hashable, Sendable {
    public static let minimumExtent: Double = 0.08

    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(frame: CGRect, in visibleFrame: CGRect) {
        guard visibleFrame.width > 0, visibleFrame.height > 0,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite else {
            self = .full
            return
        }
        let raw = Self(
            x: Double((frame.minX - visibleFrame.minX) / visibleFrame.width),
            y: Double((frame.minY - visibleFrame.minY) / visibleFrame.height),
            width: Double(frame.width / visibleFrame.width),
            height: Double(frame.height / visibleFrame.height)
        )
        self = raw.clamped()
    }

    public static let full = Self(x: 0, y: 0, width: 1, height: 1)
    public static let leftHalf = Self(x: 0, y: 0, width: 0.5, height: 1)
    public static let rightHalf = Self(x: 0.5, y: 0, width: 0.5, height: 1)

    /// Clamps origin and size into `[0, 1]` while preserving finite, non-degenerate extents inside the screen.
    public func clamped() -> Self {
        let safeW = width.isFinite ? min(1, max(Self.minimumExtent, width)) : 1
        let safeH = height.isFinite ? min(1, max(Self.minimumExtent, height)) : 1
        let safeX = x.isFinite ? min(max(0, x), 1 - safeW) : 0
        let safeY = y.isFinite ? min(max(0, y), 1 - safeH) : 0
        return Self(x: safeX, y: safeY, width: safeW, height: safeH)
    }

    public var percentSummary: String {
        let c = clamped()
        let xPct = Int((c.x * 100).rounded())
        let yPct = Int((c.y * 100).rounded())
        let wPct = Int((c.width * 100).rounded())
        let hPct = Int((c.height * 100).rounded())
        return "\(wPct)% × \(hPct)% (\(xPct)%, \(yPct)%)"
    }
}

/// Identifies which display a Room item targets, with automatic fallback to the primary display if disconnected.
public enum WindowRoomDisplayTarget: Codable, Equatable, Hashable, Sendable {
    case primary
    case display(id: Int, localizedName: String?, orderedIndex: Int)

    private enum CodingKeys: String, CodingKey {
        case kind, id, localizedName, orderedIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "primary"
        switch kind {
        case "display":
            let id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
            let name = try c.decodeIfPresent(String.self, forKey: .localizedName)
            let index = try c.decodeIfPresent(Int.self, forKey: .orderedIndex) ?? 0
            self = .display(id: id, localizedName: name, orderedIndex: index)
        default:
            self = .primary
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .primary:
            try c.encode("primary", forKey: .kind)
        case .display(let id, let localizedName, let orderedIndex):
            try c.encode("display", forKey: .kind)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(localizedName, forKey: .localizedName)
            try c.encode(orderedIndex, forKey: .orderedIndex)
        }
    }
}

/// Target placement for a Room item: either a reusable tiling preset or a captured normalized rectangle.
public enum WindowRoomPlacement: Codable, Equatable, Hashable, Sendable {
    case preset(WindowTilingCommandID)
    case relative(WindowRoomNormalizedRect)

    /// Tiling presets meaningful as static Room placements (excludes relative nudges, display moves, restore, fullscreen).
    public static let availablePresets: [WindowTilingCommandID] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf,
        .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
        .firstThird, .centerThird, .lastThird,
        .firstTwoThirds, .lastTwoThirds,
        .topLeftSixth, .topCenterSixth, .topRightSixth,
        .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
        .firstFourth, .secondFourth, .thirdFourth, .lastFourth,
        .centerThreeFourths, .firstThreeFourths, .lastThreeFourths,
        .maximize, .almostMaximize, .reasonableSize,
        .center, .centerHalf, .centerTwoThirds,
    ]

    private enum CodingKeys: String, CodingKey {
        case kind, preset, rect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "relative"
        switch kind {
        case "preset":
            if let cmd = try c.decodeIfPresent(WindowTilingCommandID.self, forKey: .preset) {
                self = .preset(cmd)
            } else {
                self = .preset(.maximize)
            }
        default:
            let rect = try c.decodeIfPresent(WindowRoomNormalizedRect.self, forKey: .rect) ?? .full
            self = .relative(rect.clamped())
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .preset(let command):
            try c.encode("preset", forKey: .kind)
            try c.encode(command, forKey: .preset)
        case .relative(let rect):
            try c.encode("relative", forKey: .kind)
            try c.encode(rect, forKey: .rect)
        }
    }
}

/// One application window slot inside a multi-window Room layout.
public struct WindowRoomItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var bundleIdentifier: String
    public var applicationName: String
    public var applicationPath: String?
    public var windowTitleHint: String?
    public var windowIndex: Int
    public var display: WindowRoomDisplayTarget
    public var placement: WindowRoomPlacement
    public var usesPreferredGap = true

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        applicationName: String,
        applicationPath: String? = nil,
        windowTitleHint: String? = nil,
        windowIndex: Int = 0,
        display: WindowRoomDisplayTarget = .primary,
        placement: WindowRoomPlacement = .preset(.leftHalf)
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.applicationPath = applicationPath
        self.windowTitleHint = windowTitleHint
        self.windowIndex = max(0, windowIndex)
        self.display = display
        self.placement = placement
    }

    private enum CodingKeys: String, CodingKey {
        case id, bundleIdentifier, applicationName, applicationPath
        case windowTitleHint, windowIndex, display, placement, usesPreferredGap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier) ?? ""
        applicationName = try c.decodeIfPresent(String.self, forKey: .applicationName) ?? ""
        applicationPath = try c.decodeIfPresent(String.self, forKey: .applicationPath)
        windowTitleHint = try c.decodeIfPresent(String.self, forKey: .windowTitleHint)
        windowIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .windowIndex) ?? 0)
        display = try c.decodeIfPresent(WindowRoomDisplayTarget.self, forKey: .display) ?? .primary
        usesPreferredGap = try c.decodeIfPresent(Bool.self, forKey: .usesPreferredGap) ?? true
        placement = try c.decodeIfPresent(WindowRoomPlacement.self, forKey: .placement) ?? .preset(.maximize)
    }
}

/// Named multi-window workspace layout ("Room") that can be restored in one step.
public struct WindowRoom: Codable, Identifiable, Equatable, Hashable, Sendable {
    public static let defaultIconSymbol = "rectangle.3.group"

    public var id: UUID
    public var name: String
    public var iconSymbol: String
    public var items: [WindowRoomItem]
    public var autoLaunchMissingApps: Bool
    public var hideOtherWindows: Bool
    public var isEnabled: Bool
    public var keyword: String?
    public var hotKey: WindowShortcutSpec?

    public init(
        id: UUID = UUID(),
        name: String,
        iconSymbol: String = Self.defaultIconSymbol,
        items: [WindowRoomItem] = [],
        autoLaunchMissingApps: Bool = true,
        hideOtherWindows: Bool = false,
        isEnabled: Bool = true,
        keyword: String? = nil,
        hotKey: WindowShortcutSpec? = nil
    ) {
        self.id = id
        self.name = name
        self.iconSymbol = iconSymbol.isEmpty ? Self.defaultIconSymbol : iconSymbol
        self.items = items
        self.autoLaunchMissingApps = autoLaunchMissingApps
        self.hideOtherWindows = hideOtherWindows
        self.isEnabled = isEnabled
        self.keyword = keyword
        self.hotKey = hotKey
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, iconSymbol, items
        case autoLaunchMissingApps, hideOtherWindows, isEnabled, keyword, hotKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let rawIcon = try c.decodeIfPresent(String.self, forKey: .iconSymbol) ?? Self.defaultIconSymbol
        iconSymbol = rawIcon.isEmpty ? Self.defaultIconSymbol : rawIcon
        items = try c.decodeIfPresent([WindowRoomItem].self, forKey: .items) ?? []
        autoLaunchMissingApps = try c.decodeIfPresent(Bool.self, forKey: .autoLaunchMissingApps) ?? true
        hideOtherWindows = try c.decodeIfPresent(Bool.self, forKey: .hideOtherWindows) ?? false
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword)
        hotKey = try c.decodeIfPresent(WindowShortcutSpec.self, forKey: .hotKey)
    }

    /// Unique ordered application names for concise subtitle presentation.
    public var uniqueApplicationNames: [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for item in items {
            let trimmed = item.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            names.append(trimmed)
        }
        return names
    }
}

/// Curated SF Symbols offered in the Room editor dialog.
public enum WindowRoomIconCatalog {
    public static let curatedSymbols: [String] = [
        "rectangle.3.group",
        "picker-split",
        "macwindow.on.rectangle",
        "square.grid.2x2",
        "picker-workspace",
        "chevron.left.forwardslash.chevron.right",
        "terminal",
        "doc.text",
        "book",
        "paintbrush",
        "video",
        "bubble.left.and.bubble.right",
        "tray.full",
        "picker-mail",
        "picker-note",
        "sparkles",
    ]
}

/// Live window candidate captured from the user's desktop for building a Room.
public struct WindowRoomCapturedWindow: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let bundleIdentifier: String
    public let applicationName: String
    public let applicationPath: String
    public let windowTitle: String
    public let frame: CGRect
    public let display: WindowRoomDisplayTarget
    public let displayName: String
    public let normalizedRect: WindowRoomNormalizedRect
    public let isFullScreen: Bool
    public let appRank: Int

    public init(
        id: String,
        bundleIdentifier: String,
        applicationName: String,
        applicationPath: String,
        windowTitle: String,
        frame: CGRect,
        display: WindowRoomDisplayTarget,
        displayName: String,
        normalizedRect: WindowRoomNormalizedRect,
        isFullScreen: Bool,
        appRank: Int
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.applicationPath = applicationPath
        self.windowTitle = windowTitle
        self.frame = frame
        self.display = display
        self.displayName = displayName
        self.normalizedRect = normalizedRect
        self.isFullScreen = isFullScreen
        self.appRank = appRank
    }
}

/// Outcome for a single item during Room restoration.
public enum WindowRoomItemOutcome: Equatable, Sendable {
    case placed(fellBackToPrimary: Bool)
    case launchedAndPlaced(fellBackToPrimary: Bool)
    case degradedNotResizable(fellBackToPrimary: Bool)
    case skippedFullScreen
    case skippedNotRunning
    case skippedNotMovable
    case skippedUnavailable
}

/// Per-item execution result included in `WindowRoomRestoreReport`.
public struct WindowRoomItemResult: Equatable, Sendable {
    public let itemID: UUID
    public let applicationName: String
    public let bundleIdentifier: String
    public let outcome: WindowRoomItemOutcome

    public init(itemID: UUID, applicationName: String, bundleIdentifier: String, outcome: WindowRoomItemOutcome) {
        self.itemID = itemID
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
        self.outcome = outcome
    }
}

/// Aggregated result returned after restoring a `WindowRoom`.
public struct WindowRoomRestoreReport: Equatable, Sendable {
    public let roomID: UUID
    public let roomName: String
    public let results: [WindowRoomItemResult]
    public let hiddenOtherAppCount: Int

    public init(roomID: UUID, roomName: String, results: [WindowRoomItemResult], hiddenOtherAppCount: Int = 0) {
        self.roomID = roomID
        self.roomName = roomName
        self.results = results
        self.hiddenOtherAppCount = hiddenOtherAppCount
    }

    public var placedCount: Int {
        results.reduce(0) { count, item in
            switch item.outcome {
            case .placed, .launchedAndPlaced, .degradedNotResizable:
                return count + 1
            default:
                return count
            }
        }
    }

    public var launchedCount: Int {
        results.reduce(0) { count, item in
            if case .launchedAndPlaced = item.outcome { return count + 1 }
            return count
        }
    }

    public var degradedCount: Int {
        results.reduce(0) { count, item in
            if case .degradedNotResizable = item.outcome { return count + 1 }
            return count
        }
    }

    public var primaryFallbackCount: Int {
        results.reduce(0) { count, item in
            switch item.outcome {
            case .placed(true), .launchedAndPlaced(true), .degradedNotResizable(true):
                return count + 1
            default:
                return count
            }
        }
    }

    public var skippedFullScreenCount: Int {
        results.filter { $0.outcome == .skippedFullScreen }.count
    }

    public var skippedNotRunningCount: Int {
        results.filter { $0.outcome == .skippedNotRunning }.count
    }

    public var skippedUnavailableCount: Int {
        results.filter { $0.outcome == .skippedUnavailable || $0.outcome == .skippedNotMovable }.count
    }

    public var hasWarnings: Bool {
        skippedFullScreenCount > 0 || skippedNotRunningCount > 0 || skippedUnavailableCount > 0 || degradedCount > 0
    }
}

/// Pure name, app-name, discovery-keyword, and Pinyin matcher for saved Rooms in Launcher & Settings.
public enum WindowRoomMatcher {
    public struct Match: Equatable, Sendable {
        public let room: WindowRoom
        public let score: Int

        public init(room: WindowRoom, score: Int) {
            self.room = room
            self.score = score
        }
    }

    public static let discoveryKeywords: Set<String> = [
        "room", "rooms", "workspace", "layout", "scene",
        "场景", "工作区", "多窗口", "布局", "窗口场景",
        "changjing", "cj", "gongzuoqu", "gzq", "buju", "bj",
    ]

    public static let captureCommandKeywords: Set<String> = [
        "room", "rooms", "capture room", "new room", "save room",
        "新建场景", "捕获场景", "保存场景", "窗口场景", "多窗口场景", "工作区布局",
        "xinjianchangjing", "buhuochangjing", "baocunchangjing", "changjing",
    ]

    public static func matchesCaptureCommand(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lowered = trimmed.lowercased()
        if captureCommandKeywords.contains(lowered) { return true }
        let title = "捕获当前窗口为场景"
        if title.localizedStandardContains(trimmed) { return true }
        return PinyinMatcher.matches(trimmed, in: title)
    }

    public static func match(query: String, in rooms: [WindowRoom]) -> [Match] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lowered = trimmed.lowercased()
        let isDiscovery = discoveryKeywords.contains(lowered)
        let pinyinQuery = PinyinMatcher.normalizeQuery(trimmed)

        var matches: [Match] = []
        for room in rooms where room.isEnabled {
            let name = room.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let score: Int?
            if room.keyword?.caseInsensitiveCompare(trimmed) == .orderedSame {
                score = 120
            } else if name.caseInsensitiveCompare(trimmed) == .orderedSame {
                score = 115
            } else if name.localizedStandardContains(trimmed) {
                score = 100
            } else if let pinyinQuery,
                      let candidate = PinyinCandidate(name),
                      PinyinMatcher.matchesCommandName(queryBytes: pinyinQuery, in: candidate) {
                score = 95
            } else if PinyinMatcher.matches(trimmed, in: name) {
                score = 90
            } else if room.items.contains(where: { $0.applicationName.localizedStandardContains(trimmed) }) {
                score = 85
            } else if isDiscovery {
                score = 82
            } else {
                score = nil
            }

            if let score {
                matches.append(Match(room: room, score: score))
            }
        }
        return matches.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.room.name.localizedCaseInsensitiveCompare(rhs.room.name) == .orderedAscending
        }
    }
}
