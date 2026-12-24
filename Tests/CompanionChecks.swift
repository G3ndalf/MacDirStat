import Foundation

@main
struct CompanionChecks {
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("CompanionChecks-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func folder(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path, isDirectory: true)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let apps = try folder("Applications")
        let library = try folder("Library")
        let target = try folder("SimulatedTrash")
        let catalog = AppCatalog(roots: [apps], library: library)
        func makeApp(_ name: String, _ id: String) throws -> InstalledApp {
            let contents = try folder("Applications/" + name + ".app/Contents")
            let meta = ["CFBundleIdentifier": id, "CFBundleShortVersionString": "1.0"]
            try PropertyListSerialization.data(fromPropertyList: meta, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            let found = try catalog.scan { _, _ in }
            return found.first { $0.identifier == id }!
        }
        func recycle(_ url: URL) throws -> URL {
            let destination = target.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        }

        let id = "org.example.editor"
        let app = try makeApp("Editor", id)
        let cache = try folder("Library/Caches/" + id)
        let nested = try folder("Library/Caches/" + id + "/images").appendingPathComponent("tiny")
        let pref = try folder("Library/Preferences").appendingPathComponent(id + ".plist")
        let logs = try folder("Library/Logs/" + id)
        let other = try folder("Library/Application Support/" + id + "/backup.app")
        try Data([1]).write(to: nested)
        try Data([2]).write(to: pref)
        let before = try catalog.plan(app)
        let paths: Set<String> = [cache.path, pref.path, logs.path]
        precondition(Set(before.items.map(\.id)) == paths)
        precondition(fm.fileExists(atPath: other.path))

        // Preferences changed in place. The inode and allocated blocks are unchanged.
        try Data([3, 4]).write(to: pref)
        do {
            _ = try await catalog.remove(before, selected: [pref.path], running: { false },
                recycle: { _ in fatalError("Moved the app with stale preferences selected") })
            fatalError("A changed regular file was accepted")
        } catch is CatalogFailure {}

        // Replacing a descendant keeps the cache root and total byte count intact.
        try fm.moveItem(at: nested, to: root.appendingPathComponent("original"))
        try Data([5]).write(to: nested)
        do {
            _ = try await catalog.remove(before, selected: [cache.path], running: { false },
                recycle: { _ in fatalError("Moved the app with a stale cache selected") })
            fatalError("A changed subtree was accepted")
        } catch is CatalogFailure {}
        precondition(fm.fileExists(atPath: app.id))

        // Simulate an authorization dialog followed by another filesystem operation.
        // Changes at either boundary must prevent later companion moves.
        let reviewed = try catalog.plan(app)
        let skipped = try await catalog.remove(reviewed, selected: paths, running: { false },
            recycle: { url in
                let destination = try recycle(url)
                try Data([6]).write(to: nested.deletingLastPathComponent().appendingPathComponent("added"))
                return destination
            },
            moveData: { url in
                precondition(url.path == logs.path)
                _ = try recycle(url)
                try Data([7, 8, 9]).write(to: pref)
            })
        precondition(skipped == [cache.path, pref.path])
        precondition(!fm.fileExists(atPath: logs.path) && !fm.fileExists(atPath: app.id))
        precondition(fm.fileExists(atPath: pref.path) && fm.fileExists(atPath: nested.path))

        let standaloneID = "org.example.standalone"
        let standalone = try makeApp("Standalone", standaloneID)
        let mutable = try folder("Library/Caches/" + standaloneID)
        let packageOnly = try catalog.plan(standalone)
        precondition(packageOnly.items.count == 1)
        let fresh = mutable.appendingPathComponent("new")
        try Data([1]).write(to: fresh)
        let left = try await catalog.remove(packageOnly, selected: [], running: { false }, recycle: recycle,
            moveData: { _ in fatalError("Moved a deselected companion") })
        precondition(left.isEmpty && !fm.fileExists(atPath: standalone.id) && fm.fileExists(atPath: fresh.path))
        print("PASS  stale app data, changed subtrees, delayed companion changes, independent package removal")
    }
}
