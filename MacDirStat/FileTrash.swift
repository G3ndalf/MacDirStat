import Foundation
import Darwin

enum FileTrashMode: Sendable { case map, duplicates, cleanup }

enum FileActionError: LocalizedError, Sendable, Equatable {
    case protected, changed, cloud, conflict, unavailable, legacy, incomplete
    var errorDescription: String? {
        switch self {
        case .protected: return L("Защищённое расположение, ссылка или чужой файл.", "Protected location, link, or file owned by another user.")
        case .changed: return L("Объект изменился или исчез. Обнови сканирование.", "Item changed or disappeared. Refresh the scan.")
        case .cloud: return L("Синхронизация может удалить файл на других устройствах. Управляй облачными файлами в Finder.", "Sync can remove files on other devices. Manage cloud items in Finder.")
        case .conflict: return L("В списке есть папка и её содержимое. Оставь только одну позицию.", "A folder and its contents are both selected. Keep only one.")
        case .unavailable: return L("Для просмотра нужен доступный локальный файл.", "Preview requires an available local file.")
        case .legacy: return L("У этой карты нет идентификаторов файлов. Сначала обнови карту.", "This snapshot has no file identities. Refresh the scan first.")
        case .incomplete: return L("Не удалось подтвердить перемещение. Проверь в Finder.", "Move could not be verified. Check in Finder.")
        }
    }
}

struct FileTrashStamp: Equatable, Sendable {
    let identity: DiskIdentity
    let modified: Date
    let changeSeconds: Int
    let changeNanos: Int
    let directory: Bool
    let allocated: Int64
    let size: Int64

    init(_ url: URL, ownerOnly: Bool = true) throws {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0 else { throw FileActionError.changed }
        guard info.st_flags & 0x40000000 == 0 else { throw FileActionError.cloud } // SF_DATALESS
        let kind = info.st_mode & S_IFMT
        guard (kind == S_IFDIR || kind == S_IFREG),
              (!ownerOnly || (info.st_uid == geteuid() && (kind == S_IFDIR || info.st_nlink == 1))),
              url.standardizedFileURL.resolvingSymlinksInPath().path == url.path else { throw FileActionError.protected }
        directory = kind == S_IFDIR
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        identity = DiskIdentity(device: info.st_dev, inode: info.st_ino)
        changeSeconds = Int(info.st_ctimespec.tv_sec)
        changeNanos = Int(info.st_ctimespec.tv_nsec)
        allocated = max(0, info.st_blocks * 512)
        size = info.st_size
    }

    func compare(_ entry: Entry) throws {
        guard let old = entry.diskIdentity, let date = entry.modified else { throw FileActionError.legacy }
        guard identity == old, (entry.children != nil) == directory,
              abs(date.timeIntervalSince(modified)) < 0.000001,
              directory || entry.bytes == allocated else { throw FileActionError.changed }
    }
}

struct FileTrashItem: Identifiable, Sendable {
    let url: URL
    let stamp: FileTrashStamp
    let bytes: Int64
    let expected: Entry?
    let contents: Set<TrashDescendant>?
    var id: String { url.path }
}

// Compact metadata for generated trees such as node_modules. Even when the
// root's date and total bytes stay unchanged, replacing a nested file matters.
struct TrashDescendant: Hashable, Sendable {
    let inode: ino_t
    let changed: Int
    let nanos: Int
}

struct FileTrashPolicy: Sendable {
    typealias Validator = @Sendable ([URL]) async throws -> Void
    typealias ItemValidator = @Sendable (URL) async throws -> Void

    let mode: FileTrashMode
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    private static let protectedRoots: Set<String> = [
        "library", "applications", "system", "users", "private", "bin", "sbin", "usr",
        "etc", "opt", "var", "cores", "dev", "volumes", "backups.backupdb"
    ]
    private static let protectedHomes: Set<String> = [
        "desktop", "documents", "downloads", "music", "movies", "pictures", "public", "sites"
    ]
    private static let bundles: Set<String> = [
        "app", "bundle", "framework", "appex", "kext", "plugin", "photoslibrary",
        "photolibrary", "sparsebundle", "backupbundle", "xpc", "systemextension"
    ]
    private static let protectedNames: Set<String> = [
        ".trash", ".trashes", ".spotlight-v100", ".fseventsd", ".git", ".ssh", ".gnupg", ".aws"
    ]

    private static func protectedComponent(_ name: String) -> Bool {
        protectedNames.contains(name.lowercased()) || bundles.contains((name as NSString).pathExtension.lowercased())
    }

