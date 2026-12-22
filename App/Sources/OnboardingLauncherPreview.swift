import Contracts
import SwiftUI
import Theme

/// A non-interactive slice of the launcher. Keep the actual command rows and
/// glass controls without mounting a search session or taking keyboard focus.
struct OnboardingLauncherPreview: View {
    let app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var appeared = false

    var body: some View {
        let scale = 0.80
        let shell = RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .circular)
        let height = LauncherLayout.inputHeight + LauncherLayout.listTopPadding + 3 * LauncherLayout.rowHeight
            + LauncherLayout.listBottomPadding + LauncherLayout.actionBarHeight
        return launcher
            .frame(width: LauncherLayout.toolbarWidth, height: height)
            .nativeGlassBackground(in: shell, followsLiquidGlassSetting: true, matchesActiveAppearance: true)
            .background(shell.fill(SolidWindowPalette.settingsDialogBackground(scheme).opacity(0.78)))
            .overlay(shell.strokeBorder(ThemeColor.kBorder, lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.14), radius: 18, y: 10)
            .scaleEffect(scale)
            .frame(width: LauncherLayout.toolbarWidth * scale, height: height * scale)
            .modifier(OnboardingReveal(time: appeared || reduceMotion ? 1 : 0))
            .onAppear {
                withAnimation(reduceMotion ? nil : .linear(duration: 1.15)) { appeared = true }
            }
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
                    .foregroundStyle(ThemeColor.kTextSubtlest)
                Spacer()
                if !prefs.launcherHotKey.label.isEmpty {
                    LauncherActionKeyCap(value: prefs.launcherHotKey.label)
                        .accessibilityLabel(L10n.text("快速搜索"))
                        .accessibilityValue(prefs.launcherHotKey.label)
                }
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.inputHeight)
            VStack(spacing: LauncherLayout.rowSpacing) {
                command("clipboard", L10n.text("剪贴板历史"), prefs.clipboardHotKey, selected: true)
                command("ai", L10n.text("AI 对话"), prefs.agentHotKey)
                command("notepad", L10n.text("记事本"), prefs.notepadHotKey)
            }
            .padding(.horizontal, LauncherLayout.listHorizontalPadding)
            .padding(.top, LauncherLayout.listTopPadding)
            .padding(.bottom, LauncherLayout.listBottomPadding)
            HStack(spacing: 8) {
                Image(mingCute: "line.2.horizontal", size: 20)
                    .foregroundStyle(ThemeColor.kIcon)
                    .frame(width: LauncherAppMenuTriggerPlaceholder.size, height: LauncherAppMenuTriggerPlaceholder.size)
                    .nativeGlassBackground(in: Circle())
                    .background(ThemeColor.kBackgroundNeutral, in: Circle())
                    .accessibilityHidden(true)
                Spacer()
                LauncherActionLabel(title: "打开设置", shortcut: prefs.shortcut(.settings).label, tableName: "Localizable")
                    .nativeGlassBackground(in: Capsule())
                    .background(ThemeColor.kBackgroundNeutral, in: Capsule())
                LauncherActionLabel(title: "更多", shortcut: prefs.shortcut(.launcherMore).label)
                    .nativeGlassBackground(in: Capsule())
                    .background(ThemeColor.kBackgroundNeutral, in: Capsule())
            }
            .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
            .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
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

/// The light reaches the lower edge first, then spreads out behind the glass.
private struct OnboardingReveal: ViewModifier, Animatable {
    nonisolated var time: Double
    nonisolated var animatableData: Double {
        get { time }
        set { time = newValue }
    }
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let reveal = UnitCurve.easeOut.value(at: min(1, max(0, (time - 0.29) / 0.48)))
        content
            .opacity(reveal)
            .offset(y: 24 * (1 - reveal))
            .background { light.accessibilityHidden(true) }
    }

    private var light: some View {
        let fall = min(1, max(0, (time - 0.14) / 0.2))
        let spread = UnitCurve.easeOut.value(at: min(1, max(0, (time - 0.31) / 0.52)))
        let flash = pow(max(0, 1 - abs(time - 0.38) / 0.20), 2)
        let blue = BrandColor.blue.color(for: scheme)
        let violet = BrandColor.purple.color(for: scheme)
        return ZStack {
            ZStack {
                EllipticalGradient(colors: [.white, blue.opacity(0.52), .clear])
                    .frame(width: 64 + 128 * fall, height: 340)
                EllipticalGradient(colors: [.white, .white.opacity(0.36), .clear])
                    .frame(width: 12 + 16 * fall, height: 264)
                EllipticalGradient(colors: [.white, blue.opacity(0.5), .clear])
                    .frame(width: 96, height: 224)
                    .offset(y: 60)
            }
            .offset(y: -150 + 192 * fall)
            .opacity(sin(.pi * fall) * 0.78 + flash * 0.52)
            .mask {
                LinearGradient(colors: [.clear, .black, .black, .black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 300)
                    .offset(y: -4)
            }
            ZStack {
                EllipticalGradient(colors: [blue, blue.opacity(0.42), .clear])
                    .frame(width: 400, height: 164).offset(x: -160, y: -43)
                EllipticalGradient(colors: [violet, violet.opacity(0.52), .clear])
                    .frame(width: 400, height: 164).offset(x: 160, y: -43)
                EllipticalGradient(colors: [.white, blue.opacity(0.64), .clear])
                    .frame(width: 590, height: 72)
                EllipticalGradient(colors: [.white, .white.opacity(0.5), .clear])
                    .frame(width: 430, height: 11)
            }
            .scaleEffect(x: 0.2 + 0.8 * spread, y: 0.65 + 0.35 * spread)
            .opacity(min(1, spread * (scheme == .dark ? 0.76 : 0.43) + flash))
            .offset(y: 103)
        }
    }
}
