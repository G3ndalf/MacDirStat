import Foundation

@main
struct CleanupChecks {
    static func main() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Cleanup-\(UUID())", isDirectory:true)
        try fm.createDirectory(at:home, withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:home) }
        let now = Date()
        let payload = Data(repeating:0x5c, count:1_048_603)
        func file(_ path:String, _ data:Data = Data(repeating:12,count:16384), age:Int = 0) throws -> URL {
            let location = home.appendingPathComponent(path)
            try fm.createDirectory(at:location.deletingLastPathComponent(), withIntermediateDirectories:true)
            try data.write(to:location)
            if age > 0 {
                try fm.setAttributes([.modificationDate:now.addingTimeInterval(-Double(age)*86400)], ofItemAtPath:location.path)
            }
            return location
        }
        let original = try file("Copies/keep.mov", payload, age:5)
        let copy = try file("Copies/other/name.bin", payload)
        let root = original.deletingLastPathComponent()
        var unequal = payload
        unequal[unequal.count-1] = 4
        _ = try file("Copies/different.mov", unequal)
        _ = try file("Copies/Library/CloudStorage/Cloud.mov", payload)
        _ = try file("Copies/.hidden", payload)
        _ = try file("Copies/Example.app/Contents/asset", payload)
        let linked = try file("Copies/linked", payload)
        try fm.linkItem(at: linked, to:root.appendingPathComponent("linked-again"))
        try fm.createSymbolicLink(at:root.appendingPathComponent("symlink"),withDestinationURL:original)
        let scan = CleanupDuplicates(root:root, minimum:1)
        let result = try scan.scan()
        if result.groups.count != 1 {
            for path in [original, copy] {
                let stamp = CleanupStamp.at(path)
                print("Fixture", path.lastPathComponent, "canonical", CleanupStamp.canonical(path),
                      "local", CleanupStamp.local(path), "size", stamp?.size ?? -1)
            }
            if let a = CleanupStamp.at(original), let b = CleanupStamp.at(copy) {
                let first = CleanupItem(url: original, stamp: a, bytes: a.allocated, selectable: true)
                let second = CleanupItem(url: copy, stamp: b, bytes: b.allocated, selectable: true)
                do { print("Direct comparison", try CleanupDuplicates.equal(first, second)) }
                catch { print("Direct comparison failed", error) }
            }
        }
        precondition(result.groups.count == 1, "Expected one identical group, got \(result.groups.count), skipped \(result.skipped)")
        let group = result.groups[0]
        precondition(group.items.map(\.id) == [original.path,copy.path])
        precondition(result.keepers(for:[copy])[copy.path]?.id == original.path)
        precondition(group.potential == group.items[1].bytes)
        try result.validate([copy])
        try result.validate([original])
        do { try result.validate([original,copy]); fatalError("last original") } catch CleanupError.noOriginal {}
        do { try result.validate([linked]); fatalError("foreign path") } catch CleanupError.changed {}
        do { try result.validate([copy,copy]); fatalError("repeated path") } catch CleanupError.changed {}
        let largeOnly = try CleanupDuplicates(root:root,minimum:2_000_000).scan()
        precondition(largeOnly.groups.isEmpty)
        let third = try file("Copies/third.mov", payload)
        let batch = try scan.scan()
        let explicit = batch.keepers(for:[third], preferring:[batch.groups[0].id:copy.path])
        precondition(explicit[third.path]?.id == copy.path)
        let keepers = batch.keepers(for:[third,copy])
        try batch.validate([third,copy])
        try CleanupReport.checkKeeper(keepers[third.path])
        try fm.removeItem(at:third)
        try unequal.write(to:original,options:.atomic)
        do { try CleanupReport.checkKeeper(keepers[copy.path]); fatalError("keeper changed mid-batch") }
        catch CleanupError.noOriginal {}
        do { try result.validate([copy]); fatalError("replaced keeper") } catch CleanupError.changed {}
        _ = try file("Copies/changed", payload)
        let next = try scan.scan()
        try unequal.write(to:copy,options:.atomic)
        do { try next.validate([copy]); fatalError("replaced copy") } catch CleanupError.changed {}
        print("PASS  duplicates, last byte mismatch, streamed comparison, keeper required, stale files, hard links and cloud exclusion")

        _ = try file("Library/Caches/Example/art")
        _ = try file("Library/Caches/Google/Chrome/art")
        _ = try file("Library/Containers/ru.keepcoder.Telegram/Data/Library/Caches/art")
        _ = try file("Library/Logs/Example/history")
        _ = try file("Library/Application Support/net.example.editor/projects")
        _ = try file(".Trash/keep")
        let installer = try file("Downloads/test.DMG", age:31)
        let zip = try file("Downloads/archive.zip", age:95)
        let newFile = try file("Downloads/new.pkg")
        let doc = try file("Downloads/notes.txt", age:120)
        try fm.createSymbolicLink(at:home.appendingPathComponent("Library/Caches/link"), withDestinationURL:doc)
        let cleanup = try CleanupScanner(home:home,now:now,appRoots:[]).scan()
        let smart = Set(cleanup.groups.map(\.category))
        let wanted: Set<CleanupCategory> = [.cache,.telegram,.browsers,.logs,.leftovers,.trash,.installers,.downloads]
        precondition(smart == wanted, "Missing categories \(wanted.subtracting(smart)), extra \(smart.subtracting(wanted))")
        let paths = cleanup.groups.flatMap(\.items).map(\.id)
        precondition(!paths.contains(doc.path) && !paths.contains(newFile.path))
        precondition(!paths.contains(where: { $0.hasSuffix("/link") }))
        try cleanup.validate([installer,zip])
        for item in cleanup.groups.filter({ $0.category == .trash || $0.category == .leftovers }).flatMap(\.items) {
            do { try cleanup.validate([item.url]); fatalError("review-only data") } catch CleanupError.changed {}
        }

        _ = try file("Library/Developer/Xcode/DerivedData/Test/obj")
        _ = try file("Library/Developer/CoreSimulator/Devices/Test/state")
        _ = try file("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        _ = try file("Library/Caches/Homebrew/cache")
        _ = try file(".cache/pip/files")
        _ = try file(".npm/_cacache/data")
        _ = try file("Code/web/package.json")
        _ = try file("Code/web/node_modules/sample/index.js")
        _ = try file("Code/ml/.venv/pyvenv.cfg")
        _ = try file("Code/other/venv/precious")
        _ = try file("Code/other/node_modules/precious")
        let dev = try CleanupScanner(home:home,projectRoot:home.appendingPathComponent("Code"),appRoots:[]).scan()
        precondition(Set(dev.groups.map(\.category)) == [.derived,.simulators,.docker,.modules,.npm,.pip,.brew,.virtualenv])
        let devItems = dev.groups.flatMap(\.items)
        precondition(devItems.count == 8 && devItems.filter(\.selectable).count == 6)
        precondition(devItems.allSatisfy { !$0.id.contains("/other/") })
        precondition(fm.fileExists(atPath:installer.path) && fm.fileExists(atPath:doc.path))
        print("PASS  cleanup age filters, Telegram and browser caches, leftover review, project markers, Docker and simulators protected")

        let modules = home.appendingPathComponent("Code/web/node_modules", isDirectory:true)
        let bin = modules.appendingPathComponent(".bin", isDirectory:true)
        try fm.createDirectory(at:bin, withIntermediateDirectories:false)
        let outside = try file("External/.ssh/id")
        try fm.createSymbolicLink(at:bin.appendingPathComponent("tool"), withDestinationURL:outside.deletingLastPathComponent())
        let cleaner = FileTrashPolicy(mode:.cleanup, home:home)
        let inspected = try cleaner.inspect(modules)
        precondition(inspected.contents?.count == 4) // sample, index.js, .bin and the link itself
        let code = home.appendingPathComponent("Code", isDirectory:true)
        let scanner = CleanupScanner(home:home, projectRoot:code, appRoots:[])
        let safe = try scanner.scan()
        precondition(safe.groups.flatMap(\.items).first { $0.id == modules.path }?.selectable == true)
        for name in ["Saved.photoslibrary", ".git", ".ssh", "Library/Mobile Documents", "Library/CloudStorage"] {
            let protected = try file("Code/web/node_modules/sample/" + name + "/data")
            let report = try scanner.scan()
            precondition(report.groups.flatMap(\.items).first { $0.id == modules.path }?.selectable == false)
            do { _ = try cleaner.inspect(modules); fatalError("accepted protected descendant") }
            catch FileActionError.protected {}
            try fm.removeItem(at:protected.deletingLastPathComponent())
        }
        precondition(fm.fileExists(atPath:outside.path))
        print("PASS  protected descendants block cleanup at scan and review, .bin links are never followed")
    }
}
