import SwiftUI
import Theme

/// Visual annotations never become part of the text used by Copy or Insert.
struct QuickActionDiff {
    enum Kind { case original, deletion, insertion }
    struct Run {
        let kind: Kind
        let text: String
    }
    let runs: [Run]
    let inlineByDefault: Bool

    init?(before: String, after: String) {
        guard before != after else { return nil }
        let old = Array(before), new = Array(after)
        let limit = min(old.count, new.count)
        var start = 0, suffix = 0
        while start < limit, old[start] == new[start] { start += 1 }
        while suffix < limit - start, old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        let a = Array(old[start..<(old.count - suffix)])
        let b = Array(new[start..<(new.count - suffix)])
        // Keep an inexpensive block comparison available for long rewrites.
        // Start with the clean output so readers need not scroll past the original.
        inlineByDefault = a.count + b.count <= 1600
        if !inlineByDefault {
            runs = [Run(kind: .original, text: String(old.prefix(start))),
                    Run(kind: .deletion, text: String(a)),
                    Run(kind: .insertion, text: String(b)),
                    Run(kind: .original, text: String(new.suffix(suffix)))].filter { !$0.text.isEmpty }
            return
        }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        // Merge isolated matching letters inside a rewritten phrase. Otherwise
        // a single shared character can break a word into several red/green runs.
        let common = zip(a.indices.filter { !removed.contains($0) }, b.indices.filter { !inserted.contains($0) })
        for (left, right) in common where a[left].isLetter {
            if (removed.contains(left - 1) || inserted.contains(right - 1))
                && (removed.contains(left + 1) || inserted.contains(right + 1)) {
                removed.insert(left)
                inserted.insert(right)
            }
        }
        var output: [Run] = []
        func append(_ kind: Kind, _ slice: ArraySlice<Character>) {
            if !slice.isEmpty { output.append(Run(kind: kind, text: String(slice))) }
        }
        append(.original, old.prefix(start))
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let oldStart = i, newStart = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            append(.deletion, a[oldStart..<i])
            append(.insertion, b[newStart..<j])
            let match = j
            while i < a.count && j < b.count && !removed.contains(i) && !inserted.contains(j) {
                i += 1
                j += 1
            }
            append(.original, b[match..<j])
        }
        append(.original, new.suffix(suffix))
        runs = output
    }

    func attributed(for scheme: ColorScheme) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var segment = AttributedString(run.text)
            switch run.kind {
            case .original: break
            case .deletion:
                segment.foregroundColor = ThemeColor.kTextNegative.color(for: scheme)
                segment.strikethroughStyle = .single
            case .insertion:
                segment.foregroundColor = ThemeColor.kTextPositive.color(for: scheme)
                segment.inlinePresentationIntent = .stronglyEmphasized
            }
            result.append(segment)
        }
        return result
    }
}
