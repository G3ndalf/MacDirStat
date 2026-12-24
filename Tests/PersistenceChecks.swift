import Foundation

@main
struct PersistenceChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("Source", isDirectory: true)
        let maps = base.appendingPathComponent("Maps", isDirectory: true)
        let backup = base.appendingPathComponent("Backup", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 15_000).write(to: source.appendingPathComponent("example"))
        let archive = ScanArchive(directory: maps)
        let model = Model(archive: archive)
        func waitForScan() async throws {
            for _ in 0..<5000 {
                if model.progress == nil && !model.loadingMap { return }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            preconditionFailure("Test scan did not finish")
        }
        model.section = .largest
        model.scan(source)
        try await waitForScan()
        precondition(model.level?.absolute == true)
        for _ in 0..<4 {
            model.scan(source)
            try await waitForScan()
        }
        model.flush()
        let previous = model.snapshots.map(\.key)
        precondition(previous.count == 5 && archive.index().count == 5)
        // Force a write failure without exhausting the disk or changing permissions.
        try fm.moveItem(at: maps, to: backup)
        try Data().write(to: URL(fileURLWithPath: maps.path, isDirectory: false))
        try Data([2]).write(to: source.appendingPathComponent("new"))
        model.scan(source)
        try await waitForScan()
        model.flush()
        for _ in 0..<1000 {
            if model.saveWarning != nil { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        precondition(model.saveWarning != nil && model.snapshots.map(\.key) == previous)
        precondition(model.recent.isEmpty && model.result?.root.count == 2)
        model.home()
        try fm.removeItem(at: URL(fileURLWithPath: maps.path, isDirectory: false))
        try fm.moveItem(at: backup, to: maps)
        model.openMap(model.maps[0])
        try await waitForScan()
        precondition(model.result?.root.count == 1)
        print("PASS  failed archive write preserves five earlier snapshots")
    }
}
