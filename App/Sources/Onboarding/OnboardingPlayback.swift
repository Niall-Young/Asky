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
            // Allow the opening particle reveal to land before moving off the first row.
            return [
                Self(.home(0), 2120), Self(.home(1), 740), Self(.home(2), 1050),
                Self(.window(.leftHalf), 1370), Self(.window(.rightHalf), 980), Self(.window(.topHalf), 1360),
                Self(.home(2), 1050), Self(.home(1), 690), Self(.home(0), 920),
                Self(.clipboard(0), 1420), Self(.clipboard(1), 1190), Self(.clipboard(2), 1580)
            ]
        case .shortcut:
            let search = L10n.text("搜索", table: .onboarding)
            let pauses = [186, 108, 154, 93, 211, 132, 168]
            var cues = [Self(.home(0), 930)]
            var prefix = ""
            for (index, character) in search.enumerated() {
                prefix.append(character)
                cues.append(Self(.home(0, prefix), prefix == search ? 940 : pauses[index % pauses.count]))
            }
            cues += [Self(.home(1, search), 820), Self(.home(2, search), 1080), Self(.home(0, search), 540),
                     Self(.home(0), 780)]
            // Show a live calculation, then extend the operand and let the answer settle.
            for (query, delay) in [("1", 140), ("12", 96), ("128", 240), ("128*", 175),
                                   ("128*3", 720), ("128*32", 2200)] {
                cues.append(Self(.home(0, query), delay))
            }
            return cues
        case .permissions:
            return [
                Self(.window(.leftHalf), 1580), Self(.window(.rightHalf), 1360),
                Self(.window(.topHalf), 1490), Self(.window(.topLeftQuarter), 1240),
                Self(.window(.topRightQuarter), 1500), Self(.window(.topHalf), 1160)
            ]
        case .ai:
            return OnboardingConversation.script()
        case .ready:
            return [
                Self(.home(0), 1850), Self(.home(1), 1460), Self(.home(2), 1610),
                Self(.home(3), 1380), Self(.home(4), 1550), Self(.home(5), 1800),
                Self(.home(3), 1370), Self(.home(1), 1240)
            ]
        }
    }
}

enum OnboardingFrame: Equatable {
    case home(Int, String = "")
    case clipboard(Int)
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

    enum Page { case launcher, clipboard, windows, chat }
    var page: Page {
        switch self {
        case .home: .launcher
        case .clipboard: .clipboard
        case .window: .windows
        case .chat: .chat
        }
    }

    var animation: Animation {
        switch self {
        case .home(_, let query) where !query.isEmpty: .easeInOut(duration: 0.22)
        case .window: .spring(duration: 0.62, bounce: 0.06)
        case .chat(.reply), .chat(.draft): .easeOut(duration: 0.12)
        case .chat(.empty): .easeInOut(duration: 0.48)
        default: .spring(duration: 0.48, bounce: 0.04)
        }
    }
}
