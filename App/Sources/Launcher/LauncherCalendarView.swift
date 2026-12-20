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
            else { browser }
        }
        .onAppear { focus = form.command == .create ? "title" : "query" }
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

    private var browser: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                LauncherBackButton(action: model.closeForm)
                LauncherFunctionIcon(kind: .searchCommand(form.command.rawValue))
                TextField(L10n.text(form.command.entry.1), text: $form.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focus, equals: "query")
            }
            .padding(.horizontal, GlassWindowLayout.contentInset)
            .frame(height: LauncherLayout.secondaryHeaderHeight)
            .background(WindowSnapDragArea(placement: .launcher))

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
                    Text(L10n.text("暂无日程")).foregroundStyle(ThemeColor.kTextSubtle)
                } else {
                    eventList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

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
    }

    private var eventList: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(form.events.indices, id: \.self) { index in
                            let event = form.events[index]
                            Button { form.selection = index } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(event.title).fontWeight(.medium)
                                    Text(event.timeRange).font(.system(size: 12)).foregroundStyle(ThemeColor.kTextSubtle)
                                }
                                .lineLimit(1)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(form.selection == index ? AnyShapeStyle(ThemeColor.kBackgroundSelected) : AnyShapeStyle(.clear),
                                            in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressless)
                            .id(index)
                        }
                    }
                }
                .onChange(of: form.selection) { _, index in proxy.scrollTo(index) }
            }
            .frame(maxWidth: .infinity)
            Divider()
            ScrollView {
                if form.events.indices.contains(form.selection) {
                    let event = form.events[form.selection]
                    VStack(alignment: .leading, spacing: 12) {
                        Text(event.title).font(.system(size: 17, weight: .medium))
                        Text(event.timeRange)
                        Text(event.calendar).foregroundStyle(ThemeColor.kTextSubtle)
                        if !event.location.isEmpty { Text(event.location) }
                        if !event.notes.isEmpty { Divider(); Text(event.notes) }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
            }
            .frame(maxWidth: .infinity)
            .id(form.selection)
        }
        .padding(.horizontal, GlassWindowLayout.contentInset)
        .padding(.bottom, 12)
    }
}
