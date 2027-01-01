import Carbon.HIToolbox
import Foundation

/// Core window split-screen and placement commands supported by Asky.
public enum WindowTilingCommandID: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    // Halves
    case leftHalf = "left-half"
    case rightHalf = "right-half"
    case topHalf = "top-half"
    case bottomHalf = "bottom-half"

    // Quarters
    case topLeftQuarter = "top-left-quarter"
    case topRightQuarter = "top-right-quarter"
    case bottomLeftQuarter = "bottom-left-quarter"
    case bottomRightQuarter = "bottom-right-quarter"

    // Sixths and fourths
    case topLeftSixth = "top-left-sixth"
    case topCenterSixth = "top-center-sixth"
    case topRightSixth = "top-right-sixth"
    case bottomLeftSixth = "bottom-left-sixth"
    case bottomCenterSixth = "bottom-center-sixth"
    case bottomRightSixth = "bottom-right-sixth"
    case firstFourth = "first-fourth"
    case secondFourth = "second-fourth"
    case thirdFourth = "third-fourth"
    case lastFourth = "last-fourth"
    case centerThreeFourths = "center-three-fourths"
    case firstThreeFourths = "first-three-fourths"
    case lastThreeFourths = "last-three-fourths"

    // Thirds
    case firstThird = "first-third"
    case centerThird = "center-third"
    case lastThird = "last-third"
    case firstTwoThirds = "first-two-thirds"
    case lastTwoThirds = "last-two-thirds"

    // Sizing
    case maximize
    case almostMaximize = "almost-maximize"
    case reasonableSize = "reasonable-size"
    case maximizeHeight = "maximize-height"
    case maximizeWidth = "maximize-width"
    case center
    case centerHalf = "center-half"
    case centerTwoThirds = "center-two-thirds"
    case makeLarger = "make-larger"
    case makeSmaller = "make-smaller"
    case restore

    // Moving & Displays
    case moveLeft = "move-left"
    case moveRight = "move-right"
    case moveUp = "move-up"
    case moveDown = "move-down"
    case moveToLeftEdge = "move-to-left-edge"
    case moveToRightEdge = "move-to-right-edge"
    case moveToTopEdge = "move-to-top-edge"
    case moveToBottomEdge = "move-to-bottom-edge"
    case previousDisplay = "previous-display"
    case nextDisplay = "next-display"

    // Desktop Spaces
    case previousSpace = "previous-space"
    case nextSpace = "next-space"
    case moveToPreviousSpace = "move-to-previous-space"
    case moveToNextSpace = "move-to-next-space"

    // Fullscreen
    case toggleFullscreen = "toggle-fullscreen"

    public var id: String { rawValue }

    /// `-1` for the previous and `1` for the next Space; `nil` for commands that do not change Spaces.
    public var spaceDirection: Int? {
        switch self {
        case .previousSpace, .moveToPreviousSpace: -1
        case .nextSpace, .moveToNextSpace: 1
        default: nil
        }
    }

    /// `true` when the command carries the target window along to the adjacent Space.
    public var movesWindowAcrossSpaces: Bool { self == .moveToPreviousSpace || self == .moveToNextSpace }

    /// `true` when the Settings row offers the "create a Space at the end" option.
    public var offersSpaceCreationOption: Bool { self == .moveToNextSpace }
}

public enum WindowTilingCommandKind: String, Sendable {
    case geometry
    case restore
    case fullscreen
    case space
}

public enum WindowTilingCommandGroup: String, CaseIterable, Identifiable, Sendable {
    case halves
    case quarters
    case sixths
    case fourths
    case thirds
    case sizing
    case moving
    case spaces
    case fullscreen

    public var id: String { rawValue }

    /// Localization key in `Localizable.strings` (Chinese base).
    public var titleKey: String {
        switch self {
        case .halves: "二分屏"
        case .quarters: "四分屏"
        case .sixths: "六分屏"
        case .fourths: "四等列与四分之三"
        case .thirds: "三分屏"
        case .sizing: "尺寸与居中"
        case .moving: "移动与跨屏"
        case .spaces: "桌面空间"
        case .fullscreen: "全屏"
        }
    }
}

