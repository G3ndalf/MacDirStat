import SwiftUI
import AppKit

func sizeText(_ value: Int64, detailed: Bool = false) -> String {
    let units = ["Б", "КБ", "МБ", "ГБ", "ТБ", "ПБ"]
    var n = Double(value)
    var i = 0
    while n >= 1000 && i < units.count - 1 { n /= 1000; i += 1 }
    let formatted = n.formatted(.number.precision(.fractionLength(0...(detailed ? 3 : (n >= 100 ? 0 : 1)))).locale(Locale(identifier: "ru_RU")))
    return "\(formatted) \(units[i])"
}

func shareText(_ bytes: Int64, of total: Int64) -> String {
    let value = total > 0 ? Double(bytes) * 100 / Double(total) : 0
    if value > 0 && value < 0.1 { return "<0,1%" }
    return value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "ru_RU"))) + "%"
}

enum WorkspaceSection: String, Hashable { case overview, applications, history }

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
        return Array(visible) + [Entry(file: "Остальные (\(entries.count - 71))", bytes: remaining)]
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
    @Published var progress: ScanProgress?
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
    @Published private(set) var loadingMap = false
    @Published var saveWarning: String?
    @Published var section: WorkspaceSection = .overview

    init(archive: ScanArchive? = nil) {
        self.archive = archive
        self.maps = archive?.index() ?? []
    }

    func flush() { archive?.flush() }

    private func persist(_ snapshot: RecentScan) {
        let info = MapInfo(snapshot, key: maps.first { $0.id == snapshot.id }?.key ?? UUID())
        maps.removeAll { $0.id == info.id }
        maps.insert(info, at: 0)
        archive?.save(info, result: snapshot.result) { [weak self] failure in
            guard let failure else { return }
            Task { @MainActor in self?.saveWarning = "Карта доступна только в памяти. " + failure }
        }
    }

    func openMap(_ info: MapInfo, target: URL? = nil) {
        if let saved = recent.first(where: { $0.id == info.id }) {
            resume(saved)
            if let target { navigate(to: target, file: nil) }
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
                switch response {
                case .failure:
                    self.error = "Не удалось прочитать карту. Запусти новое сканирование через круглую стрелку."
                case .success(let output):
                    let root = Level(output.root, url: info.url, title: info.title)
                    self.recent.insert(RecentScan(url: info.url, time: info.time, result: output, stack: [root]), at: 0)
                    self.resume(self.recent[0])
                    if let target {
                        if let route = FileTrail.levels(to: target, from: root) { self.stack = route }
                        else { self.scan(target) }
                    }
                }
            }
        }
    }

    func forgetMap(_ info: MapInfo) {
        if let snapshot = recent.first(where: { $0.id == info.id }) { forget(snapshot); return }
        discard(info)
    }

    private func discard(_ info: MapInfo) {
        maps.removeAll { $0.id == info.id }
        archive?.remove(info) { [weak self] failure in
            guard let failure else { return }
            Task { @MainActor in self?.saveWarning = "Не удалось убрать карту с диска. " + failure }
        }
    }

    var level: Level? { stack.last }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Открыть"
        panel.message = "Выбери папку или диск для анализа"
        if panel.runModal() == .OK, let url = panel.url { openOrScan(url) }
    }

    func cancel() {
        request = UUID()
        loadingMap = false
        worker?.cancel()
        worker = nil
        progress = nil
        previewVisible = false
        source = stack.first?.url
    }

    private func rememberPosition() {
        guard let root = stack.first, let result,
              let index = recent.firstIndex(where: { $0.id == root.url.path }),
              recent[index].result.root === result.root else { return }
        var snapshot = recent[index]
        snapshot.stack = stack
        snapshot.selected = selected
        recent[index] = snapshot
    }

    private func record(_ output: ScanResult, url: URL) {
        let root = Level(output.root, url: url, title: FileManager.default.displayName(atPath: url.path))
        recent.removeAll { $0.id == url.path }
        recent.insert(RecentScan(url: url, time: Date(), result: output, stack: [root]), at: 0)
        persist(recent[0])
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
        if homeVisible && source?.path == snapshot.id {
            cancel()
            clearView()
        }
        recent.removeAll { $0.id == snapshot.id }
        if let info = maps.first(where: { $0.id == snapshot.id }) { discard(info) }
    }

    func resume(_ snapshot: RecentScan) {
        rememberPosition()
        guard let saved = recent.first(where: { $0.id == snapshot.id }) else { return }
        if previewVisible && source?.path == saved.id {
            homeVisible = false
            return
        }
        cancel()
        source = saved.url
        stack = saved.stack
        result = saved.result
        selected = saved.selected
        completed = nil
        hover = nil
        homeVisible = false
    }

    func openOrScan(_ input: URL) {
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        if let saved = recent.first(where: { $0.id == url.path }) {
            resume(saved)
            return
        }
        if let saved = maps.first(where: { $0.id == url.path }) {
            openMap(saved)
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

    private func display(_ output: ScanResult, url: URL) {
        result = output
        completed = nil
        stack = [Level(output.root, url: url, title: FileManager.default.displayName(atPath: url.path))]
        selected = nil
        hover = nil
    }

    func showComplete() {
        guard let completed, let source else { return }
        display(completed, url: source)
    }

    func scan(_ input: URL) {
        rememberPosition()
        cancel()
        if homeVisible { clearView() }
        let url = input.standardizedFileURL.resolvingSymlinksInPath()
        source = url
        let token = request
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
                self.record(partial, url: url)
                self.display(partial, url: url)
                self.homeVisible = false
                self.previewVisible = true
            }
        }
        let task = Task.detached(priority: .userInitiated) {
            try DiskScanner(preview: preview, report: update).scan(url)
        }
        worker = task
        Task {
            do {
                let output = try await task.value
                guard request == token else { return }
                record(output, url: url)
                if previewVisible && homeVisible {
                    clearView()
                } else if previewVisible && (stack.count > 1 || selected != nil) {
                    completed = output
                } else {
                    display(output, url: url)
                    homeVisible = false
                }
            } catch {
                guard request == token else { return }
                self.error = error.localizedDescription
                source = stack.first?.url
            }
            progress = nil
            previewVisible = false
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
            stack.append(Level(entries: result.largest, url: source, title: "Крупные файлы", absolute: true))
        }
    }

    func open(_ item: Entry, group: Bool = false) {
        guard let level else { return }
        hover = nil
        selected = nil
        if group {
            stack.append(Level(entries: Array(level.entries.dropFirst(71)), url: level.url,
                               title: "Остальные", absolute: level.absolute))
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
