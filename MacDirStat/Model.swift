import SwiftUI
import AppKit

func sizeText(_ value: Int64, detailed: Bool = false) -> String {
    let units = appEnglish ? ["B", "KB", "MB", "GB", "TB", "PB"] : ["Б", "КБ", "МБ", "ГБ", "ТБ", "ПБ"]
    var n = Double(value)
    var i = 0
    while n >= 1000 && i < units.count - 1 { n /= 1000; i += 1 }
    let formatted = n.formatted(.number.precision(.fractionLength(0...(detailed ? 3 : (n >= 100 ? 0 : 1)))).locale(Locale(identifier: appEnglish ? "en_US" : "ru_RU")))
    return "\(formatted) \(units[i])"
}

func shareText(_ bytes: Int64, of total: Int64) -> String {
    let value = total > 0 ? Double(bytes) * 100 / Double(total) : 0
    if value > 0 && value < 0.1 { return L("<0,1%", "<0.1%") }
    return value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: appEnglish ? "en_US" : "ru_RU"))) + "%"
}

enum WorkspaceSection: String, Hashable { case overview, map, largest, applications, duplicates, cleanup, developers, history, preferences }

struct Level: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
    let entries: [Entry]
    let bytes: Int64
    let count: Int
    let absolute: Bool
    var items: [Entry] {
        guard entries.count > 72 else { return entries }
        let visible = entries.prefix(71)
        let remaining = bytes - visible.reduce(0) { $0 + $1.bytes }
        if remaining <= 0 { return Array(visible) }
        return Array(visible) + [Entry(file: L("Остальные", "Others") + " (\(entries.count - 71))", bytes: remaining)]
    }

    init(_ folder: Entry, url: URL, title: String) {
        self.url = url
        self.title = title
        entries = folder.children ?? []
        count = folder.count
        bytes = folder.bytes
        absolute = false
    }

    init(entries: [Entry], url: URL, title: String, absolute: Bool) {
        self.entries = entries
        self.url = url
        self.title = title
        self.absolute = absolute
        count = entries.reduce(0) { $0 + $1.count }
        bytes = entries.reduce(0) { $0 + $1.bytes }
    }

    func path(_ entry: Entry) -> URL {
        absolute ? URL(fileURLWithPath: entry.name, isDirectory: false)
            : url.appendingPathComponent(entry.name, isDirectory: entry.children != nil)
    }
}

// Entries are immutable references. A saved view shares the existing scan tree.
struct RecentScan: Identifiable {
    let url: URL
    let time: Date
    let result: ScanResult
    var stack: [Level]
    var selected: Entry?
    var id: String { url.path }
    var title: String { stack.first?.title ?? url.lastPathComponent }
    var timestamp: String { time.formatted(date: .abbreviated, time: .shortened) }
}

@MainActor
final class Model: ObservableObject {
    @Published var dropping = false
    @Published var disks: [URL] = []
    @Published var result: ScanResult?
    @Published var stack: [Level] = []
    @Published var progress: ScanProgress? {
        didSet { if progress == nil && !changes.isEmpty { Task { applyChangesIfIdle() } } }
    }
    @Published var previewVisible = false
    @Published var completed: ScanResult?
    @Published var selected: Entry?
    @Published var hover: Entry?
    @Published var error: String?
    @Published var showIssues = false
    @Published var source: URL?
    @Published private(set) var recent: [RecentScan] = []
    @Published private(set) var homeVisible = true
    private var worker: Task<ScanResult, Error>?
    private var request = UUID()

    private let archive: ScanArchive?
    @Published private(set) var maps: [MapInfo]
    @Published private(set) var snapshots: [MapInfo]
    @Published private(set) var loadingMap = false
    @Published private(set) var refreshing = false
    @Published var saveWarning: String?
    @Published var section: WorkspaceSection = .overview
    private var changes = Set<URL>()
    private var rejectedSnapshots = Set<UUID>()

    // Remember paths, not whole trees, once a snapshot is evicted from memory.
    private struct Position: Equatable {
        let folder: URL
        let absolute: Bool
        let selection: URL?
    }
    private var positions: [String: Position] = [:]
    private var previewOrigin: (wanted: Position, displayed: Position)?

    private var position: Position? {
        guard let level else { return nil }
        return Position(folder: level.url, absolute: level.absolute, selection: selected.map(level.path))
    }

    init(archive: ScanArchive? = nil) {
        self.archive = archive
        let index = archive?.index() ?? []
        self.snapshots = index
        self.maps = Self.current(index)
    }

    private static func current(_ versions: [MapInfo]) -> [MapInfo] {
        var seen = Set<String>()
        return versions.filter { seen.insert($0.id).inserted }
    }

