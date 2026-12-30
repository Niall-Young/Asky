#if DEBUG
import SwiftUI
import ToolService

struct DSLauncherFormsSample: View {
    typealias Field = PluginPage.Field
    @Bindable var samples: DSLauncherSamples
    @State private var focus: String?
    @State private var editorFocus: String?
    @State private var timeFocus: String?

    var body: some View {
        let name = Field("name", "text", "姓名")
        let group = Field("category", "select", "分组", options: ["设计", "产品", "工程"])
        let date = Field("date", "date", "日期")
        let path = Field("path", "file", "文件路径")
        let pinned = Field("pinned", "toggle", "置顶")
        form([name, group, date, path, pinned], focus: $focus)
        form([Field("columns", "columns", "", children: [
            Field("left", "group", "", children: [Field("notes", "editor", "内容")]),
            Field("right", "group", "", children: [name, group, date, path, pinned])
        ])], focus: $editorFocus)
        form([Field("temporal", "columns", "", children: [
            Field("instants", "group", "", children: [
                temporal("time", "时间", "09:30"),
                temporal("time", "时分秒", "09:30:15", units: ["hour", "minute", "second"]),
                temporal("duration", "时长", "15:30"),
                temporal("duration", "秒数", "45", units: ["second"])
            ]),
            Field("ranges", "group", "", children: [
                temporal("datetime", "日期和时间", "2026-12-30 09:30"),
                temporal("time_range", "时间段", "09:30 – 10:30"),
                temporal("date_range", "日期范围", "2026-12-30 – 2026-12-31"),
                temporal("datetime_range", "日期和时间范围", "2026-12-30 09:30 – 10:30")
            ])
        ])], focus: $timeFocus)
    }

    private func temporal(_ type: String, _ label: String, _ value: String, units: [String]? = nil) -> Field {
        var field = Field(type + (units.map { "-\($0.count)" } ?? ""), type, label)
        field.components = units
        field.value = value
        return field
    }

    private func form(_ fields: [Field], focus: Binding<String?>) -> some View {
        LauncherGalleryWindow(samples: samples) {
            LauncherFormLayout(error: nil, cancel: { focus.wrappedValue = nil }, submit: { focus.wrappedValue = nil }) {
                PluginFields(nodes: fields, focused: focus, binding: { field in
                    Binding(get: { samples.values[field.id] ?? field.defaultValue },
                            set: { samples.values[field.id] = $0 })
                }, submit: { focus.wrappedValue = nil }, browsePath: { field in
                    samples.values[field.id] = "~/Documents/Asky/设计评审.md"
                })
            }
        }
    }
}

struct DSLauncherStatesSample: View {
    @Bindable var samples: DSLauncherSamples

    var body: some View {
        HStack(spacing: DSSpacing.none) {
            SearchEmptyState(title: "没有匹配的结果")
            DSLauncherContentState.loading
        }
        .frame(height: 160)
        DSLauncherFormScaffold {
            DSLauncherPermissionRow(title: L10n.text("需要辅助功能权限"),
                                    actionTitle: L10n.text("去授权"), prominent: true) {}
        }
        .frame(height: 100)
        ClipboardStatusToast(message: "已复制", kind: .success)
            .frame(maxWidth: .infinity)
    }
}
#endif
