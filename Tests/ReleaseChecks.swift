import Foundation
import AppKit

@main
struct ReleaseChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("MacDirStatTests-\(UUID())",isDirectory:true)
        func folder(_ path: String) throws -> URL {
            let url = temp.appendingPathComponent(path,isDirectory:true)
            try fm.createDirectory(at: url, withIntermediateDirectories:true)
            return url
        }
        let root = try folder("Source")
        defer { try? fm.removeItem(at: temp) }
        let archive = ScanArchive(directory: try folder("Maps"))
        let inside = try folder("Source/Мои файлы #1")
        try Data(repeating: 3,count: 5200).write(to: inside.appendingPathComponent("test.txt"))
        try Data().write(to: root.appendingPathComponent("empty"))
        _ = try folder("Source/empty folder")
        func wait(_ model: Model) async throws {
            for _ in 0..<9000 {
                if model.progress == nil && !model.loadingMap { return }
                try await Task.sleep(nanoseconds:1_000_000)
            }
            fatalError("Timed out")
        }
        let blocked = root.appendingPathComponent("blocked",isDirectory:true)
        try fm.createDirectory(at: blocked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o000])
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path) }
        let model = Model(archive: archive)
        model.scan(root)
        try await wait(model)
        model.flush()
        let before = model.result!
        if getuid() != 0 {
            precondition(before.progress.skipped == 1 && before.issues?.denied == 1)
            precondition(before.issues?.samples.first?.contains("blocked") == true)
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        try fm.removeItem(at: blocked)
        let second = Model(archive: archive)
        precondition(second.maps.count == 1 && second.recent.isEmpty)
        let renamed = temp.appendingPathComponent("Archived")
        try fm.moveItem(at: root,to:renamed)
        second.openMap(second.maps[0])
        try await wait(second)
        precondition(second.result?.root.count == 2)
        precondition(second.result?.root.bytes == before.root.bytes && second.result?.largest.first?.name == before.largest.first?.name)
        precondition(second.result?.root.children?.first?.children?.first?.name == "test.txt")
        precondition(second.result?.root.children?.count == (getuid() == 0 ? 4 : 3))
        precondition(second.result?.issues?.denied == before.issues?.denied)
        precondition(second.result?.issues?.samples == before.issues?.samples)
        second.home()
        try fm.moveItem(at: renamed,to:root)
        try Data([1]).write(to: root.appendingPathComponent("new"))
        second.scan(root)
        try await wait(second)
        second.flush()
        let third = Model(archive: archive)
        precondition(third.maps.count == 1 && third.maps[0].count == 3)
        third.openOrScan(inside)
        try await wait(third)
        precondition(third.level?.title == "Мои файлы #1" && third.level?.count == 1)
        let maps = temp.appendingPathComponent("Maps")
        let file = try fm.contentsOfDirectory(at: maps,includingPropertiesForKeys:nil).first!
        let payload = try Data(contentsOf: file)
        // Simulate the original 1.4 header, which stored only the first 50 strings.
        let n = Int(payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian })
        var oldHeader = try JSONSerialization.jsonObject(with: payload.subdata(in: 12..<(12+n))) as! [String:Any]
        oldHeader.removeValue(forKey: "breakdown")
        oldHeader["issues"] = ["/usr/sbin/authserver — Permission denied"]
        oldHeader["skipped"] = 101
        let header = try JSONSerialization.data(withJSONObject: oldHeader)
        var oldMap = Data(payload.prefix(8))
        withUnsafeBytes(of: UInt32(header.count).littleEndian) { oldMap.append(contentsOf: $0) }
        oldMap.append(header)
        oldMap.append(payload.dropFirst(12+n))
        try oldMap.write(to:file, options:.atomic)
        let old = Model(archive: archive)
        old.openMap(old.maps[0])
        try await wait(old)
        precondition(old.result?.issues == nil && old.result?.progress.skipped == 101)
        precondition(old.result?.legacyIssues.count == 1 && old.result?.root.count == 3)
        print("PASS  denied folder, archived diagnostics, legacy 1.4 partial report")
        try payload.dropLast(5).write(to:file, options:.atomic)
        let broken = Model(archive: archive)
        broken.openMap(broken.maps[0])
        try await wait(broken)
        precondition(broken.result == nil && broken.error != nil)
        broken.forgetMap(broken.maps[0])
        broken.flush()
        precondition(archive.index().isEmpty && fm.fileExists(atPath:root.path))
        print("PASS  restart without source, Unicode, empty files, largest, nested load, refresh replaces, corrupt data, forget")

        let apps = try folder("Applications")
        let lib = try folder("Library")
        let catalog = AppCatalog(roots:[apps],library:lib)
        func fixture(_ path: String, _ id: String) throws -> URL {
            let contents = try folder("Applications/" + path + ".app/Contents")
            let meta = ["CFBundleIdentifier":id,"CFBundlePackageType":"APPL","CFBundleShortVersionString":"1.0"]
            try PropertyListSerialization.data(fromPropertyList:meta,format:.xml,options:0)
                .write(to:contents.appendingPathComponent("Info.plist"))
            return contents.deletingLastPathComponent()
        }
        let id = "org.example.Scratch"
        let app = try fixture("Example/Scratch",id)
        _ = try fixture("Apple","com.apple.Sample")
        _ = try fixture("Self","local.macdirstat.MacDirStat")
        _ = try fixture("Example/Scratch.app/Contents/Helpers/Extra","org.example.helper")
        _ = try fixture("Same","org.example.Duplicate")
        _ = try fixture("Same Copy","org.example.Duplicate")
        _ = try fixture("Bad","../Documents")
        _ = try folder("Library/Caches/" + id)
        _ = try folder("Library/Caches/org.example.Duplicate")
        _ = try folder("Library/Caches/" + id + ".different")
        _ = try folder("Library/Group Containers/" + id)
        _ = try folder("Library/Application Support/Scratch")
        _ = try folder("Library/Containers/" + id + "/Data/Documents")
        let logs = try folder("Library/Logs")
        try fm.createSymbolicLink(at:logs.appendingPathComponent(id),withDestinationURL:root)
        let pref = try folder("Library/Preferences").appendingPathComponent(id + ".plist")
        try Data([3]).write(to:pref)
        _ = try folder("Applications/Example/Uninstall Scratch.app")
        let found = try catalog.scan { _,_ in }
        precondition(found.count == 6)
        precondition(found.filter(\.protected).count == 2)
        let sample = found.first { $0.id == app.path }!
        let plan = try catalog.plan(sample)
        precondition(plan.items.count == 3 && plan.items.filter(\.suggested).count == 1)
        precondition(plan.uninstaller != nil && plan.reviewOnly.count == 2)
        for value in found where value.protected {
            do { _ = try catalog.plan(value); fatalError("protected app") } catch is CatalogFailure {}
        }
        for value in found where value.name == "Same" || value.name == "Bad" {
            let result = try catalog.plan(value)
            precondition(result.items.isEmpty)
        }
        let ids = Set(plan.items.map(\.id))
        let fakeTrash = try folder("TestTrash")
        let chosen = Set(plan.items.filter(\.suggested).map(\.id))
        func fakeRecycle(_ url: URL) throws -> URL {
            let destination = fakeTrash.appendingPathComponent(url.lastPathComponent)
            try fm.moveItem(at: url, to: destination)
            return destination
        }
        do {
            _ = try await catalog.remove(plan, selected:ids, running:{ true },
                recycle: { _ in fatalError("running application") })
            fatalError("running app")
        } catch RemovalIssue.running {}
        do {
            _ = try await catalog.remove(plan, selected:[root.path], running:{ false },
                recycle: { _ in fatalError("non-whitelisted item") })
            fatalError("unexpected path")
        } catch is CatalogFailure {}
        do {
            _ = try await catalog.remove(plan, selected:ids, running:{ false },
                recycle: { _ in fakeTrash.appendingPathComponent("Scratch.app") },
                moveData: { _ in fatalError("package still present") })
            fatalError("missing receipt verification")
        } catch RemovalIssue.unverified {}
        precondition(RemovalIssue.describe(CocoaError(.userCancelled)) == .cancelled)
        let denied = NSError(domain:NSCocoaErrorDomain,code:512,userInfo:[NSUnderlyingErrorKey:POSIXError(.EPERM)])
        guard case .denied = RemovalIssue.describe(denied) else { fatalError("permission") }
        print("PASS  running app, untrusted selection, invalid Trash receipt, cancellation, nested permission error")

        // Hold the reply while the user collapses the sheet and tries to click again.
        var attempts = 0
        var reply: CheckedContinuation<URL,Error>?
        let controller = ApplicationsModel(catalog: catalog) { url in
            precondition(url.path == app.path)
            attempts += 1
            return try await withCheckedThrowingContinuation { reply = $0 }
        }
        controller.list = [sample]
        controller.review(sample)
        func until(_ condition: () -> Bool) async throws {
            for _ in 0..<1200 {
                if condition() { return }
                try await Task.sleep(nanoseconds:10_000_000)
            }
            fatalError("timeout in removal controller")
        }
        try await until { controller.plan != nil }
        precondition(controller.checked == chosen)
        controller.trash()
        try await until { reply != nil }
        precondition(controller.stage == .package)
        controller.dismissReview()
        controller.trash()
        controller.scan()
        precondition(controller.minimized && controller.removing && attempts == 1 && controller.status == nil)
        try await until { controller.slow }
        reply?.resume(throwing: CocoaError(.userCancelled))
        reply = nil
        try await until { !controller.removing }
        precondition(!controller.slow && controller.problem == .cancelled && !controller.minimized)
        precondition(controller.checked == chosen && controller.plan != nil && controller.list.count == 1)
        controller.trash()
        try await until { reply != nil }
        reply?.resume(throwing: denied)
        reply = nil
        try await until { !controller.removing }
        guard case .denied = controller.problem else { fatalError("retry with denied permission") }
        precondition(attempts == 2 && controller.checked == chosen)
        precondition(fm.fileExists(atPath: app.path) && fm.fileExists(atPath: chosen.first!))
        print("PASS  delayed reply, slow indicator, minimize, duplicate submission blocked, cancel, retry and keep selection")

        let partial = try fixture("Partial", "org.example.Partial")
        let partialCache = try folder("Library/Caches/org.example.Partial")
        let partialApp = try catalog.scan { _,_ in }.first { $0.id == partial.path }!
        let partialPlan = try catalog.plan(partialApp)
        let failed = try await catalog.remove(partialPlan, selected:[partialCache.path], running:{ false },
            recycle:fakeRecycle, moveData: { _ in throw CocoaError(.fileWriteNoPermission) })
        precondition(failed.count == 1 && failed.first!.contains(partialCache.path) && fm.fileExists(atPath:partialCache.path))

        var steps: [RemovalStage] = []
        let leftovers = try await catalog.remove(plan, selected:chosen, running:{ false },
            progress: { steps.append($0) }, recycle:fakeRecycle, moveData: { _ = try fakeRecycle($0) })
        precondition(steps == [.package,.data("Кеш")])
        precondition(leftovers.isEmpty && !fm.fileExists(atPath:app.path))
        precondition(fm.fileExists(atPath:pref.path) && fm.fileExists(atPath:root.path))
        precondition(fm.fileExists(atPath:fakeTrash.appendingPathComponent("Scratch.app/Contents/Info.plist").path))
        precondition(fm.fileExists(atPath:fakeTrash.appendingPathComponent(id).path))
        precondition(fm.fileExists(atPath:lib.appendingPathComponent("Containers/" + id + "/Data/Documents").path))
        print("PASS  nested apps, protection, uninstaller, shared IDs, unsafe ID, symlink, partial failure, whole package and opt-in data moved to test folder")
    }
}