public struct WindowTilingCommand: Identifiable, Hashable, Sendable {
    public let id: WindowTilingCommandID
    /// Chinese base key used with `NSLocalizedString` in the App bundle.
    public let titleKey: String
    /// English search title so English queries always match regardless of UI language.
    public let englishTitle: String
    /// Additional default search tokens (e.g. `prev`/`next` for display moves).
    public let sfSymbol: String
    public let kind: WindowTilingCommandKind
    public let group: WindowTilingCommandGroup
    public let cyclesOnRepeat: Bool
    /// `false` for pure translations (`move*`, `center`), so AX never writes `kAXSizeAttribute`.
    public let resizes: Bool

    public init(
        id: WindowTilingCommandID,
        titleKey: String,
        englishTitle: String,
        sfSymbol: String,
        kind: WindowTilingCommandKind,
        group: WindowTilingCommandGroup,
        cyclesOnRepeat: Bool,
        resizes: Bool
    ) {
        self.id = id
        self.titleKey = titleKey
        self.englishTitle = englishTitle
        self.sfSymbol = sfSymbol
        self.kind = kind
        self.group = group
        self.cyclesOnRepeat = cyclesOnRepeat
        self.resizes = resizes
    }
}

public enum WindowTilingCatalog {
    public static let discovery: Set<String> = ["分屏", "窗口分屏", "fenping", "fp", "split", "tile"]
    public static let defaultAliases: [WindowTilingCommandID: String] = [
        .leftHalf: "left", .rightHalf: "right", .topHalf: "top", .bottomHalf: "bottom",
        .maximize: "max", .restore: "undo", .previousDisplay: "prev", .nextDisplay: "next", .toggleFullscreen: "fullscreen"
    ]
    public static let menu: [WindowTilingCommandID] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf, .maximize, .almostMaximize, .center, .restore,
        .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds,
    ]

    public static let cyclingCommandIDs: Set<WindowTilingCommandID> = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf,
        .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter,
    ]

    public static let moveOnlyCommandIDs: Set<WindowTilingCommandID> = [
        .center,
        .moveLeft, .moveRight, .moveUp, .moveDown,
        .moveToLeftEdge, .moveToRightEdge, .moveToTopEdge, .moveToBottomEdge,
    ]

    /// Commands that switch Spaces instead of changing window geometry.
    public static let spaceCommandIDs: Set<WindowTilingCommandID> = [
        .previousSpace, .nextSpace, .moveToPreviousSpace, .moveToNextSpace,
    ]

    public static let all: [WindowTilingCommand] = WindowTilingCommandID.allCases.map { id in
        let meta = metadata(for: id)
        return WindowTilingCommand(
            id: id,
            titleKey: meta.titleKey,
            englishTitle: meta.englishTitle,
            sfSymbol: meta.sfSymbol,
            kind: kind(for: id),
            group: group(for: id),
            cyclesOnRepeat: cyclingCommandIDs.contains(id),
            resizes: !moveOnlyCommandIDs.contains(id) && !spaceCommandIDs.contains(id)
        )
    }

    private static let byID: [WindowTilingCommandID: WindowTilingCommand] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    public static func command(_ id: WindowTilingCommandID) -> WindowTilingCommand {
        byID[id]!
    }

    public static func command(rawValue: String) -> WindowTilingCommand? {
        WindowTilingCommandID(rawValue: rawValue).flatMap { byID[$0] }
    }

    public static func grouped() -> [(group: WindowTilingCommandGroup, commands: [WindowTilingCommand])] {
        WindowTilingCommandGroup.allCases.compactMap { group in
            let items = all.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }

    private static func kind(for id: WindowTilingCommandID) -> WindowTilingCommandKind {
        switch id {
        case .restore: .restore
        case .toggleFullscreen: .fullscreen
        case .previousSpace, .nextSpace, .moveToPreviousSpace, .moveToNextSpace: .space
        default: .geometry
        }
    }

    private static func group(for id: WindowTilingCommandID) -> WindowTilingCommandGroup {
        switch id {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: .halves
        case .topLeftQuarter, .topRightQuarter, .bottomLeftQuarter, .bottomRightQuarter: .quarters
        case .topLeftSixth, .topCenterSixth, .topRightSixth,
             .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth: .sixths
        case .firstFourth, .secondFourth, .thirdFourth, .lastFourth,
             .centerThreeFourths, .firstThreeFourths, .lastThreeFourths: .fourths
        case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds: .thirds
        case .maximize, .almostMaximize, .reasonableSize, .maximizeHeight, .maximizeWidth,
             .center, .centerHalf, .centerTwoThirds, .makeLarger, .makeSmaller, .restore: .sizing
        case .moveLeft, .moveRight, .moveUp, .moveDown,
             .moveToLeftEdge, .moveToRightEdge, .moveToTopEdge, .moveToBottomEdge,
             .previousDisplay, .nextDisplay: .moving
        case .previousSpace, .nextSpace, .moveToPreviousSpace, .moveToNextSpace: .spaces
        case .toggleFullscreen: .fullscreen
        }
    }

    private static func metadata(for id: WindowTilingCommandID) -> (titleKey: String, englishTitle: String, sfSymbol: String) {
        switch id {
        case .leftHalf: ("左半屏", "Left Half", "rectangle.lefthalf.filled")
        case .rightHalf: ("右半屏", "Right Half", "rectangle.righthalf.filled")
        case .topHalf: ("上半屏", "Top Half", "rectangle.tophalf.filled")
        case .bottomHalf: ("下半屏", "Bottom Half", "rectangle.bottomhalf.filled")
        case .topLeftQuarter: ("左上四分屏", "Top Left Quarter", "rectangle.inset.topleading.filled")
        case .topRightQuarter: ("右上四分屏", "Top Right Quarter", "rectangle.inset.toptrailing.filled")
        case .bottomLeftQuarter: ("左下四分屏", "Bottom Left Quarter", "rectangle.inset.bottomleading.filled")
        case .bottomRightQuarter: ("右下四分屏", "Bottom Right Quarter", "rectangle.inset.bottomtrailing.filled")
        case .topLeftSixth: ("左上六分之一", "Top Left Sixth", "rectangle.leadingthird.inset.filled")
        case .topCenterSixth: ("中上六分之一", "Top Center Sixth", "rectangle.center.inset.filled")
        case .topRightSixth: ("右上六分之一", "Top Right Sixth", "rectangle.trailingthird.inset.filled")
        case .bottomLeftSixth: ("左下六分之一", "Bottom Left Sixth", "rectangle.leadingthird.inset.filled")
        case .bottomCenterSixth: ("中下六分之一", "Bottom Center Sixth", "rectangle.center.inset.filled")
        case .bottomRightSixth: ("右下六分之一", "Bottom Right Sixth", "rectangle.trailingthird.inset.filled")
        case .firstFourth: ("第一列 ¼", "First Fourth", "rectangle.split.3x1")
        case .secondFourth: ("第二列 ¼", "Second Fourth", "rectangle.split.3x1")
        case .thirdFourth: ("第三列 ¼", "Third Fourth", "rectangle.split.3x1")
        case .lastFourth: ("第四列 ¼", "Last Fourth", "rectangle.split.3x1")
        case .centerThreeFourths: ("居中四分之三", "Center Three Fourths", "rectangle.split.3x1")
        case .firstThreeFourths: ("左侧四分之三", "First Three Fourths", "rectangle.lefthalf.inset.filled")
        case .lastThreeFourths: ("右侧四分之三", "Last Three Fourths", "rectangle.righthalf.inset.filled")
        case .firstThird: ("左侧三分屏", "First Third", "rectangle.leadingthird.inset.filled")
        case .centerThird: ("中间三分屏", "Center Third", "rectangle.center.inset.filled")
        case .lastThird: ("右侧三分屏", "Last Third", "rectangle.trailingthird.inset.filled")
        case .firstTwoThirds: ("左侧三分之二", "First Two Thirds", "rectangle.leadingthird.inset.filled")
        case .lastTwoThirds: ("右侧三分之二", "Last Two Thirds", "rectangle.trailingthird.inset.filled")
        case .maximize: ("最大化", "Maximize", "arrow.up.left.and.arrow.down.right")
        case .almostMaximize: ("近乎最大化", "Almost Maximize", "rectangle.inset.filled")
        case .reasonableSize: ("适中尺寸", "Reasonable Size", "macwindow")
        case .maximizeHeight: ("高度最大化", "Maximize Height", "arrow.up.and.down")
        case .maximizeWidth: ("宽度最大化", "Maximize Width", "arrow.left.and.right")
        case .center: ("居中", "Center", "rectangle.center.inset.filled")
        case .centerHalf: ("居中半宽", "Center Half", "rectangle.split.3x1")
        case .centerTwoThirds: ("居中三分之二", "Center Two Thirds", "rectangle.split.3x1.fill")
        case .makeLarger: ("放大窗口", "Make Larger", "plus.magnifyingglass")
        case .makeSmaller: ("缩小窗口", "Make Smaller", "minus.magnifyingglass")
        case .restore: ("恢复窗口", "Restore Window", "arrow.uturn.backward")
        case .moveLeft: ("向左微调", "Move Left", "arrow.left")
        case .moveRight: ("向右微调", "Move Right", "arrow.right")
        case .moveUp: ("向上微调", "Move Up", "arrow.up")
        case .moveDown: ("向下微调", "Move Down", "arrow.down")
        case .moveToLeftEdge: ("贴齐左边缘", "Move to Left Edge", "arrow.left.to.line")
        case .moveToRightEdge: ("贴齐右边缘", "Move to Right Edge", "arrow.right.to.line")
        case .moveToTopEdge: ("贴齐顶边缘", "Move to Top Edge", "arrow.up.to.line")
        case .moveToBottomEdge: ("贴齐底边缘", "Move to Bottom Edge", "arrow.down.to.line")
        case .previousDisplay: ("移到上一块屏幕", "Move to Previous Display", "rectangle.on.rectangle.angled")
        case .nextDisplay: ("移到下一块屏幕", "Move to Next Display", "rectangle.on.rectangle.angled")
        case .previousSpace: ("切换到上一个空间", "Previous Space", "arrow.left")
        case .nextSpace: ("切换到下一个空间", "Next Space", "arrow.right")
        case .moveToPreviousSpace: ("将窗口移到上一个空间", "Move Window to Previous Space", "rectangle.on.rectangle.angled")
        case .moveToNextSpace: ("将窗口移到下一个空间", "Move Window to Next Space", "rectangle.on.rectangle.angled")
        case .toggleFullscreen: ("切换全屏", "Toggle Fullscreen", "arrow.up.left.and.arrow.down.right.square")
        }
    }
}