    func flush() { archive?.flush() }

    private func persist(_ snapshot: RecentScan) {
        let info = MapInfo(snapshot, key: UUID())
        // Keep five completed snapshots per location. A partial cloud scan
        // has its own slot; it never replaces the last complete scan.
        let previous = snapshots.filter { $0.id == info.id }
        let keep = archive == nil ? 0 : (info.partial ? 5 : 4)
        let old = previous.filter(\.partial) + Array(previous.filter { !$0.partial }.dropFirst(keep))
        let keys = Set(old.map(\.key))
        snapshots.removeAll { keys.contains($0.key) }
        snapshots.insert(info, at: 0)
        maps = Self.current(snapshots)
        archive?.save(info, result: snapshot.result, pruning: old) { [weak self] failure in
            guard let failure else { return }
            Task { @MainActor in
                guard let self else { return }
                self.rejectedSnapshots.insert(info.key)
                // The archive prunes older files only after a successful write.
                // Match that guarantee in memory, even with a cloud pass in flight.
                if self.maps.contains(where: { $0.key == info.key }) {
                    self.recent.removeAll { $0.id == info.id }
                }
                self.snapshots.removeAll { $0.key == info.key }
                let existing = Set(self.snapshots.map(\.key))
                for prior in old where !existing.contains(prior.key) && !self.rejectedSnapshots.contains(prior.key) {
                    self.snapshots.append(prior)
                }
                self.snapshots.sort { $0.time > $1.time }
                self.maps = Self.current(self.snapshots)
                self.saveWarning = L("Не удалось сохранить карту. В истории остались предыдущие снимки. ",
                                     "Couldn’t save the map. History still shows your previous snapshots. ") + failure
            }
        }
    }

    func version(_ info: MapInfo) async throws -> ScanResult {
        if maps.first(where: { $0.id == info.id })?.key == info.key,
           let cached = recent.first(where: { $0.id == info.id }) { return cached.result }
        guard let archive else { throw CocoaError(.fileNoSuchFile) }
        return try await archive.readSnapshot(info)
    }

    func openLargest(_ info: MapInfo) {
        openMap(info, showLargest: true)
    }

    func openMap(_ info: MapInfo, target: URL? = nil, showLargest: Bool = false) {
        guard maps.contains(where: { $0.key == info.key }) else { return }
        if let saved = recent.first(where: { $0.id == info.id }) {
            resume(saved)
            if let target { navigate(to: target, file: nil) }
            if showLargest { largest(true) }
            return
        }
        guard let archive else { return }
        rememberPosition()
        cancel()
        let token = request
        loadingMap = true
        archive.load(info) { [weak self] response in
            Task { @MainActor in
                guard let self, self.request == token else { return }
                self.loadingMap = false
                guard self.maps.contains(where: { $0.key == info.key }) else {
                    if let fresh = self.maps.first(where: { $0.id == info.id }) {
                        self.openMap(fresh, target: target, showLargest: showLargest)
                    }
                    return
                }
                switch response {
                case .failure:
                    self.error = L("Не удалось прочитать карту. Обнови её круглой стрелкой.",
                                   "Could not read the map. Use the refresh button to scan again.")
                case .success(let output):
                    let saved = self.snapshot(output, url: info.url, time: info.time, title: info.title)
                    self.cache(saved)
                    self.resume(saved)
                    if let target, let root = saved.stack.first {
                        if let route = FileTrail.levels(to: target, from: root) {
                            self.stack = route
                            self.selected = nil
                        } else { self.scan(target) }
                    }
                    if showLargest { self.largest(true) }
                }
            }
        }
    }

    func forgetMap(_ info: MapInfo) {
        if maps.contains(where: { $0.key == info.key }) {
            if source?.path == info.id {
                cancel()
                clearView()
                homeVisible = true
            }
            positions[info.id] = nil
            recent.removeAll { $0.id == info.id }
        }
        snapshots.removeAll { $0.key == info.key }
        maps = Self.current(snapshots)
        rejectedSnapshots.insert(info.key)
        archive?.remove(info) { [weak self] failure in
            guard let failure else { return }
            Task { @MainActor in
                guard let self else { return }
                self.rejectedSnapshots.remove(info.key)
                if !self.snapshots.contains(where: { $0.key == info.key }) {
                    self.snapshots.append(info)
                    self.snapshots.sort { $0.time > $1.time }
                    self.maps = Self.current(self.snapshots)
                }
                self.saveWarning = L("Не удалось удалить снимок. ", "Could not remove the snapshot. ") + failure
            }
        }
    }

