import SwiftUI
import Theme
import ToolService

struct ToolResultDiffContent: Hashable, Sendable {
    let before: String
    let after: String
}

struct ChatCardLineDiff: Sendable {
    struct Line: Sendable, Equatable {
        enum Kind: Sendable {
            case context, removed, added

            func color(for scheme: ColorScheme) -> Color {
                switch self {
                case .context: ThemeColor.kText.color(for: scheme)
                case .removed: ThemeColor.kTextNegative.color(for: scheme)
                case .added: ThemeColor.kTextPositive.color(for: scheme)
                }
            }
        }
        let kind: Kind
        let text: String
    }
    let lines: [Line]
    let additions: Int
    let removals: Int

    nonisolated init(before: String, after: String) {
        func split(_ text: String) -> [String] {
            text.isEmpty ? [] : text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        }
        let old = split(before), new = split(after)
        // Preserve shared ends even for very large edits. Bound the quadratic middle comparison.
        var head = 0, tail = 0
        let common = min(old.count, new.count)
        while head < common && old[head] == new[head] { head += 1 }
        while head + tail < common && old[old.count - tail - 1] == new[new.count - tail - 1] { tail += 1 }
        let a = Array(old.dropFirst(head).dropLast(tail))
        let b = Array(new.dropFirst(head).dropLast(tail))
        var deleted = Set<Int>(), inserted = Set<Int>()
        if a.count + b.count <= 1200 {
            for change in b.difference(from: a) {
                switch change {
                case .remove(let index, _, _): deleted.insert(index)
                case .insert(let index, _, _): inserted.insert(index)
                }
            }
        } else {
            deleted = Set(a.indices)
            inserted = Set(b.indices)
        }
        var output = old.prefix(head).map { Line(kind: .context, text: $0) }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if deleted.contains(i) {
                output.append(Line(kind: .removed, text: a[i]))
                i += 1
            } else if inserted.contains(j) {
                output.append(Line(kind: .added, text: b[j]))
                j += 1
            } else {
                output.append(Line(kind: .context, text: a[i]))
                i += 1
                j += 1
            }
        }
        output += old.suffix(tail).map { Line(kind: .context, text: $0) }
        lines = output
        additions = inserted.count
        removals = deleted.count
    }
}

struct ChatCardChangeBadge: View {
    let diff: ChatCardLineDiff
    @Environment(\.colorScheme) private var scheme

    static func summary(_ diff: ChatCardLineDiff, scheme: ColorScheme) -> AttributedString {
        var text = AttributedString()
        if diff.additions > 0 {
            text = AttributedString("+\(diff.additions)")
            text.foregroundColor = ChatCardLineDiff.Line.Kind.added.color(for: scheme)
        }
        if diff.removals > 0 {
            if diff.additions > 0 {
                var separator = AttributedString(" / ")
                separator.foregroundColor = ThemeColor.kTextSubtlest.color(for: scheme)
                text += separator
            }
            var removed = AttributedString("-\(diff.removals)")
            removed.foregroundColor = ChatCardLineDiff.Line.Kind.removed.color(for: scheme)
            text += removed
        }
        return text
    }

    var body: some View {
        Text(Self.summary(diff, scheme: scheme))
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .fixedSize()
            .accessibilityIdentifier("chat-card-diff-summary")
    }
}

struct ChatCardDiffLines: View {
    let diff: ChatCardLineDiff
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(diff.lines.indices, id: \.self) { index in
                let line = diff.lines[index]
                let added = line.kind == .added
                let removed = line.kind == .removed
                let color = line.kind.color(for: scheme)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: added ? "+" : removed ? "−" : " ").monospaced().accessibilityHidden(true)
                    Text(verbatim: line.text.isEmpty ? " " : line.text)
                        .strikethrough(removed)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 13))
                .foregroundStyle(color)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(color.opacity(added || removed ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

struct ChatCardDiffView: View {
    let title: String
    let diffContent: ToolResultDiffContent

    @Environment(\.colorScheme) private var scheme
    private enum Comparison: Sendable {
        case inline(QuickActionDiff)
        case lines(ChatCardLineDiff)
    }
    @State private var computedDiff: Comparison?
    @State private var isComputing = true
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(NSLocalizedString("改动对比", comment: ""))
                    .font(.system(size: 12.5, weight: .semibold))
                    .fixedSize()
                    .foregroundStyle(ThemeColor.kText.color(for: scheme))
                if !isComputing, case .lines(let diff) = computedDiff {
                    ChatCardChangeBadge(diff: diff)
                }
                if !title.isEmpty {
                    Text(title)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(ThemeColor.kTextSubtlest.color(for: scheme))
                        .fileNameLineLimit(1)
                }
                Spacer(minLength: 8)
                Button(copied ? NSLocalizedString("已复制", comment: "") : NSLocalizedString("复制新内容", comment: "")) {
                    if MessageClipboard.copy(diffContent.after) {
                        copied = true
                    }
                }
                .buttonStyle(.pressScale)
                .fixedSize()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                .padding(.horizontal, 8)
                .frame(height: ChatCardTokens.richActionSize)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(ThemeColor("backgroundPrimarySubtle").color(for: scheme))
                )
            }

            AskyScrollView(.vertical) {
                Group {
                    if isComputing {
                        HStack {
                            Spacer(minLength: 0)
                            ProgressView()
                                .controlSize(.small)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 24)
                    } else if case .lines(let diff) = computedDiff {
                        ChatCardDiffLines(diff: diff)
                    } else if case .inline(let inline) = computedDiff {
                        Text(inline.attributed(for: scheme))
                            .font(.system(size: 13))
                            .lineSpacing(4)
                            .foregroundStyle(ThemeColor.kText.color(for: scheme))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(NSLocalizedString("暂无差异", comment: ""))
                            .font(.system(size: 13))
                            .foregroundStyle(ThemeColor.kTextSubtle.color(for: scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: ChatCardTokens.diffMaxHeight)
        }
        .padding(ChatCardTokens.richBlockInset)
        .frame(width: ChatCardTokens.diffWidth)
        .accessibilityIdentifier("chat-card-diff")
        .task(id: diffContent) {
            copied = false
            isComputing = true
            let before = diffContent.before
            let after = diffContent.after
            let result = await Task.detached(priority: .userInitiated) { () -> Comparison? in
                guard before != after else { return nil }
                if before.contains(where: \.isNewline) || after.contains(where: \.isNewline) {
                    let diff = ChatCardLineDiff(before: before, after: after)
                    if diff.additions + diff.removals > 0 { return .lines(diff) }
                }
                return QuickActionDiff(before: before, after: after).map(Comparison.inline)
            }.value
            guard !Task.isCancelled else { return }
            computedDiff = result
            isComputing = false
        }
    }
}