/// Behavior when repeating a half-screen or corner command.
public enum WindowCycleMode: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case off
    case largerFirst
    case sizes
    case displays

    public var id: String { rawValue }

    public var titleKey: String {
        switch self {
        case .off: "关闭"
        case .largerFirst: "循环 ½、⅔、⅓"
        case .sizes: "循环 ½、⅓、⅔"
        case .displays: "同键跨屏轮转"
        }
    }

    public var afterApplyingPreset: Self { self == .off ? .largerFirst : self }

    public var detailKey: String {
        switch self {
        case .off: "重复触发半屏命令时保持原位置与尺寸"
        case .largerFirst: "循环 ½、⅔、⅓"
        case .sizes: "重复触发同一半屏时依次切换 ½、⅓、⅔"
        case .displays: "重复触发同一半屏时沿所有屏幕依次移动"
        }
    }
}

/// Runtime options passed from preferences into the window tiling service.
public struct WindowTilingOptions: Equatable, Sendable {
    public var gap: Int
    public var screenGap: Int
    public var cycle: WindowCycleMode
    public var wrapsDisplays: Bool
    public var keepsProportions: Bool
    /// Whether moving a window forward past the last Space adds a new Space first.
    public var createsSpaceAtEnd: Bool

    public init(
        gap: Int = 0,
        screenGap: Int? = nil,
        cycle: WindowCycleMode = .off,
        wrapsDisplays: Bool = true,
        keepsProportions: Bool = true,
        createsSpaceAtEnd: Bool = true
    ) {
        self.gap = min(max(gap, WindowTilingEngine.gapRange.lowerBound), WindowTilingEngine.gapRange.upperBound)
        self.screenGap = min(max(screenGap ?? gap, 0), WindowTilingEngine.gapRange.upperBound)
        self.cycle = cycle
        self.wrapsDisplays = wrapsDisplays
        self.keepsProportions = keepsProportions
        self.createsSpaceAtEnd = createsSpaceAtEnd
    }
}