    // Both enumerators visit ancestors before their children. Inspect names,
    // never link destinations, so a node_modules/.bin link stays a link.
    static func protectedCleanupMember(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if protectedComponent(name) { return true }
        switch name.lowercased() {
        case "cloudstorage", "mobile documents": return cloudPath(url)
        default: return false
        }
    }

    static func cloudPath(_ url: URL) -> Bool {
        let path = "/" + url.path.lowercased() + "/"
        return path.contains("/library/mobile documents/") || path.contains("/library/cloudstorage/")
    }

    static func allowedLocation(_ url: URL, mode: FileTrashMode, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard url.isFileURL, !cloudPath(url), !url.pathComponents.contains(".."),
              !url.pathComponents.contains("."), url.path.hasPrefix("/") else { return false }
        let parts = url.pathComponents
        let local = parts.starts(with: home.pathComponents)
        guard local || (parts.starts(with: ["/", "Volumes"]) && parts.count > 3) else { return false }
        let rest = Array(parts.dropFirst(local ? home.pathComponents.count : 3))
        guard let first = rest.first, let last = rest.last else { return false }
        let lower = first.lowercased()
        guard !rest.contains(where: protectedComponent) else { return false }

        if mode == .cleanup {
            if local {
                let key = rest.joined(separator: "/")
                if [".npm/_cacache", ".cache/pip", ".cache/Homebrew", "Library/Caches/Google/Chrome",
                    "Library/Caches/BraveSoftware/Brave-Browser"].contains(key) { return true }
                if rest.count == 3 && first == "Library" && ["Caches", "Logs"].contains(rest[1]) {
                    if rest[1] == "Logs" && last == "DiagnosticReports" { return false }
                    return !last.hasPrefix(".") && (!last.lowercased().hasPrefix("com.apple.") ||
                        (rest[1] == "Caches" && last == "com.apple.Safari"))
                }
                if rest.count == 5 && rest.starts(with: ["Library","Developer","Xcode","DerivedData"]) { return !last.hasPrefix(".") }
                if rest.count == 7 && rest.starts(with: ["Library","Containers"]) &&
                    ["org.telegram.desktop", "ru.keepcoder.Telegram"].contains(rest[2]) &&
                    Array(rest[3...5]) == ["Data","Library","Caches"] { return !last.hasPrefix(".") }
                if rest.count == 2 && first == "Downloads" {
                    return !last.hasPrefix(".") && ["dmg","pkg","zip","rar","7z","tar","gz","iso","xip"].contains(url.pathExtension.lowercased())
                }
            }
            guard [".venv", "venv", "node_modules"].contains(last) else { return false }
        }
        guard !protectedRoots.contains(lower), !lower.hasPrefix("."),
              !local || rest.count > 1 || !protectedHomes.contains(lower) else { return false }
        return true
    }

