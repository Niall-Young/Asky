import SwiftUI
import ToolService

/// Each cue holds a complete, seekable state. There are no timers between cues,
/// and the first cue doubles as the loop's return destination.
struct OnboardingCue {
    let frame: OnboardingFrame
    let hold: Duration

    init(_ frame: OnboardingFrame, _ milliseconds: Int) {
        self.frame = frame
        hold = .milliseconds(milliseconds)
    }

    @MainActor static func script(for step: OnboardingFlow.Step) -> [Self] {
        switch step {
        case .welcome:
            return [
                Self(.home(0), 350), Self(.clipboard(0), 760), Self(.clipboard(1), 790), Self(.clipboard(2), 740),
                Self(.home(0), 560), Self(.home(1), 590),
                Self(.actions(0), 680), Self(.actions(1), 580), Self(.actions(2), 650)
            ]
        case .shortcut:
            let search = L10n.text("搜索", table: .onboarding)
            let pauses = [61, 47, 56, 49, 65, 52, 58]
            var cues = [Self(.home(0), 300)]
            var prefix = ""
            for (index, character) in search.enumerated() {
                prefix.append(character)
                cues.append(Self(.home(0, prefix), prefix == search ? 610 : pauses[index % pauses.count]))
            }
            cues += [Self(.home(1, search), 550), Self(.home(2, search), 640), Self(.home(4, search), 740),
                     Self(.home(0), 310)]
            for (query, delay) in [("1", 53), ("12", 45), ("128", 65), ("128*", 59),
                                   ("128*3", 63), ("128*32", 1150)] {
                cues.append(Self(.home(0, query), delay))
            }
            return cues
        case .permissions:
            return [
                Self(.window(.leftHalf), 370), Self(.window(.rightHalf), 710),
                Self(.window(.topHalf), 670), Self(.window(.topLeftQuarter), 720),
                Self(.window(.topRightQuarter), 690), Self(.window(.topHalf), 620)
            ]
        case .ai:
            return OnboardingConversation.script()
        case .ready:
            return [
                Self(.home(0), 340), Self(.home(1), 680), Self(.home(2), 710),
                Self(.home(3), 610), Self(.home(4), 670), Self(.home(5), 790),
                Self(.home(3), 640), Self(.home(1), 580)
            ]
        }
    }
}

enum OnboardingFrame: Equatable {
    case home(Int, String = "")
    case clipboard(Int)
    case actions(Int)
    case window(WindowTilingCommandID)
    case chat(OnboardingConversation.Phase)

    @MainActor static func still(for step: OnboardingFlow.Step) -> Self {
        switch step {
        case .welcome, .ready: .home(0)
        case .shortcut: .home(0, L10n.text("搜索", table: .onboarding))
        case .permissions: .window(.leftHalf)
        case .ai: .chat(.complete)
        }
    }

    enum Page { case launcher, clipboard, actions, windows, chat }
    var page: Page {
        switch self {
        case .home: .launcher
        case .clipboard: .clipboard
        case .actions: .actions
        case .window: .windows
        case .chat: .chat
        }
    }

    // Only keyboard browsing in an unchanged result set can move a selection.
    func continuesList(from previous: Self) -> Bool {
        switch (previous, self) {
        case let (.home(_, before), .home(_, after)): before == after
        case (.clipboard, .clipboard), (.actions, .actions), (.window, .window): true
        default: false
        }
    }
}

/// A slide retains this instance throughout removal. Its clock and snapshot
/// cannot be redirected to the next slide, even when going back immediately.
@MainActor @Observable
final class OnboardingVisit {
    let step: OnboardingFlow.Step
    let cues: [OnboardingCue]
    private(set) var cursor = 0
    private(set) var isCurrent = true
    #if DEBUG
    var previewFrame: OnboardingFrame?
    #else
    var previewFrame: OnboardingFrame? { nil }
    #endif

    init(_ step: OnboardingFlow.Step) {
        self.step = step
        cues = OnboardingCue.script(for: step)
    }

    var cue: OnboardingCue { cues[cursor] }

    func retire() { isCurrent = false }

    func advance() {
        guard isCurrent, previewFrame == nil else { return }
        cursor = (cursor + 1) % cues.count
    }
}
