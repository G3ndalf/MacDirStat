import Foundation

/// A directory comparison keeps just one row for a whole added or removed subtree.
/// Descending through a row compares its immediate children on demand.
struct HistoryDiff: Identifiable, Sendable {
    let name: String
    let before: Entry?
    let after: Entry?
    var id: String { name }
    var delta: Int64 { (after?.bytes ?? 0) - (before?.bytes ?? 0) }
    var folder: Bool { before?.children != nil || after?.children != nil }

    func changes() -> [HistoryDiff] {
        var old = [String: Entry]()
        for child in before?.children ?? [] { old[child.name] = child }
        var rows: [HistoryDiff] = []
        for child in after?.children ?? [] {
            let previous = old.removeValue(forKey: child.name)
            if let previous, previous.bytes == child.bytes, child.children == nil, previous.children == nil {
                continue
            }
            rows.append(HistoryDiff(name: child.name, before: previous, after: child))
        }
        for child in old.values {
            rows.append(HistoryDiff(name: child.name, before: child, after: nil))
        }
        return rows.sorted {
            abs($0.delta) == abs($1.delta) ? $0.name < $1.name : abs($0.delta) > abs($1.delta)
        }
    }
}

extension ScanResult {
    /// Apply only confirmed moves from this app. Old snapshots remain immutable.
    /// No disk access and no guessed new Trash path. A fresh scan accounts for Trash.
    func removing(_ urls: [URL], under folder: URL) -> ScanResult? {
        let components = folder.pathComponents
        let paths = urls.compactMap { url -> ArraySlice<String>? in
            let path = url.pathComponents
            if components.starts(with: path) { return [] }
            guard path.starts(with: components) else { return nil }
            return path.dropFirst(components.count)
        }
        guard !paths.isEmpty else { return nil }

        func prune(_ node: Entry, _ targets: [ArraySlice<String>]) -> Entry {
            guard let children = node.children else { return node }
            if targets.contains(where: { $0.isEmpty }) {
                return Entry(folder: node.name, children: [])
            }
            let grouped = Dictionary(grouping: targets, by: { $0.first! })
            var changed = false
            let kept = children.compactMap { child -> Entry? in
                guard let hits = grouped[child.name] else { return child }
                if hits.contains(where: { $0.count == 1 }) { changed = true; return nil }
                let replacement = prune(child, hits.map { $0.dropFirst() })
                if replacement !== child { changed = true }
                return replacement
            }
            return changed ? Entry(folder: node.name, children: kept, modified: node.modified,
                                   diskIdentity: node.diskIdentity) : node
        }

        let updated = prune(root, paths)
        guard updated !== root else { return nil }

        // Recompute only if a former top-100 file disappeared, pruning entire
        // small subtrees once their total is below the smallest current hit.
        var top = largest
        if updated.count == 0 {
            top = []
        } else if largest.contains(where: { file in
            urls.contains { file.name == $0.path || file.name.hasPrefix($0.path + "/") }
        }) {
            top.removeAll(keepingCapacity: true)
            func visit(_ entry: Entry, prefix: String) {
                for child in entry.children ?? [] where child.bytes > 0 {
                    if top.count == 100 && child.bytes < top[99].bytes { break }
                    if child.children != nil {
                        visit(child, prefix: prefix + child.name + "/")
                    } else {
                        let item = Entry(file: prefix + child.name, bytes: child.bytes,
                                         modified: child.modified, diskIdentity: child.diskIdentity)
                        let index = top.firstIndex { Entry.larger(item, $0) } ?? top.endIndex
                        if index < 100 { top.insert(item, at: index) }
                        if top.count > 100 { top.removeLast() }
                    }
                }
            }
            visit(updated, prefix: folder.path == "/" ? "/" : folder.path + "/")
        }
        var stats = progress
        stats.bytes = updated.bytes
        stats.files = updated.count
        return ScanResult(root: updated, progress: stats, issues: issues, legacyIssues: legacyIssues,
                          largest: top, pending: pending, excludedCloud: excludedCloud, adjusted: true)
    }
}
