import AppKit
import LocalStore
import SwiftUI
import Theme

extension SettingsInteractionRegression {
    /// Exercise the actual controls in a fixed-width detail pane, without posting pointer events.
    private struct PrecisionPane: View {
        let app: AppModel
        let snapshot: UsageSnapshot
        let day: UsageDay
        let scheme: ColorScheme
        @FocusState private var focus: String?

        var body: some View {
            VStack(spacing: 0) {
                SettingsPageScaffold(
                    iconAction: DataAndMCPSettingsView.foldersRefreshButton(loading: false) {}
                ) {
                    SettingsSubpageHeader(title: L10n.text("授权的备忘录文件夹"), onBack: {})
                } content: { Color.clear }
                .frame(height: 56)
                VStack(spacing: 16) {
                    section {
                        Text("iCloud")
                    } rows: {
                        Toggle(isOn: .constant(true)) {
                            SettingsFolderLabel(title: L10n.text("备忘录"))
                        }
                        .toggleStyle(.settingsSwitch)
                        .settingsCardRow()
                        .settingsCardSurface()
                    }
                    section {
                        HStack {
                            Spacer()
                            ExternalMCPToolsHeader(app: app, state: MCPServerState(), id: "offline")
                                .padding(.trailing, DSSpacing.sm)
                        }
                    } rows: {
                        ExternalMCPToolsSection(app: app, state: MCPServerState(), id: "offline")
                            .settingsCardRow().settingsCardSurface()
                    }
                    section {
                        Text(L10n.text("技能目录"))
                    } rows: {
                        SettingsDialogCard {
                            SettingsListAddRow {}.settingsCardRow()
                            SettingsCardDivider()
                            HStack {
                                SettingsFolderLabel(title: "~/Documents/Skills")
                                Spacer()
                                SettingsIconButton(systemImage: "trash") {}.settingsTrailingIcon()
                            }
                            .settingsCardRow()
                        }
                    }
                    section {
                        Text(L10n.text("指令与快捷键"))
                    } rows: {
                        SettingsCommandRow(title: SettingsTab.calendar.title) {
                            SettingsRowLabel(title: SettingsTab.calendar.title)
                        } controls: {
                            SettingsAliasField(placeholder: L10n.text("别名"), accessibilityLabel: L10n.text("别名"),
                                identifier: nil, initialValue: "", width: SettingsMetrics.aliasInputWidth,
                                focus: $focus, focusValue: "alias", onCommit: { .success($0) })
                            HotKeyRecorder(label: "", allowsPlainKey: false) { _, _, _ in .accepted }
                        } checkbox: {
                            Toggle("", isOn: .constant(true)).toggleStyle(SettingsCheckboxStyle())
                        }
                        .settingsCardRow().settingsCardSurface()
                    }
                    section {
                        Text(L10n.text("每日使用量"))
                    } rows: {
                        UsageGrid(snapshot: snapshot)
                            .environment(\.previewUsageDay, day.date)
                            .padding(16).settingsCardSurface()
                    }
                }
                .padding(.horizontal, 24)
            }
            .frame(width: 520, height: 800, alignment: .top)
            .font(.system(size: 14))
            .foregroundStyle(ThemeColor.kText)
            .settingsTooltipOverlay()
            .background(SolidWindowPalette.settingsWindowBackground(scheme))
            .environment(\.colorScheme, scheme)
        }

