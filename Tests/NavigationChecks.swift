import Foundation
import AppKit

@main
struct NavigationChecks {
    @MainActor static func main() async throws {
        let suite = "MacDirStat.Tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DiskAccess(defaults: defaults)
        first.presentIfNeeded()
        precondition(first.presented)
        first.finish()
        let next = DiskAccess(defaults: defaults)
        next.presentIfNeeded()
        precondition(!next.presented)
        next.present()
        precondition(next.presented)
        print("PASS  first launch, skip, subsequent launch and manual access setup")

        let file = Entry(file: "Проект #1 50%.zip", bytes: 42)
        let child = Entry(folder: "Папка 1", children: [file])
        let parent = Entry(folder: "Папка 1", children: [child])
        let root = Entry(folder: "Test", children: [parent])
        let rootURL = URL(fileURLWithPath: "/Users/guest/Test", isDirectory: true)
        let rootLevel = Level(root, url: rootURL, title: "Test")
        let path = "/Users/guest/Test/Папка 1/Папка 1/Проект #1 50%.zip"
        let largeFile = Entry(file: path, bytes: 42)
        let largest = Level(entries: [largeFile], url: rootURL, title: "Крупные файлы", absolute: true)
        let trail = FileTrail(url: largest.path(largeFile), isFile: true)
        precondition(trail.url.path == path)
        precondition(trail.folders.map(\.path) == ["/", "/Users", "/Users/guest", "/Users/guest/Test",
            "/Users/guest/Test/Папка 1", "/Users/guest/Test/Папка 1/Папка 1"])
        let model = Model()
        model.stack = [rootLevel, largest]
        model.open(largeFile)
        model.navigate(to: trail.folders.last!, file: trail.url)
        precondition(model.selected === file && model.stack.count == 3 && model.level?.absolute == false)
        precondition(model.level?.path(file).path == path)
        model.navigate(to: trail.folders[4], file: trail.url)
        precondition(model.stack.count == 2 && model.selected == nil)
        model.navigate(to: rootURL, file: trail.url)
        precondition(model.stack.count == 1 && model.level?.id == rootLevel.id)
        precondition(FileTrail.levels(to: trail.folders[2], from: rootLevel) == nil)
        precondition(FileTrail.levels(to: URL(fileURLWithPath: "/Users/guest/TestMore"), from: rootLevel) == nil)
        let slash = URL(fileURLWithPath: "/", isDirectory: true)
        precondition(FileTrail(url: slash, isFile: false).folders.count == 1)
        precondition(FileTrail.inside(rootURL, root: slash))
        model.stack = [rootLevel,Level(entries: [parent],url: rootURL,title:"Остальные",absolute:false)]
        model.open(parent)
        model.navigate(to: trail.folders[4], file: nil)
        precondition(model.stack.count == 2 && model.level?.entries.first === child)
        print("PASS  root, repeated folders, Unicode, escaped characters, scope, largest and grouped paths")

        func warning(_ path: String) -> PathWarning? {
            PathWarning.at(URL(fileURLWithPath: path, isDirectory: false))
        }
        for path in ["/System", "/System/Library/CoreServices/Finder.app", "/private/etc/hosts",
                     "/bin/ls", "/usr/bin/swift", "/var/db", "/sbin"] {
            precondition(warning(path) == .system)
        }
        precondition(warning("/Users/guest/Library/Application Support/DB") == .support)
        precondition(warning("/Library") == .support)
        precondition(warning("/System/Volumes/Data/Library/Fonts") == .support)
        precondition(warning("/Applications/Sample.app/Contents") == .application)
        precondition(warning("/Users/guest/Library/Mobile Documents/doc.txt") == nil)
        precondition(warning("/Users/guest/Library/CloudStorage/Project") == nil)
        precondition(warning("/Users/guest/Documents/System/notes") == nil)
        precondition(warning("/Systematic") == nil && warning("/Users/guest/Library2") == nil)
        precondition(warning("/System/Volumes/Data/Users/guest/Documents") == nil)
        print("PASS  path-based system and app labels, data volume, cloud exceptions")

        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent("MacDirStat-Recent-\(UUID())", isDirectory: true)
        let a = sandbox.appendingPathComponent("A/Work", isDirectory: true)
        let b = sandbox.appendingPathComponent("B/Work", isDirectory: true)
        let inner = a.appendingPathComponent("Внутри", isDirectory: true)
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        try fm.createDirectory(at: b, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        try Data([1]).write(to: inner.appendingPathComponent("one.txt"))
        let history = Model()
        func finishScan() async throws {
            for _ in 0..<5000 {
                if history.progress == nil { return }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            fatalError("scan timeout")
        }
        history.openOrScan(a)
        try await finishScan()
        let firstResult = history.result!.root
        precondition(!history.homeVisible && history.recent.count == 1)
        history.open(firstResult.children!.first!)
        let item = history.level!.entries.first!
        history.open(item)
        history.home()
        precondition(history.homeVisible && history.source == nil && history.result == nil)
        try Data([2]).write(to: a.appendingPathComponent("new.txt"))
        history.openOrScan(a)
        precondition(history.progress == nil && history.result?.root === firstResult)
        precondition(history.stack.count == 2 && history.selected === item && history.level?.title == "Внутри")
        history.home()
        history.openOrScan(inner)
        precondition(history.progress == nil && history.level?.title == "Внутри")
        history.largest(true)
        history.open(history.level!.entries.first!)
        history.home()
        history.openOrScan(b)
        try await finishScan()
        precondition(history.recent.count == 2)
        history.home()
        history.resume(history.recent[1])
        precondition(history.level?.absolute == true && history.selected?.name.hasSuffix("one.txt") == true)
        precondition(history.result?.root === firstResult && history.progress == nil)
        history.scan(a)
        history.cancel()
        precondition(history.result?.root === firstResult)
        history.scan(a)
        try await finishScan()
        precondition(history.recent.count == 2 && history.result?.root.count == 2)
        precondition(history.result?.root !== firstResult)
        precondition(history.level?.absolute == true && history.selected?.name.hasSuffix("one.txt") == true)
        history.home()
        let renamed = sandbox.appendingPathComponent("Moved")
        try fm.moveItem(at: a, to: renamed)
        history.resume(history.recent[0])
        precondition(history.progress == nil && history.result?.root.count == 2)
        history.home()
        history.scan(a)
        try await finishScan()
        precondition(history.homeVisible && history.error != nil && history.recent.count == 2)
        history.forget(history.recent[0])
        precondition(history.recent.count == 1 && fm.fileExists(atPath: renamed.path))
        print("PASS  session history, restored selection and largest view, nested hit, same names, cancel, refresh, failed refresh, forget")
    }
}
