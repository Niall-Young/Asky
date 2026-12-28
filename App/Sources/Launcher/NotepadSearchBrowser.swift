import Contracts
import SwiftUI
import Theme
import ToolService

private struct NotepadSearchRow: PluginListRow {
    let note: NoteItem
    let listTitle: String
    let listGroup: String?

    var id: String { note.id }
    var listIcon: PluginIcon? { nil }
    var listSubtitle: String? { nil }
}

/// Launcher secondary view for Search Notes: grouped left-hand note list
/// paired with a live rendered Markdown preview and note metadata on the right.
struct NotepadSearchBrowser: View {
    @Bindable var model: LauncherModel

    private var rows: [NotepadSearchRow] {
        let now = Date()
        let calendar = Calendar.current
        return model.notepadSearchRows.map { note in
            NotepadSearchRow(
                note: note,
                listTitle: NotepadMarkdown.title(of: note),
                listGroup: NotepadSearchGroup.group(for: note, now: now, calendar: calendar).title
            )
        }
    }

    var body: some View {
        Group {
            if model.notepadSearchRows.isEmpty {
                SearchEmptyState(
                    title: L10n.text(
                        model.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "暂无笔记" : "没有匹配的笔记",
                        table: .notepad
                    ), symbol: .notepad
                )
                .padding(.bottom, LauncherLayout.actionBarHeight)
            } else {
                LauncherListDetail {
                    list
                } detail: {
                    if let note = model.selectedNotepadNote {
                        NotepadSearchDetailView(
                            note: note,
                            fileDirectory: model.app.store.root,
                            onCopyToast: { model.showToast(L10n.text("复制成功"), kind: .success) }
                        )
                        .id(note.id)
                    }
                }
            }
        }
        .overlay(alignment: .bottom) { LauncherActionBar(model: model) }
    }

    private var list: some View {
        PluginList(
            selection: $model.selection,
            query: model.inputText,
            submit: { model.submit(.executeSelection) },
            rows: rows,
            iconBox: { $0.note.isPinned ? "pin" : "text.document" }
        ) { row in
            Button {
                model.openNotepadNote(id: row.note.id)
            } label: {
                Text(L10n.text("打开笔记", table: .notepad))
            }
            Divider()
            ForEach(model.notepadSearchOperations(for: row.note), id: \.self) { operation in
                let action = operation.action(pinned: row.note.isPinned)
                Button {
                    if let position = model.notepadSearchRows.firstIndex(where: { $0.id == row.note.id }) {
                        model.selection = position
                    }
                    model.performNotepadSearchOperation(operation)
                } label: {
                    Text(action.localizedTitle)
                }
            }
        }
    }
}

private struct NotepadSearchDetailView: View {
    let note: NoteItem
    let fileDirectory: URL
    let onCopyToast: () -> Void

    private var hasContent: Bool {
        !note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            previewStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(ThemeColor.kBorder)
                .frame(height: 1)
                .padding(.horizontal, GlassWindowLayout.contentInset)
            metadataSection
                .padding(.top, 12)
                .padding(.bottom, 12)
        }
        .padding(.bottom, LauncherLayout.actionBarHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var previewStage: some View {
        if hasContent {
            AskyScrollView {
                ChatMarkdownView(text: note.content, fileDirectory: fileDirectory)
                    .environment(\.chatMarkdownSurface, .glass)
                    .environment(\.chatIsInsidePreviewModal, true)
                    .environment(\.chatRichCopyToastAction, onCopyToast)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, GlassWindowLayout.contentInset)
                    .padding(.vertical, GlassWindowLayout.contentInset)
            }
            .scrollBounceBehavior(.basedOnSize)
            .environment(\.openURL, OpenURLAction { url in
                guard ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") else { return .discarded }
                return ToolService.openLauncherURL(url) ? .handled : .discarded
            })
        } else {
            Text(L10n.text("空白笔记", table: .notepad))
                .font(.system(size: 14))
                .foregroundStyle(ThemeColor.kTextSubtlest)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var metadataSection: some View {
        PreviewInformation(
            .init(L10n.text("标题", table: .notepad)) {
                Text(verbatim: NotepadMarkdown.title(of: note))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(ThemeColor.kText)
                    .textSelection(.enabled)
            },
            .init(L10n.text("修改时间", table: .notepad)) {
                Text(note.updatedAt, format: .dateTime.year().month().day().hour().minute())
                    .monospacedDigit()
                    .foregroundStyle(ThemeColor.kText)
            },
            .init(L10n.text("创建时间", table: .notepad)) {
                Text(note.createdAt, format: .dateTime.year().month().day().hour().minute())
                    .monospacedDigit()
                    .foregroundStyle(ThemeColor.kText)
            }
        )
        .lineLimit(1)
    }
}
