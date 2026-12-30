import SwiftUI
import Theme
import ToolService

struct LauncherCalendarView: View {
    let model: LauncherModel
    @Bindable var form: LauncherCalendar
    @FocusState private var focus: String?
    @State private var notesFocused = false
    @State private var retry = 0

    private var enabled: Bool { form.isEnabled(in: model.app) }

    var body: some View {
        Group {
            if form.isEditor { editor }
            else { LauncherCalendarBrowser(model: model, form: form) { retryButton } }
        }
        .onAppear { if form.isEditor { focus = "title" } }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if !form.isEditor { form.refreshRevision &+= 1 }
        }
        .task(id: LoadKey(enabled: enabled, retry: retry)) {
            await form.loadGroups(enabled: enabled) { await model.submitCalendar($0, for: form.command) }
        }
        .task(id: LoadKey(enabled: enabled, retry: retry + form.refreshRevision, query: form.query, groups: form.selectedIDs)) {
            if enabled && !form.query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            await form.load(enabled: enabled) { request in
                await model.submitCalendar(request, for: form.command,
                                           bypassSearchCommandDisable: form.draftSubmission != nil)
            }
            if !Task.isCancelled, form.events.count < 10 { form.requestPage(.later) }
        }
        .task(id: form.pageRequest) {
            guard enabled, let request = form.pageRequest else { return }
            await form.loadPage(request) { await model.submitCalendar($0, for: form.command) }
        }
    }

    private struct LoadKey: Equatable {
        let enabled: Bool
        let retry: Int
        var query = ""
        var groups: Set<String> = []
    }

    private var editor: some View {
        LauncherFormLayout(canSubmit: enabled && form.canSubmit, error: form.inlineError,
                           cancel: model.closeForm, submit: { form.submit(model) }) {
            LauncherSingleColumn {
                let title = L10n.text("日程标题")
                LauncherField(title) {
                    LauncherFieldInput(title: title, text: $form.title, focus: $focus, index: "title")
                }
                let editable = !form.saving && !form.uncertain
                if form.original?.allDay == true {
                    LauncherField(L10n.text("全天")) {
                        FormTemporalInput(field: form.dayField, value: $form.dayRange, active: editable)
                    }
                } else {
                    LauncherField(L10n.text("开始时间")) {
                        FormDateTimeInput(id: "calendar-start", label: L10n.text("开始"),
                                          selection: Binding(get: { form.start }, set: form.updateStart), active: editable)
                    }
                    LauncherField(L10n.text("结束时间")) {
                        FormDateTimeInput(id: "calendar-end", label: L10n.text("结束"), selection: $form.end, active: editable)
                    }
                }
                let location = L10n.text("地点")
                LauncherField(location) {
                    LauncherFieldInput(title: location, text: $form.location, focus: $focus, index: "location")
                }
                let target = L10n.text("目标日历")
                if let event = form.original {
                    LauncherField(target) { Text(event.calendar).foregroundStyle(ThemeColor.kTextSubtle) }
                } else if form.loading {
                    LauncherField(target) { ProgressView().controlSize(.small) }
                } else if form.loadError != nil {
                    LauncherField(target) { retryButton }
                } else {
                    let placeholder = form.calendarID.isEmpty ? [("", L10n.text("请选择日历"))] : []
                    LauncherSelectField(title: target, selection: $form.calendarID,
                                        options: placeholder + form.calendars.calendarOptions,
                                        images: form.calendars.reduce(into: [:]) { $0[$1.id] = $1.tagImage },
                                        searchable: form.calendars.count > 6)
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

    private var enabled: Bool { form.isEnabled(in: model.app) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: LauncherLayout.iconSpacing) {
                LauncherBackButton(action: model.closeForm)
                let placeholder = L10n.text("搜索日程")
                LauncherSearchField(text: $form.query, fontSize: LauncherLayout.inputFontSize,
                                    textColor: NSColor(ThemeColor.kText.color(for: scheme)),
                                    accessibilityLabel: placeholder, placeholder: placeholder,
                                    placeholderColor: NSColor(ThemeColor.kTextSubtlest.color(for: scheme)),
                                    backspaceOnEmpty: { form.backspaceOnEmpty(in: model) }, move: form.moveSelection,
                                    submit: { _ in model.performCalendarOperation(.open) },
                                    shortcuts: model.actionPreferences, onCreate: { form.filter.mainField = $0 })
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                LauncherTagButton(title: form.filterTitle, isPresented: form.filter.isPresented,
                                  shortcut: model.actionPreferences.shortcut(.typeFilter).label,
                                  toggle: { form.toggleFilter(model) }, filterTitle: form.filter.filterTitle,
                                  identifier: "launcher-calendar-filter", symbol: "calendar")
                    .disabled(!enabled || form.calendars.isEmpty)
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
                    VStack(spacing: 12) {
                        let unfiltered = form.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && form.selectedIDs.isEmpty
                        SearchEmptyState(title: unfiltered ? L10n.text("暂无日程") : L10n.text("无匹配结果"), symbol: .calendar)
                        HStack(spacing: 20) {
                            CalendarPageButton(form: form, direction: .earlier)
                            CalendarPageButton(form: form, direction: .later)
                        }
                    }
                    .padding(.bottom, LauncherLayout.actionBarHeight + 12)
                } else {
                    TimelineView(.everyMinute) { _ in
                        LauncherCalendarSchedule(model: model, form: form, now: Date())
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
        }
        .overlayPreferenceValue(LauncherTagAnchorKey.self) { anchor in
            if let anchor {
                LauncherTagMenuOverlay(anchor: anchor, menu: form.filter, selection: form.selectedIDs,
                                       toggle: form.toggleGroup, clear: form.clearGroups,
                                       optionIdentifier: "calendar-filter-option", symbol: "calendar")
            }
        }
        .onChange(of: form.selectedEvent?.id) { _, _ in model.closeActionsMenu() }
    }
}