    var level: Level? { stack.last }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Открыть", "Open")
        panel.message = L("Выбери папку или диск для анализа", "Choose a folder or volume to scan")
        if panel.runModal() == .OK, let url = panel.url { openOrScan(url) }
    }

    func cancel() {
        request = UUID()
        loadingMap = false
        worker?.cancel()
        worker = nil
        progress = nil
        previewVisible = false
        previewOrigin = nil
        source = stack.first?.url
    }

    private func rememberPosition() {
        guard let root = stack.first, let position, let result else { return }
        positions[root.url.path] = position
        guard let index = recent.firstIndex(where: { $0.id == root.url.path }),
              recent[index].result.root === result.root else { return }
        var snapshot = recent[index]
        snapshot.stack = stack
        snapshot.selected = selected
        recent[index] = snapshot
    }

    // Rebuild real directory levels from path components against the new tree.
    // If a folder vanished, fall back to the deepest surviving ancestor.
    private func snapshot(_ output: ScanResult, url: URL, time: Date, title: String) -> RecentScan {
        let root = Level(output.root, url: url, title: title)
        var route = [root]
        var focus: Entry?
        if let position = positions[url.path] {
            if position.absolute {
                route.append(Level(entries: output.largest, url: url, title: L("Крупные файлы", "Largest files"), absolute: true))
            } else {
                var cursor = position.folder
                while cursor.path != url.path && FileTrail.inside(cursor, root: url) {
                    if let levels = FileTrail.levels(to: cursor, from: root) { route = levels; break }
                    cursor.deleteLastPathComponent()
                }
            }
            if let target = position.selection, let last = route.last {
                let name = last.absolute ? target.path : target.lastPathComponent
                focus = last.entries.first { $0.name == name && last.path($0).path == target.path }
            }
        }
        return RecentScan(url: url, time: time, result: output, stack: route, selected: focus)
    }

    private func cache(_ saved: RecentScan) {
        recent.removeAll { $0.id == saved.id }
        recent.insert(saved, at: 0)
        guard archive != nil else { return }
        let limit = recent.prefix(2).reduce(0) { $0 + $1.result.root.count } > 500_000 ? 1 : 2
        if recent.count > limit {
            let removed = Array(recent.dropFirst(limit))
            recent.removeLast(removed.count)
            // Release large object graphs on a utility queue.
            DispatchQueue.global(qos: .utility).async { withExtendedLifetime(removed) {} }
        }
    }

    @discardableResult
    private func record(_ output: ScanResult, url: URL, cacheInMemory: Bool = true) -> RecentScan {
        if stack.first?.url.path == url.path { rememberPosition() }
        // A cloud selection may be absent from the local preview. Restore it
        // on completion only if the user hasn't navigated to another item.
        if previewVisible, let origin = previewOrigin, position == origin.displayed {
            positions[url.path] = origin.wanted
        }
        let saved = snapshot(output, url: url, time: Date(), title: FileManager.default.displayName(atPath: url.path))
        if cacheInMemory { cache(saved) }
        else { recent.removeAll { $0.id == url.path } }
        persist(saved)
        return saved
    }

    private func display(_ saved: RecentScan) {
        source = saved.url
        stack = saved.stack
        result = saved.result
        selected = saved.selected
        completed = nil
        hover = nil
    }

    /// Enqueue only paths known to have reached Trash, never unchecked items.
    func refreshChangedPaths(_ urls: [URL]) {
        changes.formUnion(urls.filter(\.isFileURL).map(\.standardizedFileURL))
        applyChangesIfIdle()
    }

    private func applyChangesIfIdle() {
        guard !refreshing, progress == nil, !changes.isEmpty else { return }
        refreshing = true
        Task {
            defer { refreshing = false }
            while progress == nil && !changes.isEmpty {
                let urls = Array(changes)
                changes.removeAll()
                let targets = maps.filter { info in
                    urls.contains { FileTrail.inside($0, root: info.url) || FileTrail.inside(info.url, root: $0) }
                }
                for info in targets {
                    if progress != nil { changes.formUnion(urls); return }
                    do {
                        let previous = try await version(info)
                        let replacement = await Task.detached(priority: .utility) {
                            previous.removing(urls, under: info.url)
                        }.value
                        guard let replacement, maps.contains(where: { $0.key == info.key }) else { continue }
                        if progress != nil { changes.formUnion(urls); return }
                        let active = source?.path == info.id && !homeVisible
                        let saved = record(replacement, url: info.url, cacheInMemory: active || archive == nil)
                        if active { display(saved) }
                    } catch {
                        saveWarning = L("Не удалось обновить сохранённую карту. ", "Could not update the saved map. ") + info.title
                    }
                }
            }
        }
    }

    func home() {
        rememberPosition()
        homeVisible = true
        section = .overview
        hover = nil
        // Let the cloud pass finish in the background. It will update its own snapshot.
        if previewVisible { return }
        cancel()
        clearView()
    }

    private func clearView() {
        result = nil
        completed = nil
        stack = []
        hover = nil
        selected = nil
        source = nil
    }

    func forget(_ snapshot: RecentScan) {
        if let info = maps.first(where: { $0.id == snapshot.id }) { forgetMap(info) }
    }

    func resume(_ snapshot: RecentScan) {
        rememberPosition()
        guard let saved = recent.first(where: { $0.id == snapshot.id }) else { return }
        if previewVisible && source?.path == saved.id {
            homeVisible = false
            return
        }
        cancel()
        cache(saved)
        display(saved)
        homeVisible = false
    }

    func openOrScan(_ input: URL) {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        if let saved = recent.first(where: { $0.id == url.path }) {
            let showLargest = homeVisible && section == .largest
            resume(saved)
            if showLargest { largest(true) }
            return
        }
        if let saved = maps.first(where: { $0.id == url.path }) {
            openMap(saved, showLargest: homeVisible && section == .largest)
            return
        }
        // A selected subfolder can already be present in a larger scan.
        for saved in recent {
            guard let root = saved.stack.first,
                  let route = FileTrail.levels(to: url, from: root) else { continue }
            resume(saved)
            stack = route
            selected = nil
            return
        }
        if let saved = maps.first(where: { info in
            FileTrail.inside(url, root: info.url) && !recent.contains(where: { $0.id == info.id })
        }) { openMap(saved, target: url); return }
        scan(url)
    }

    func showComplete() {
        guard let completed, let source else { return }
        rememberPosition()
        let saved = snapshot(completed, url: source, time: Date(),
                             title: FileManager.default.displayName(atPath: source.path))
        cache(saved)
        display(saved)
    }

    func scan(_ input: URL) {
        rememberPosition()
        cancel()
        if homeVisible { clearView() }
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        source = url
        let token = request
        let showLargest = homeVisible && section == .largest
        progress = ScanProgress(folder: url.path)
        let update: @Sendable (ScanProgress) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.request == token, let current = self.progress,
                      value.updated >= current.updated else { return }
                self.progress = value
            }
        }
        let preview: @Sendable (ScanResult) -> Void = { [weak self] partial in
            Task { @MainActor in
                guard let self, self.request == token, self.progress != nil else { return }
                let saved = self.record(partial, url: url)
                self.display(saved)
                if showLargest { self.largest(true) }
                if let wanted = self.positions[url.path], let displayed = self.position {
                    self.previewOrigin = (wanted, displayed)
                }
                self.homeVisible = false
                self.previewVisible = true
            }
        }
        let excludeCloud = UserDefaults.standard.bool(forKey: "excludeCloud")
        let task = Task.detached(priority: .userInitiated) {
            try DiskScanner(excludeCloud: excludeCloud, preview: preview, report: update).scan(url)
        }
        worker = task
        Task {
            do {
                let output = try await task.value
                guard request == token else { return }
                let saved = record(output, url: url)
                if previewVisible && homeVisible {
                    clearView()
                } else {
                    display(saved)
                    if showLargest && !previewVisible { largest(true) }
                    homeVisible = false
                }
            } catch {
                guard request == token else { return }
                self.error = error.localizedDescription
                source = stack.first?.url
            }
            progress = nil
            previewVisible = false
            previewOrigin = nil
            worker = nil
        }
    }

    func jump(_ index: Int) {
        guard stack.indices.contains(index) else { return }
        stack.removeLast(stack.count - 1 - index)
        hover = nil
        selected = nil
    }

    func largest(_ on: Bool) {
        guard let result, let source else { return }
        jump(0)
        if on {
            stack.append(Level(entries: result.largest, url: source, title: L("Крупные файлы", "Largest files"), absolute: true))
        }
    }

    func open(_ item: Entry, group: Bool = false) {
        guard let level else { return }
        hover = nil
        selected = nil
        if group {
            stack.append(Level(entries: Array(level.entries.dropFirst(71)), url: level.url,
                               title: L("Остальные", "Others"), absolute: level.absolute))
        } else if item.children != nil {
            stack.append(Level(item, url: level.path(item), title: item.name))
        } else {
            selected = item
        }
    }

    func reveal(_ item: Entry?) {
        guard let level else { return }
        NSWorkspace.shared.activateFileViewerSelecting([item.map(level.path) ?? level.url])
    }
}
