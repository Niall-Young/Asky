import SwiftUI
import Theme
import ToolService

struct LauncherCalendarView: View {
    let model: LauncherModel
    @Bindable var form: LauncherCalendar
    @FocusState private var focus: String?
    @State private var notesFocused = false
    @State private var retry = 0

    private var enabled: Bool { model.app.isSearchCommandEnabled(form.command.rawValue) }

    var body: some View {
        Group {
            if form.command == .create { editor }
            else { LauncherCalendarBrowser(model: model, form: form) { retryButton } }
        }
        .onAppear { if form.command == .create { focus = "title" } }
        .task(id: LoadKey(enabled: enabled, query: form.query, retry: retry)) {
            if enabled && !form.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            await form.load(enabled: enabled) { request in
                await model.submitCalendar(request, for: form.command)
            }
        }
    }

    private struct LoadKey: Equatable {
        let enabled: Bool
        let query: String
        let retry: Int
    }

    private var editor: some View {
        LauncherFormLayout(icon: .calendarCreate, title: L10n.text("新建日程"), singleColumn: true,
                           canSubmit: enabled && form.canSubmit, error: form.inlineError,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherSingleColumn {
                let title = L10n.text("日程标题")
                LauncherField(title) {
                    LauncherFieldInput(title: title, text: $form.title, focus: $focus, index: "title")
                }
                let editable = !form.saving && !form.uncertain
                LauncherField(L10n.text("开始时间")) {
                    FormDateTimeInput(id: "calendar-start", label: L10n.text("开始"),
                                      selection: Binding(get: { form.start }, set: form.updateStart), active: editable)
                }
                LauncherField(L10n.text("结束时间")) {
                    FormDateTimeInput(id: "calendar-end", label: L10n.text("结束"), selection: $form.end, active: editable)
                }
                let location = L10n.text("地点")
                LauncherField(location) {
                    LauncherFieldInput(title: location, text: $form.location, focus: $focus, index: "location")
                }
                LauncherField(L10n.text("目标日历")) {
                    if form.loading {
                        ProgressView().controlSize(.small)
                    } else if form.loadError != nil {
                        retryButton
                    } else {
                        let placeholder = form.calendarID.isEmpty ? [("", L10n.text("请选择日历"))] : []
                        SettingsChoice(selection: $form.calendarID, options: placeholder + form.calendars.calendarOptions,
                                       images: form.calendars.reduce(into: [:]) { $0[$1.id] = $1.tagImage },
                                       searchable: form.calendars.count > 6)
                    }
                }
                LauncherField(L10n.text("备注")) {
                    LauncherMultilineEditor(text: $form.notes, isFocused: $notesFocused,
                                            label: L10n.text("备注"), onAttach: nil)
                        .frame(height: 100)
                }
            }
            .disabled(form.saving || form.uncertain)
        }
    }

    private var retryButton: some View {
        Button { retry += 1 } label: {
            LauncherActionLabel(title: "重试", shortcut: nil, tableName: "Localizable")
        }
        .buttonStyle(LauncherActionButtonStyle())
    }
}

struct LauncherCalendarBrowser<Retry: View>: View {
    let model: LauncherModel
    @Bindable var form: LauncherCalendar
    @ViewBuilder let retryButton: Retry
    @Environment(\.colorScheme) private var scheme

    private var enabled: Bool { model.app.isSearchCommandEnabled(form.command.rawValue) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                LauncherBackButton(action: model.closeForm)
                let placeholder = L10n.text(form.command.entry.1)
                LauncherSearchField(text: $form.query, fontSize: LauncherLayout.inputFontSize,
                                    textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                                    accessibilityLabel: placeholder, placeholder: placeholder,
                                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                                    backspaceOnEmpty: { false }, move: form.moveSelection,
                                    submit: { _ in form.copyDetails(model) }, shortcuts: model.actionPreferences)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.inputHeight)
            .background(WindowSnapDragArea(placement: .launcher))
            .contentShape(Rectangle())
            .zIndex(1)

            Group {
                if !enabled {
                    Text(LauncherCalendar.disabledMessage)
                } else if form.loading {
                    ProgressView().controlSize(.small)
                } else if let error = form.loadError {
                    VStack(spacing: 12) {
                        Text(error)
                        retryButton
                    }
                } else if form.events.isEmpty {
                    SearchEmptyState(title: L10n.text("暂无日程"))
                } else {
                    eventList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { actionBar }
        }
    }

    private var actionBar: some View {
        HStack {
            if model.app.isSearchCommandEnabled(CalendarCommand.create.rawValue) {
                Button { model.openCalendar(.create, direct: form.direct) } label: {
                    LauncherActionLabel(title: "新建日程", shortcut: "⌘ N", tableName: "Localizable",
                                        style: .leading(.command(.calendarCreate)))
                }
            }
            Spacer()
            if enabled && !form.events.isEmpty {
                Button { form.copyDetails(model) } label: {
                    LauncherActionLabel(title: "复制", shortcut: "↵", tableName: "Localizable")
                }
            }
        }
        .buttonStyle(LauncherActionButtonStyle())
        .padding([.horizontal, .bottom], GlassWindowLayout.edgeInset)
        .frame(height: LauncherLayout.actionBarHeight, alignment: .bottom)
    }

    private var eventList: some View {
        LauncherListDetail {
            PluginList(selection: $form.selection, query: form.query, submit: { form.copyDetails(model) },
                       rows: form.events, iconBox: { _ in "calendar" }) { _ in EmptyView() }
        } detail: {
            if form.events.indices.contains(form.selection) {
                let event = form.events[form.selection]
                PluginDetail(title: event.title, text: event.notes, metadata: event.metadata, metadataLineLimit: 2)
                    .textSelection(.enabled)
                    .id(event.id)
            }
        }
    }
}

extension LauncherCalendarEvent: PluginListRow {
    var listIcon: PluginIcon? { nil }
    var listGroup: String? { nil }
    var listTitle: String { title }
    var listSubtitle: String? {
        let date = start.formatted(.dateTime.month(.defaultDigits).day())
        return date + " " + (allDay ? L10n.text("全天") : start.formatted(date: .omitted, time: .shortened))
    }

    var metadata: [PluginPage.Metadata] {
        var rows = [PluginPage.Metadata(label: L10n.text("时间"), value: timeRange)]
        if !calendar.isEmpty { rows.append(.init(label: L10n.text("日历"), value: calendar)) }
        if !location.isEmpty { rows.append(.init(label: L10n.text("地点"), value: location)) }
        return rows
    }
}
