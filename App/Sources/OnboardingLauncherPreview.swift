import Contracts
import SwiftUI
import Theme

/// Use real command rows without mounting a search session or taking keyboard focus.
struct OnboardingLauncherPreview: View {
    let app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var appeared = false

    var body: some View {
        let shell = RoundedRectangle(cornerRadius: LauncherLayout.shellCornerRadius, style: .continuous)
        let visible = appeared || reduceMotion
        launcher
            .frame(width: 632)
            .background(shell.fill(SolidWindowPalette.settingsDialogBackground(scheme)))
            .overlay(shell.strokeBorder(ThemeColor.kBorder, lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.36 : 0.12), radius: 16, y: 8)
            .background {
                EllipticalGradient(colors: [BrandColor.blue.tint.opacity(0.45), .clear])
                    .frame(width: 850, height: 300)
                    .offset(y: -58)
            }
            .offset(y: visible ? 0 : 40)
            .opacity(visible ? 1 : 0)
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
            .onAppear {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.48)) { appeared = true }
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
                    .foregroundStyle(ThemeColor.kTextSubtle)
                    .lineLimit(1).minimumScaleFactor(0.78)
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
