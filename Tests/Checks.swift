import CoreGraphics
import Foundation
import Darwin

@main
struct Checks {
    static func main() async throws {
        var report = ScanIssues()
        let home = "/Users/Test"
        for n in 0..<72 {
            report.record("/System/Library/Templates/Data/private/var/db/\(n)", code: EACCES, home: home)
        }
        report.record("/Library/Application Support/com.apple.TCC", code: EPERM, home: home)
        report.record("/usr/sbin/authserver", code: EACCES, home: home)
        precondition(report.onlySystem && report.areas[.system]?.count == 2)
        precondition(report.areas[.templates]?.count == 72 && report.areas[.templates]?.examples.count == 50)
        report.record(home + "/Documents/Отчёты", code: EPERM, home: home)
        report.record("/System/Volumes/Data" + home + "/Library/Mail", code: EPERM, home: home)
        report.record("/Users/Test2/Library/Mail", code: EACCES, home: home)
        report.record("/System/Library/Templates/missing", code: ENOENT, home: home)
        precondition(!report.onlySystem && report.total == 78 && report.denied == 74 && report.restricted == 3)
        precondition(report.areas[.home]?.count == 2 && report.areas[.other]?.count == 1)
        precondition(report.areas[.failures]?.count == 1 && report.samples.first!.contains("Отчёты"))
        print("PASS  user denials remain visible after 72 system skips, separate EPERM/EACCES, path boundaries, non-access failures")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("MacDirStat-\(UUID())")
        let folder = root.appendingPathComponent("Видео")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let empty = try DiskScanner().scan(root)
        precondition(empty.root.bytes == 0 && empty.root.count == 0)
        let movie = folder.appendingPathComponent("Тест.mov")
        try Data(repeating: 4, count: 133_510).write(to: movie)
        try fm.linkItem(at: movie, to: folder.appendingPathComponent("copy"))
        try fm.createSymbolicLink(at: folder.appendingPathComponent("cycle"), withDestinationURL: root)
        try Data().write(to: root.appendingPathComponent("empty"))
        let hidden = root.appendingPathComponent(".hidden")
        try Data(repeating: 5, count: 48).write(to: hidden)
        let result = try DiskScanner().scan(root)
        var a = stat(), b = stat()
        precondition(lstat(movie.path, &a) == 0 && lstat(hidden.path, &b) == 0)
        precondition(result.root.count == 3 && result.progress.files == 3)
        precondition(result.root.bytes == (a.st_blocks + b.st_blocks) * 512)
        precondition(result.root.bytes == result.progress.bytes && result.progress.skipped == 0)
        precondition(result.root.children?.first?.name == "Видео")
        precondition(result.largest.count == 2)
        print("PASS  folders, empty, hidden, Unicode, hard links, symlink cycle, allocated bytes")
        do {
            _ = try DiskScanner().scan(movie)
            fatalError("File accepted as folder")
        } catch is ScanError {}
        for i in 0..<260 {
            try Data(repeating: 3, count: 1024 + i).write(to: folder.appendingPathComponent("test\(i)"))
        }
        let output = try DiskScanner().scan(root)
        precondition(output.largest.count == 100)
        precondition(output.largest.first!.bytes == a.st_blocks * 512)
        precondition(output.root.count == 263)
        let library = root.appendingPathComponent("User/Library")
        let icloud = library.appendingPathComponent("Mobile Documents")
        let other = library.appendingPathComponent("CloudStorage")
        try fm.createDirectory(at: icloud, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 300_000).write(to: icloud.appendingPathComponent("big.bin"))
        try Data(repeating: 2, count: 30_000).write(to: other.appendingPathComponent("small.bin"))
        try fm.linkItem(at: movie, to: icloud.appendingPathComponent("copy"))
        let complete = try DiskScanner(preview: { local in
            precondition(local.pending.count == 2)
            precondition(local.root.count == output.root.count && local.root.bytes == output.root.bytes)
            precondition(local.largest.first?.bytes == output.largest.first?.bytes)
        }).scan(root)
        precondition(complete.root.count == 265 && complete.root.count == complete.progress.files)
        precondition(complete.root.bytes == complete.progress.bytes && complete.pending.isEmpty)
        precondition(complete.largest.first!.name.hasSuffix("/big.bin"))
        let nested = complete.root.children?.first { $0.name == "User" }?.children?.first
        precondition(nested?.name == "Library" && nested?.children?.count == 2)
        let direct = try DiskScanner(preview: { _ in fatalError("Direct cloud scan deferred") }).scan(icloud)
        precondition(direct.root.count == 2 && direct.progress.inCloud)
        let directLibrary = try DiskScanner().scan(library)
        precondition(directLibrary.root.count == 3 && directLibrary.root.children?.count == 2)
        let task = Task.detached {
            try DiskScanner(preview: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }).scan(root)
        }
        do { _ = try await task.value; fatalError("Did not cancel") } catch is CancellationError {}
        print("PASS  invalid input, 100 largest, local preview, cloud merge, direct scans, cancellation")
        for i in 0..<1200 {
            try Data().write(to: folder.appendingPathComponent("zero-\(i)"))
        }
        let bulk = try DiskScanner().scan(root)
        let legacy = try DiskScanner(useBulk: false).scan(root)
        precondition(bulk.root.count == 1465 && bulk.root.count == legacy.root.count)
        precondition(bulk.root.bytes == legacy.root.bytes && bulk.progress.skipped == 0)
        precondition(bulk.largest.map(\.bytes) == legacy.largest.map(\.bytes))
        print("PASS  multiple metadata batches match individual stat calls")
        let area = CGRect(x: 0, y: 0, width: 900, height: 630)
        for sizes: [Int64] in [[], [0], [1], [6, 3, 1, 0], Array(repeating: 2, count: 72), [1000000, 1, 1]] {
            let tiles = Treemap.layout(sizes, in: area)
            precondition(tiles.count == sizes.filter { $0 > 0 }.count)
            for tile in tiles {
                let fraction = Double(sizes[tile.id]) / Double(sizes.reduce(0, +))
                let actual = tile.frame.width * tile.frame.height / (area.width * area.height)
                precondition(abs(fraction - actual) < 0.000001)
                for other in tiles where tile.id < other.id {
                    let overlap = tile.frame.intersection(other.frame)
                    precondition(overlap.width * overlap.height < 0.000001)
                }
            }
        }
        print("PASS  area proportions, no overlap, empty map, tiny tiles")
    }
}