/// Portable Carbon key binding representation shared by presets and tests.
public struct WindowShortcutSpec: Codable, Equatable, Hashable, Sendable {
    public var code: UInt32
    public var modifiers: UInt32
    public var label: String

    public init(code: UInt32, modifiers: UInt32, label: String) {
        self.code = code
        self.modifiers = modifiers
        self.label = label
    }

    public func hasSameKeys(as other: Self) -> Bool {
        code == other.code && modifiers == other.modifiers
    }
}

/// Well-known window manager shortcut presets.
public enum WindowShortcutPreset: String, CaseIterable, Identifiable, Sendable {
    case rectangle
    case spectacle

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rectangle: "Rectangle / Magnet"
        case .spectacle: "Spectacle"
        }
    }

    public var bindings: [WindowTilingCommandID: WindowShortcutSpec] {
        switch self {
        case .rectangle:
            return [
                .leftHalf: Self.spec(kVK_LeftArrow, controlKey | optionKey, "⌃⌥ ←"),
                .rightHalf: Self.spec(kVK_RightArrow, controlKey | optionKey, "⌃⌥ →"),
                .topHalf: Self.spec(kVK_UpArrow, controlKey | optionKey, "⌃⌥ ↑"),
                .bottomHalf: Self.spec(kVK_DownArrow, controlKey | optionKey, "⌃⌥ ↓"),
                .topLeftQuarter: Self.spec(kVK_ANSI_U, controlKey | optionKey, "⌃⌥ U"),
                .topRightQuarter: Self.spec(kVK_ANSI_I, controlKey | optionKey, "⌃⌥ I"),
                .bottomLeftQuarter: Self.spec(kVK_ANSI_J, controlKey | optionKey, "⌃⌥ J"),
                .bottomRightQuarter: Self.spec(kVK_ANSI_K, controlKey | optionKey, "⌃⌥ K"),
                .firstThird: Self.spec(kVK_ANSI_D, controlKey | optionKey, "⌃⌥ D"),
                .centerThird: Self.spec(kVK_ANSI_F, controlKey | optionKey, "⌃⌥ F"),
                .lastThird: Self.spec(kVK_ANSI_G, controlKey | optionKey, "⌃⌥ G"),
                .firstTwoThirds: Self.spec(kVK_ANSI_E, controlKey | optionKey, "⌃⌥ E"),
                .centerTwoThirds: Self.spec(kVK_ANSI_R, controlKey | optionKey, "⌃⌥ R"),
                .lastTwoThirds: Self.spec(kVK_ANSI_T, controlKey | optionKey, "⌃⌥ T"),
                .maximize: Self.spec(kVK_Return, controlKey | optionKey, "⌃⌥ Return"),
                .maximizeHeight: Self.spec(kVK_UpArrow, controlKey | optionKey | shiftKey, "⌃⌥⇧ ↑"),
                .center: Self.spec(kVK_ANSI_C, controlKey | optionKey, "⌃⌥ C"),
                .makeLarger: Self.spec(kVK_ANSI_Equal, controlKey | optionKey, "⌃⌥ ="),
                .makeSmaller: Self.spec(kVK_ANSI_Minus, controlKey | optionKey, "⌃⌥ -"),
                .restore: Self.spec(kVK_Delete, controlKey | optionKey, "⌃⌥ Delete"),
                .nextDisplay: Self.spec(kVK_RightArrow, controlKey | optionKey | cmdKey, "⌃⌥⌘ →"),
                .previousDisplay: Self.spec(kVK_LeftArrow, controlKey | optionKey | cmdKey, "⌃⌥⌘ ←"),
            ]
        case .spectacle:
            return [
                .leftHalf: Self.spec(kVK_LeftArrow, optionKey | cmdKey, "⌥⌘ ←"),
                .rightHalf: Self.spec(kVK_RightArrow, optionKey | cmdKey, "⌥⌘ →"),
                .topHalf: Self.spec(kVK_UpArrow, optionKey | cmdKey, "⌥⌘ ↑"),
                .bottomHalf: Self.spec(kVK_DownArrow, optionKey | cmdKey, "⌥⌘ ↓"),
                .topLeftQuarter: Self.spec(kVK_LeftArrow, controlKey | cmdKey, "⌃⌘ ←"),
                .topRightQuarter: Self.spec(kVK_RightArrow, controlKey | cmdKey, "⌃⌘ →"),
                .bottomLeftQuarter: Self.spec(kVK_LeftArrow, controlKey | shiftKey | cmdKey, "⌃⇧⌘ ←"),
                .bottomRightQuarter: Self.spec(kVK_RightArrow, controlKey | shiftKey | cmdKey, "⌃⇧⌘ →"),
                .maximize: Self.spec(kVK_ANSI_F, optionKey | cmdKey, "⌥⌘ F"),
                .center: Self.spec(kVK_ANSI_C, controlKey | optionKey, "⌃⌥ C"),
                .makeLarger: Self.spec(kVK_RightArrow, controlKey | optionKey | shiftKey, "⌃⌥⇧ →"),
                .makeSmaller: Self.spec(kVK_LeftArrow, controlKey | optionKey | shiftKey, "⌃⌥⇧ ←"),
                .restore: Self.spec(kVK_ANSI_Z, optionKey | cmdKey, "⌥⌘ Z"),
                .nextDisplay: Self.spec(kVK_RightArrow, controlKey | optionKey | cmdKey, "⌃⌥⌘ →"),
                .previousDisplay: Self.spec(kVK_LeftArrow, controlKey | optionKey | cmdKey, "⌃⌥⌘ ←"),
            ]
        }
    }

    public static func matching(_ current: [WindowTilingCommandID: WindowShortcutSpec]) -> WindowShortcutPreset? {
        allCases.first { preset in
            preset.bindings.allSatisfy { id, expected in
                current[id]?.hasSameKeys(as: expected) == true
            }
        }
    }

    private static func spec(_ keyCode: Int, _ modifiers: Int, _ label: String) -> WindowShortcutSpec {
        WindowShortcutSpec(code: UInt32(keyCode), modifiers: UInt32(modifiers), label: label)
    }
}

