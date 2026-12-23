#if DEBUG
import Contracts
import SwiftUI
import Theme

/// Use real command rows without mounting a search session or taking keyboard focus.
struct OnboardingLauncherPreview: View {
    let app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        launcher
            .frame(width: 632)
            .onboardingCard(radius: LauncherLayout.shellCornerRadius)
            .padding(.horizontal, 44)
            .padding(.top, 30)
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.1),
                    .init(color: .black, location: 0.54),
                    .init(color: .black.opacity(0.65), location: 0.71),
                    .init(color: .clear, location: 0.91)
                ], startPoint: .top, endPoint: .bottom)
            }
            .padding(.top, -30)
            .frame(height: 234, alignment: .top)
            .modifier(OnboardingReadyReveal(time: appeared || reduceMotion ? OnboardingReadyReveal.duration : 0))
            .animation(reduceMotion ? nil : .linear(duration: OnboardingReadyReveal.duration), value: appeared)
            .onAppear { appeared = true }
            .allowsHitTesting(false)
    }

    private var launcher: some View {
        let prefs = app.preferences
        return VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                Image("AskyLauncherMark").resizable()
                    .frame(width: LauncherLayout.searchIconSize, height: LauncherLayout.searchIconSize)
                    .foregroundStyle(ThemeColor.kIconSubtle)
                    .frame(width: LauncherLayout.rowIconSize, height: LauncherLayout.rowIconSize)
                    .accessibilityHidden(true)
                Text(L10n.text("搜索或输入你的任务"))
                    .font(.system(size: LauncherLayout.inputFontSize))
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1).minimumScaleFactor(0.78)
                Spacer()
                if !prefs.launcherHotKey.label.isEmpty {
                    LauncherActionKeyCap(value: prefs.launcherHotKey.label)
                        .accessibilityLabel(L10n.text("快速搜索", table: .onboarding))
                        .accessibilityValue(prefs.launcherHotKey.label)
                }
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.inputHeight)
            VStack(spacing: LauncherLayout.rowSpacing) {
                command("clipboard", L10n.text("剪贴板历史"), prefs.clipboardHotKey, selected: true)
                command("ai", L10n.text("AI 对话"), prefs.agentHotKey)
                command("notepad", L10n.text("记事本"), prefs.notepadHotKey)
                command("windows", L10n.text("搜索窗口"), prefs.windowSearchHotKey)
                command("systemSettings", L10n.text("系统设置"), prefs.systemSettingsHotKey)
            }
            .padding(.horizontal, LauncherLayout.listHorizontalPadding)
            .padding(.top, LauncherLayout.listTopPadding)
            .padding(.bottom, LauncherLayout.listBottomPadding)
        }
    }

    private func command(_ id: String, _ title: String, _ shortcut: LauncherActionShortcut?,
                         selected: Bool = false) -> some View {
        let keyword = app.commandKeyword(id)
        let label = shortcut?.label ?? ""
        let result = SearchResult(source: .keyword, target: TargetRef(kind: "search-command", identifier: id),
                                  title: title, actions: [.open], score: 50)
        return ResultRow(result: result, selected: selected, keyword: nil,
                         commandTag: keyword.isEmpty && label.isEmpty ? L10n.text("未设置") : keyword,
                         shortcutBadge: label, category: .command)
            .accessibilityElement(children: .combine)
            .accessibilityValue([keyword, label].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// The page slides in for 280 ms. Let the light spread from the search field
/// before the card moves, then dim it as the card settles.
struct OnboardingReadyReveal: ViewModifier, Animatable {
    static let duration = 0.96
    nonisolated var time: Double
    @Environment(\.colorScheme) private var scheme

    nonisolated var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    private func progress(from start: Double, to end: Double) -> Double {
        min(1, max(0, (time - start) / (end - start)))
    }

    var spread: Double { 1 - pow(1 - progress(from: 0.22, to: 0.80), 2) }
    var light: Double { progress(from: 0.22, to: 0.40) * (1 - progress(from: 0.54, to: Self.duration)) }
    var opacity: Double { progress(from: 0.50, to: 0.75) }
    var rise: Double { 1 - pow(1 - progress(from: 0.50, to: Self.duration), 3) }

    func body(content: Content) -> some View {
        content
            .scaleEffect(0.96 + 0.04 * rise, anchor: .top)
            .offset(y: 32 * (1 - rise))
            .opacity(opacity)
            .background(alignment: .top) {
                if light > 0 {
                    LinearGradient(colors: [Color.orange, .pink.opacity(0.75), .purple],
                                   startPoint: .leading, endPoint: .trailing)
                        .overlay(EllipticalGradient(colors: [.white, .clear], endRadiusFraction: 0.36))
                        .mask(EllipticalGradient(colors: [.black, .black.opacity(0.54), .clear],
                                                 endRadiusFraction: 0.5))
                        .frame(width: 1060, height: 310)
                        .scaleEffect(0.08 + 0.92 * spread)
                        .opacity(light * (scheme == .dark ? 0.58 : 0.46))
                        .offset(y: -100)
                        .accessibilityHidden(true)
                }
            }
    }
}
#endif
