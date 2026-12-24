import Foundation

@main
struct FileChecks {
    static func main() async throws {
        try search()
        try await trash()
        print("File search, selection and Trash checks passed")
    }

    private static func search() throws {
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let old = now.addingTimeInterval(-240 * 86_400)
        let movie = Entry(file: "ОТПУСК.MP4", bytes: 1_000_000_001, modified: old)
        let photo = Entry(file: "отпуск.heic", bytes: 900, modified: now)
        let recent = Entry(file: "отпуск.mP4", bytes: 1_000_000_000, modified: now)
        let legacy = Entry(file: "unknown.zip", bytes: 1024)
        let folder = Entry(folder: "Movies", children: [movie, photo])
        let root = Entry(folder: "snapshot", children: [folder, recent, legacy])
        let base = URL(fileURLWithPath: "/snapshot", isDirectory: true)
        var query = FileSearchQuery()
        precondition(!query.active)
        query.name = " отпуск "
        query.media = .video
        query.suffix = ".Mp4 "
        query.minimum = 1_000_000_000
        query.age = .sixMonths
        let hit = try FileSearchResults.find(in: root, url: base, query: query, now: now)
        precondition(hit.count == 1 && hit.matches[0].entry === movie)
        precondition(hit.matches[0].url.path == "/snapshot/Movies/ОТПУСК.MP4")
        let selection = MapTrashSelection(hit.matches)
        precondition(selection.urls == [hit.matches[0].url])
        precondition(selection.expected[hit.matches[0].id] === movie)

        query = FileSearchQuery(age: .since, date: now)
        let newer = try FileSearchResults.find(in: root, url: base, query: query)
        precondition(newer.unknownDates && newer.count == 2)
        query.age = .before
        let older = try FileSearchResults.find(in: root, url: base, query: query)
        precondition(older.unknownDates && older.count == 1 && older.matches[0].entry === movie)
        query = FileSearchQuery(media: .archive)
        let archives = try FileSearchResults.find(in: root, url: base, query: query)
        precondition(archives.count == 1 && archives.matches[0].entry === legacy)
        let count = FileSearchResults.pageSize + 3
        let many = Entry(folder: "many", children: (0..<count).map { Entry(file: "doc-\($0).pdf", bytes: 1) })
        query = FileSearchQuery(media: .document)
        let first = try FileSearchResults.find(in: many, url: base, query: query)
        query.page = 1
        let second = try FileSearchResults.find(in: many, url: base, query: query)
        precondition(first.count == count && first.matches.count == FileSearchResults.pageSize)
        precondition(second.count == count && second.matches.count == 3)
        precondition(Set(first.matches.map(\.id)).isDisjoint(with: second.matches.map(\.id)))
    }

    private static func reject<T>(_ operation: () throws -> T) {
        do { _ = try operation(); preconditionFailure("Accepted an unsafe path or stale file") }
        catch {}
    }

    private static func entry(_ file: URL) throws -> Entry {
        let stamp = try FileTrashStamp(file)
        return Entry(file: file.lastPathComponent, bytes: stamp.allocated,
                     modified: stamp.modified, diskIdentity: stamp.identity)
    }