/// Diff computed before applying a shortcut preset so UI can preview or confirm changes cleanly.
public struct WindowShortcutPresetPlan: Equatable, Sendable {
    public let assignments: [WindowTilingCommandID: WindowShortcutSpec]
    public let displaced: [WindowTilingCommandID]
    public let overwritten: [WindowTilingCommandID]

    public let skipped: Set<WindowTilingCommandID>
    public let unavailable: Set<WindowTilingCommandID>

    public init(
        preset: WindowShortcutPreset,
        current: [WindowTilingCommandID: WindowShortcutSpec],
        conflicts: (WindowTilingCommandID, WindowShortcutSpec) -> Bool = { _, _ in false },
        canRegister: (WindowTilingCommandID, WindowShortcutSpec) -> Bool = { _, _ in true }
    ) {
        var newAssignments: [WindowTilingCommandID: WindowShortcutSpec] = [:]
        var blocked = Set<WindowTilingCommandID>()
        var external = Set<WindowTilingCommandID>()
        for (id, spec) in preset.bindings where current[id]?.hasSameKeys(as: spec) != true {
            if conflicts(id, spec) {
                blocked.insert(id)
            } else if !canRegister(id, spec) {
                external.insert(id)
                blocked.insert(id)
            } else {
                newAssignments[id] = spec
            }
        }
        // A skipped command keeps its previous key. This can block another reassignment in a chain.
        var pending = Array(blocked)
        while let id = pending.popLast() {
            guard let existing = current[id],
                  let claimant = newAssignments.first(where: { $0.value.hasSameKeys(as: existing) })?.key else { continue }
            newAssignments.removeValue(forKey: claimant)
            blocked.insert(claimant)
            pending.append(claimant)
        }
        unavailable = external
        skipped = blocked
        let claimedKeys = Set(newAssignments.values.map { "\($0.code):\($0.modifiers)" })
        let displacedIDs = WindowTilingCommandID.allCases.filter { id in
            guard newAssignments[id] == nil, let existing = current[id] else { return false }
            return claimedKeys.contains("\(existing.code):\(existing.modifiers)")
        }
        assignments = newAssignments
        displaced = displacedIDs
        overwritten = WindowTilingCommandID.allCases.filter { id in
            (newAssignments[id] != nil && current[id] != nil) || displacedIDs.contains(id)
        }
    }
}