        private func section(@ViewBuilder heading: () -> some View, @ViewBuilder rows: () -> some View) -> some View {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                heading()
                    .font(.system(size: SettingsMetrics.sectionHeaderSize, weight: .medium))
                    .foregroundStyle(SettingsTextStyle.sectionHeader)
                    .frame(minHeight: 20)
                    .padding(.leading, SettingsMetrics.rowHorizontalPadding)
                rows()
            }
        }
    }

    static func precision(_ app: AppModel) async throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 27))!
        let records = (0..<140).map { index in
            UsageDay(date: calendar.date(byAdding: .day, value: index - 139, to: date)!,
                     launcher: index * 17 % 23, questions: index * 11 % 13)
        }
        let snapshot = UsageSnapshot(records: records, period: .all, page: 0, now: date)
        let day = snapshot.days[97]
        for name in ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "es", "pt"] {
            let locale = Locale(identifier: name)
            let title = day.date.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: locale))
            let counts = day.usageMetrics.map {
                TooltipMetric(label: $0.label, value: Int.max.formatted(.number.locale(locale)))
            }
            let tip = TooltipBubble(text: title, metrics: counts)
            let measured = NSHostingView(rootView: tip).fittingSize
            let heading = NSHostingView(rootView: Text(verbatim: title).font(.system(size: 14, weight: .semibold))).fittingSize
            let widestRow = NSHostingView(rootView: HStack(spacing: 36) {
                Text(verbatim: "Launcher")
                Text(verbatim: counts[1].value).fontWeight(.semibold).monospacedDigit()
            }.font(.system(size: 13))).fittingSize
            guard measured.width >= max(heading.width, widestRow.width) + 31, measured.width <= 320 else {
                throw Failure("Clipped usage count or date in \(name) at \(measured)")
            }
        }
        let original = SurfaceCompatibility.state.liquidGlassEnabled
        defer { SurfaceCompatibility.state.liquidGlassEnabled = original }
        for glass in [true, false] {
            SurfaceCompatibility.state.liquidGlassEnabled = glass
            if !glass {
                let fallback = WindowSurface.glassContentView(NSView(), cornerRadius: 12)
                guard let legacy = fallback as? LegacySurfaceContainerView,
                      legacy.effectView.blendingMode == .behindWindow else { throw Failure("Legacy surface") }
            }
            let bubble = NSHostingView(rootView: day.usageTooltip).fittingSize
            guard bubble.width >= 184, bubble.height >= 116, bubble.height < 160 else {
                throw Failure("Heatmap size \(bubble)")
            }
            let pane = CGSize(width: SettingsMetrics.detailMinimumWidth, height: SettingsMetrics.windowMinimumSize.height)
            for y in stride(from: 56, through: Int(pane.height) - 1, by: 1) {
                for x in [0, pane.width / 2, pane.width - 20] {
                    let tile = CGRect(x: x, y: CGFloat(y), width: 20, height: 20)
                    let frame = CGRect(origin: SettingsTooltip.origin(for: bubble, target: tile, size: pane, breakdown: true),
                                       size: bubble)
                    guard frame.minY >= 56, frame.maxY <= pane.height, frame.minX >= 0, frame.maxX <= pane.width,
                          !frame.intersects(tile) else { throw Failure("Tooltip \(frame) vs \(tile)") }
                }
            }
            print("USAGE \(day.usageTooltip.text) \(day.usageMetrics) \(bubble) glass=\(glass)")
            let host = NSHostingView(rootView: HStack(spacing: 0) {
                PrecisionPane(app: app, snapshot: snapshot, day: day, scheme: .light)
                PrecisionPane(app: app, snapshot: snapshot, day: day, scheme: .dark)
            }.environment(\.displayScale, 2))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1040, height: 800),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            try await pause(200)
            let image = ToastActionRegression.bitmap(host)
            if let path = ProcessInfo.processInfo.environment["ASKY_PRECISION_IMAGES"] {
                let url = URL(filePath: path).appending(path: "settings-4in1-light-dark@2x.png")
                try image.representation(using: .png, properties: [:])!.write(to: url)
            }
            let fields = views(NSTextField.self, host).filter(\.isEditable)
            let recorders = views(HotKeyRecorderField.self, host)
            guard fields.count == 2, recorders.count == 2,
                  SettingsMetrics.commandFieldFont == NSFont.systemFont(ofSize: 14, weight: .regular),
                  SettingsMetrics.rowActionGlyphSize == 16, SettingsMetrics.rowActionSize == DSSizing.iconButtonSize
            else { throw Failure("Command controls or action sizes") }
            for (field, recorder) in zip(fields, recorders) {
                let alias = field.convert(field.bounds, to: host)
                let shortcut = recorder.convert(recorder.bounds, to: host)
                guard field.font?.pointSize == 14, abs(alias.midY - shortcut.midY) <= 0.5 else {
                    throw Failure("Alias \(alias) \(String(describing: field.font)) vs recorder \(shortcut)")
                }
                try checkPrecisionInk(image, alias: alias, shortcut: shortcut)
            }
        }
    }

    private static func checkPrecisionInk(_ image: NSBitmapImageRep, alias: CGRect, shortcut: CGRect) throws {
        // Half-open pixel bounds, reported in points from the top left of the 2× bitmap.
        func ink(_ rect: CGRect, threshold: CGFloat = 0.12) throws -> CGRect {
            let background = image.colorAt(x: Int(rect.minX * 2), y: Int(rect.minY * 2))!.redComponent
            var result = CGRect.null
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2)
                where abs(image.colorAt(x: x, y: y)!.redComponent - background) > threshold {
                    result = result.union(CGRect(x: CGFloat(x) / 2, y: CGFloat(y) / 2, width: 0.5, height: 0.5))
                }
            }
            guard !result.isNull else { throw Failure("Empty ink \(rect)") }
            return result
        }
        let base: CGFloat = alias.midX > 520 ? 520 : 0
        let center = base + 472
        let arrow = try ink(CGRect(x: center - 12, y: 320, width: 24, height: 32))
        let trash = try ink(CGRect(x: center - 12, y: 376, width: 24, height: 32))
        let notes = try ink(CGRect(x: base + 476, y: 18, width: 20, height: 20))
        let tools = try ink(CGRect(x: center - 12, y: 157, width: 24, height: 26))
        let name = try ink(CGRect(x: alias.minX, y: shortcut.midY - 10, width: alias.width, height: 20))
        let hotkey = try ink(shortcut.insetBy(dx: 2, dy: 6))
        func strongestRed(_ box: CGRect) -> CGFloat {
            let pixels = (Int(box.minY * 2)..<Int(box.maxY * 2)).flatMap { y in
                (Int(box.minX * 2)..<Int(box.maxX * 2)).map { x in image.colorAt(x: x, y: y)!.redComponent }
            }
            return base == 0 ? pixels.min()! : pixels.max()!
        }
        let divider = try ink(CGRect(x: center - 28, y: 361, width: 38, height: 6), threshold: 0.025)
        let colors = (strongestRed(name), strongestRed(hotkey))
        print("INK arrow=\(arrow) trash=\(trash) divider=\(divider) notes=\(notes) tools=\(tools) alias=\(name) hotkey=\(hotkey) red=\(colors)")
        guard abs(divider.maxX - center - 8) <= 0.5, abs(colors.0 - colors.1) <= 0.05,
              abs(notes.midX - base - 486) <= 0.5, abs(notes.midY - 28) <= 0.5,
              [arrow, trash, tools].allSatisfy({ abs($0.midX - center) <= 0.5 }),
              abs(arrow.midX - trash.midX) <= 0.5, abs(name.midY - hotkey.midY) <= 0.5,
              abs(name.height - hotkey.height) <= 1 else { throw Failure("Trailing icons or placeholder ink") }
    }
}