    private static func trash() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MacDirStat-\(UUID().uuidString)", isDirectory: true)
        let home = root.appendingPathComponent("Home", isDirectory: true)
        let folder = home.appendingPathComponent("Movies", isDirectory: true)
            .appendingPathComponent("Archive", isDirectory: true)
        let target = root.appendingPathComponent("TestTrash", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let policy = FileTrashPolicy(mode: .map, home: home)
        func allows(_ path: String, _ mode: FileTrashMode = .map) -> Bool {
            FileTrashPolicy.allowedLocation(home.appendingPathComponent(path), mode: mode, home: home)
        }
        precondition(!FileTrashPolicy.allowedLocation(URL(fileURLWithPath: "/System/Library"), mode: .map))
        precondition(!allows("Library/Mobile Documents/iCloud/a") && !allows("Library/CloudStorage/x/y"))
        precondition(!allows(".ssh/id_rsa") && !allows("Documents") && !allows("Downloads/a.app/data"))
        precondition(!allows("Library/Caches/Other") && allows("Library/Caches/Other", .cleanup))
        precondition(!allows("Library/Caches/com.apple.TCC", .cleanup))
        precondition(allows("Downloads/Setup.dmg", .cleanup) && !allows("Downloads/doc.txt", .cleanup))
        precondition(!allows("Downloads/inner/Setup.dmg", .cleanup))
        let file = folder.appendingPathComponent("one.txt")
        let other = folder.appendingPathComponent("two.txt")
        try Data([1]).write(to: file)
        try Data([2]).write(to: other)
        let link = home.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: folder)
        reject { try FileTrashStamp(link) }
        reject { try FileTrashStamp(link.appendingPathComponent("one.txt")) }
        let hard = home.appendingPathComponent("linked.txt")
        try fm.linkItem(at: file, to: hard)
        reject { try FileTrashStamp(hard) }
        try fm.removeItem(at: hard)

        let one = try entry(file)
        let two = try entry(other)
        let stamp = try FileTrashStamp(folder)
        let partial = Entry(folder: "Archive", children: [one], modified: stamp.modified, diskIdentity: stamp.identity)
        let complete = Entry(folder: "Archive", children: [one, two], modified: stamp.modified, diskIdentity: stamp.identity)
        reject { try policy.inspect(file, expected: Entry(file: "one.txt", bytes: one.bytes)) }
        reject { try policy.inspect(folder, expected: partial) }
        reject { try policy.review([file, file], expected: [file.path: one]) }
        reject { try policy.review([folder, file], expected: [folder.path: complete, file.path: one]) }
        _ = try policy.inspect(folder, expected: complete)
        let items = try policy.review([file, other], expected: [file.path: one, other.path: two])
        let unchanged = await policy.move(items, validate: { _ in throw FileActionError.changed },
            validateItem: nil, progress: { _ in }, recycle: { _ in preconditionFailure("Validator bypassed") })
        precondition(unchanged.moved.isEmpty && unchanged.failure != nil)
        let keeper = await policy.move(items, validate: nil,
            validateItem: { _ in throw FileActionError.changed }, progress: { _ in },
            recycle: { _ in preconditionFailure("Missing keeper") })
        precondition(keeper.moved.isEmpty && keeper.failure != nil)
        let unverified = await policy.move(items, validate: nil, validateItem: nil,
            progress: { _ in }, recycle: { _ in target })
        precondition(unverified.moved.isEmpty && unverified.failure != nil)

        // Replace a descendant after confirmation, keeping the old inode alive.
        try fm.moveItem(at: other, to: home.appendingPathComponent("original.txt"))
        try Data([2]).write(to: other)
        reject { try policy.inspect(other, expected: two) }
        reject { try policy.inspect(folder, expected: complete) }
        let result = await policy.move(items, validate: nil, validateItem: nil, progress: { _ in },
            recycle: { url in
                let destination = target.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            })
        precondition(result.moved == [file] && result.failure != nil)
        precondition(fm.fileExists(atPath: other.path) && !fm.fileExists(atPath: file.path))

        let cache = home.appendingPathComponent("Library/Caches/Example", isDirectory: true)
        let nested = cache.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let cached = nested.appendingPathComponent("data")
        try Data([1]).write(to: cached)
        let cleaner = FileTrashPolicy(mode: .cleanup, home: home)
        let prepared = try cleaner.inspect(cache)
        try fm.moveItem(at: cached, to: root.appendingPathComponent("old"))
        try Data([2]).write(to: cached)
        let refused = await cleaner.move([prepared], validate: nil, validateItem: nil,
            progress: { _ in }, recycle: { _ in preconditionFailure("Replaced cache file ignored") })
        precondition(refused.moved.isEmpty && refused.failure != nil)
    }
}