    static func cleanupContents(_ url: URL, volume: dev_t) throws -> (Int64, Set<TrashDescendant>) {
        var failed = false
        guard let tree = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                    options: [], errorHandler: { _, _ in failed = true; return false }) else {
            throw FileActionError.protected
        }
        var bytes: Int64 = 0
        var members = Set<TrashDescendant>()
        for case let member as URL in tree {
            try Task.checkCancellation()
            var info = stat()
            guard !Self.protectedCleanupMember(member), lstat(member.path, &info) == 0,
                  info.st_dev == volume, info.st_uid == geteuid()
            else { throw FileActionError.protected }
            guard info.st_flags & 0x40000000 == 0 else { throw FileActionError.cloud }
            // DirectoryEnumerator reports links without following them.
            if info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 { bytes += max(0, info.st_blocks * 512) }
            members.insert(TrashDescendant(inode: info.st_ino, changed: Int(info.st_ctimespec.tv_sec),
                                          nanos: Int(info.st_ctimespec.tv_nsec)))
        }
        if failed { throw FileActionError.protected }
        return (bytes, members)
    }

    private func verifyLocation(_ url: URL, stamp: FileTrashStamp) throws {
        if Self.cloudPath(url) { throw FileActionError.cloud }
        guard Self.allowedLocation(url, mode: mode, home: home) else { throw FileActionError.protected }
        let metadata = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey, .volumeURLKey])
        if metadata.isUbiquitousItem == true { throw FileActionError.cloud }
        guard metadata.volumeIsLocal == true else { throw FileActionError.protected }
        if url.pathComponents.starts(with: ["/", "Volumes"]) {
            let mount = "/" + url.pathComponents.dropFirst().prefix(2).joined(separator: "/")
            guard metadata.volume?.path == mount else { throw FileActionError.protected }
        }
        if mode == .duplicates && stamp.directory { throw FileActionError.protected }
        if mode == .cleanup {
            let relative = url.pathComponents.dropFirst(home.pathComponents.count)
            if relative.first == "Downloads" && relative.count == 2 && stamp.directory { throw FileActionError.protected }
            if ["node_modules", ".venv", "venv"].contains(url.lastPathComponent) {
                let marker = url.lastPathComponent == "node_modules"
                    ? url.deletingLastPathComponent().appendingPathComponent("package.json")
                    : url.appendingPathComponent("pyvenv.cfg")
                guard stamp.directory, try !FileTrashStamp(marker).directory else { throw FileActionError.protected }
            }
        }
    }

    // Ensure an old snapshot cannot move a newly populated folder. Check every
    // descendant, including hidden files, and reject skipped or unrecorded items.
    private func verifyTree(_ url: URL, expected: Entry, volume: dev_t) throws {
        try Task.checkCancellation()
        guard Self.allowedLocation(url, mode: .map, home: home) else { throw FileActionError.protected }
        let stamp = try FileTrashStamp(url)
        try stamp.compare(expected)
        guard stamp.identity.device == volume else { throw FileActionError.protected }
        if try url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem == true { throw FileActionError.cloud }
        guard let children = expected.children else { return }
        let contents = try FileManager.default.contentsOfDirectory(atPath: url.path)
        guard contents.count == children.count, Set(contents) == Set(children.map(\.name)) else { throw FileActionError.changed }
        for item in children {
            try verifyTree(url.appendingPathComponent(item.name, isDirectory: item.children != nil), expected: item, volume: volume)
        }
    }

    func inspect(_ url: URL, expected: Entry? = nil) throws -> FileTrashItem {
        try Task.checkCancellation()
        if Self.cloudPath(url) { throw FileActionError.cloud }
        let stamp = try FileTrashStamp(url)
        try verifyLocation(url, stamp: stamp)
        let bytes: Int64
        var contents: Set<TrashDescendant>?
        if mode == .map {
            guard let expected else { throw FileActionError.legacy }
            try verifyTree(url, expected: expected, volume: stamp.identity.device)
            bytes = expected.bytes
        } else if stamp.directory {
            let summary = try Self.cleanupContents(url, volume: stamp.identity.device)
            bytes = summary.0
            contents = summary.1
        } else { bytes = stamp.allocated }
        return FileTrashItem(url: url, stamp: stamp, bytes: bytes, expected: expected, contents: contents)
    }

    func review(_ urls: [URL], expected: [String: Entry]) throws -> [FileTrashItem] {
        let unique = Set(urls.map(\.path))
        guard !urls.isEmpty, urls.count == unique.count else { throw FileActionError.conflict }
        return try urls.map { url in
            var ancestor = url.deletingLastPathComponent()
            while ancestor.pathComponents.count > 1 {
                if unique.contains(ancestor.path) { throw FileActionError.conflict }
                ancestor.deleteLastPathComponent()
            }
            do { return try inspect(url, expected: expected[url.path]) }
            catch { throw CatalogFailure(url.path + "\n" + error.localizedDescription) }
        }
    }

    func move(_ items: [FileTrashItem], validate: Validator?, validateItem: ItemValidator?,
              progress: @Sendable (Int) async -> Void,
              recycle: @Sendable (URL) async throws -> URL = { try await SystemTrash.recycle($0) }) async -> FileTrashOutcome {
        var moved: [URL] = []
        var current: URL?
        do {
            try Task.checkCancellation()
            try await validate?(items.map(\.url))
            for item in items {
                current = item.url
                try Task.checkCancellation()
                let live = try inspect(item.url, expected: item.expected)
                guard live.stamp == item.stamp, live.bytes == item.bytes, live.contents == item.contents
                else { throw FileActionError.changed }
                try await validateItem?(item.url)
                try Task.checkCancellation()
                guard try FileTrashStamp(item.url) == item.stamp else { throw FileActionError.changed }
                let destination = try await recycle(item.url)
                var st = stat()
                guard destination.isFileURL, destination.path != item.id,
                      lstat(item.id, &st) == -1, errno == ENOENT else { throw FileActionError.incomplete }
                moved.append(item.url)
                await progress(moved.count)
            }
            return FileTrashOutcome(moved: moved, failure: nil)
        } catch {
            let message = error is CancellationError ? L("Остановлено.", "Stopped.") : error.localizedDescription
            return FileTrashOutcome(moved: moved, failure: (current.map { $0.path + "\n" } ?? "") + message)
        }
    }
}

struct FileTrashOutcome: Sendable {
    let moved: [URL]
    let failure: String?
}
