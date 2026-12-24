import Foundation
import Darwin
import AppKit

struct FileStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let directory: Bool
    let owner: uid_t

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0,
              (info.st_mode & S_IFMT == S_IFDIR || info.st_mode & S_IFMT == S_IFREG),
              url.standardizedFileURL.resolvingSymlinksInPath().path == url.path else { return nil }
        device = info.st_dev
        inode = info.st_ino
        directory = info.st_mode & S_IFMT == S_IFDIR
        owner = info.st_uid
    }
}

struct InstalledApp: Identifiable, Sendable {
    let url: URL
    let stamp: FileStamp
    let identifier: String
    let version: String
    let bytes: Int64
    let protected: Bool
    var name: String { url.deletingPathExtension().lastPathComponent }
    var id: String { url.path }
}

struct Companion: Identifiable, Sendable {
    let url: URL
    let stamp: FileTrashStamp
    let name: String
    let bytes: Int64
    let suggested: Bool
    private let members: Set<TrashDescendant>
    var id: String { url.path }

    // An app bundle may be admin-owned. Only companion files must be owned
    // by the current user, local and unchanged since the review.
    init(url: URL, name: String, suggested: Bool) throws {
        self.url = url
        self.name = name
        self.suggested = suggested
        let root = try FileTrashStamp(url)
        let metadata = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey, .isVolumeKey])
        guard !FileTrashPolicy.cloudPath(url), !FileTrashPolicy.protectedCleanupMember(url),
              metadata.volumeIsLocal == true, metadata.isVolume != true, metadata.isUbiquitousItem != true
        else { throw FileActionError.protected }
        stamp = root
        if root.directory {
            let folder = URL(fileURLWithPath: url.path, isDirectory: true)
            let summary = try FileTrashPolicy.cleanupContents(folder, volume: root.identity.device)
            bytes = summary.0
            members = summary.1
        } else {
            bytes = root.allocated
            members = []
        }
        guard try FileTrashStamp(url) == root else { throw FileActionError.changed }
    }

    func matchesReview() -> Bool {
        guard (try? FileTrashStamp(url)) == stamp,
              let current = try? Companion(url: url, name: name, suggested: suggested) else { return false }
        return current.stamp == stamp && current.bytes == bytes && current.members == members
    }
}

struct RemovalPlan: Sendable {
    let app: InstalledApp
    let items: [Companion]
    let notices: [String]
    let uninstaller: URL?
    let reviewOnly: [URL]
}

struct CatalogFailure: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

struct AppCatalog: Sendable {
    let roots: [URL]
    let library: URL
    static let live = AppCatalog(roots: [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)
    ], library: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true))

    private func under(_ url: URL, _ parent: URL) -> Bool {
        url.pathComponents.count > parent.pathComponents.count && url.pathComponents.starts(with: parent.pathComponents)
    }

    private func inspect(_ url: URL, bytes: Int64 = 0) -> InstalledApp? {
        guard url.pathExtension.lowercased() == "app", roots.contains(where: { under(url, $0) }),
              let stamp = FileStamp(url), stamp.directory else { return nil }
        let info = url.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        guard FileStamp(info)?.directory == false, let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any],
              let identifier = plist["CFBundleIdentifier"] as? String, !identifier.isEmpty else { return nil }
        let id = identifier.lowercased()
        let locked = url.path.hasPrefix("/System/") || id.hasPrefix("com.apple.") ||
            id == "local.macdirstat.macdirstat" || url.path == Bundle.main.bundleURL.path ||
            id == Bundle.main.bundleIdentifier?.lowercased()
        return InstalledApp(url: url, stamp: stamp, identifier: identifier,
            version: plist["CFBundleShortVersionString"] as? String ?? "—", bytes: bytes, protected: locked)
    }

    private func bundles() throws -> [InstalledApp] {
        var apps: [InstalledApp] = []
        for root in roots {
            guard FileStamp(root)?.directory == true,
                  let iterator = FileManager.default.enumerator(at: root,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants],
                    errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in iterator {
                try Task.checkCancellation()
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { iterator.skipDescendants(); continue }
                if url.pathExtension.lowercased() == "app" {
                    iterator.skipDescendants()
                    if let app = inspect(url.standardizedFileURL) { apps.append(app) }
                }
            }
        }
        return apps
    }

    func scan(progress: @Sendable (Int, Int) -> Void) throws -> [InstalledApp] {
        let bundles = try bundles()
        var apps: [InstalledApp] = []
        for (i, app) in bundles.enumerated() {
            try Task.checkCancellation()
            if i % 4 == 0 { progress(i, bundles.count) }
            let bytes = (try? DiskScanner().scan(app.url).root.bytes) ?? 0
            if let current = inspect(app.url, bytes: bytes), current.stamp == app.stamp { apps.append(current) }
        }
        try Task.checkCancellation()
        return apps.sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }

    private func verify(_ app: InstalledApp) throws {
        guard !app.protected, let now = inspect(app.url), !now.protected,
              now.stamp == app.stamp, now.identifier == app.identifier, now.version == app.version else {
            throw CatalogFailure(L("Программа защищена, изменена или уже удалена. Обнови список.", "The app is protected, has changed or is no longer installed. Refresh the list."))
        }
    }

    // Only explicit per-user paths. No wildcard, vendor-wide, container-group,
    // agent, helper, document or system-directory removal.
    private func candidates(_ app: InstalledApp) -> [(String,String,Bool)] {
        let id = app.identifier
        guard id.utf8.count < 220, id.split(separator: ".").count >= 2,
              !id.contains(".."), !id.hasPrefix("."), !id.hasSuffix("."),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                  (97...122).contains($0) || [45,46,95].contains($0) }) else { return [] }
        return [
            ("Caches/" + id, L("Кеш", "Cache"), true),
            ("Logs/" + id, L("Журналы", "Logs"), true),
            ("Preferences/" + id + ".plist", L("Настройки", "Preferences"), false),
            ("Saved Application State/" + id + ".savedState", L("Состояние окон", "Saved window state"), true),
            ("HTTPStorages/" + id, L("Веб-данные", "Web data"), false),
            ("HTTPStorages/" + id + ".binarycookies", L("Сеансы", "Sessions"), false),
            ("WebKit/" + id, L("Данные WebKit", "WebKit data"), false),
            ("Application Support/" + id, L("Данные программы", "App data"), false),
            ("Containers/" + id, L("Контейнер с возможными документами", "Container (may include documents)"), false),
            ("Application Scripts/" + id, L("Сценарии", "Scripts"), false)
        ]
    }

    private func findUninstaller(_ app: InstalledApp) -> URL? {
        let parent = app.url.deletingLastPathComponent()
        var places = [app.url.appendingPathComponent("Contents/Resources", isDirectory: true),
                      app.url.appendingPathComponent("Contents/Helpers", isDirectory: true)]
        if !roots.contains(where: { $0.path == parent.path }) { places.append(parent) }
        for place in places {
            let entries = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
            if let url = entries.map({ $0.standardizedFileURL }).first(where: { item in
                let name = item.lastPathComponent.lowercased()
                return item != app.url && (name.contains("uninstall") || name.contains("деинстал") ||
                    name.hasPrefix("удалить ")) && FileStamp(item) != nil
            }) { return url }
        }
        for name in ["Uninstall " + app.name + ".app", app.name + " Uninstaller.app", "Удалить " + app.name + ".app"] {
            let item = parent.appendingPathComponent(name, isDirectory: true)
            if FileStamp(item)?.directory == true { return item }
        }
        return nil
    }

    func plan(_ app: InstalledApp) throws -> RemovalPlan {
        try verify(app)
        let duplicates = try bundles().filter { $0.identifier.lowercased() == app.identifier.lowercased() }
        var notices: [String] = []
        var items: [Companion] = []
        let uninstaller = findUninstaller(app)
        if uninstaller != nil {
            notices.append(L("Найден возможный деинсталлятор. Проверь его в Finder перед ручным удалением.", "A possible uninstaller was found. Check it in Finder before removing the app manually."))
        }
        if ["Library/SystemExtensions", "Library/LaunchServices", "Library/LaunchDaemons", "Library/LoginItems"].contains(where: {
            FileManager.default.fileExists(atPath: app.url.appendingPathComponent("Contents/" + $0).path)
        }) {
            notices.append(L("Есть фоновые или системные компоненты. Для их удаления используй инструкцию разработчика.", "This app has background or system components. Follow the developer’s uninstall instructions."))
        }
        if duplicates.count != 1 || duplicates.first?.stamp != app.stamp || candidates(app).isEmpty {
            notices.append(L("Связанные данные нельзя однозначно отнести к этой копии. Будет доступно только удаление пакета.", "Other copies may share these files. Only the app bundle can be removed."))
        } else {
            for (relative, name, suggested) in candidates(app) {
                try Task.checkCancellation()
                let url = library.appendingPathComponent(relative, isDirectory: false)
                guard under(url, library), FileStamp(url) != nil else { continue }
                do {
                    items.append(try Companion(url: url, name: name, suggested: suggested))
                } catch {
                    try Task.checkCancellation()
                    notices.append(L("Исключено из удаления из-за ошибки проверки: ", "Excluded after verification failed: ") + url.path)
                }
            }
        }
        // Exact display names alone cannot prove ownership (for example shared
        // vendor directories). Surface those locations for inspection only.
        var review: [URL] = []
        if !candidates(app).isEmpty {
            let id = app.identifier
            let homePaths = ["Application Support/" + app.name, "Logs/" + app.name, "Caches/" + app.name,
                             "LaunchAgents/" + id + ".plist", "Group Containers/" + id]
            let systemPaths = ["LaunchAgents/" + id + ".plist", "LaunchDaemons/" + id + ".plist",
                               "PrivilegedHelperTools/" + id, "Application Support/" + id]
            let shared = URL(fileURLWithPath: "/Library", isDirectory: true)
            let paths = homePaths.map { library.appendingPathComponent($0) } + systemPaths.map { shared.appendingPathComponent($0) }
            for url in paths where !items.contains(where: { $0.id == url.path }) {
                if FileStamp(url) != nil { review.append(url) }
            }
        }
        return RemovalPlan(app: app, items: items, notices: notices, uninstaller: uninstaller, reviewOnly: review)
    }

    func remove(_ plan: RemovalPlan, selected: Set<String>,
                running: () async -> Bool,
                progress: (RemovalStage) async -> Void = { _ in },
                recycle: (URL) async throws -> URL,
                stopRequested: () async -> Bool = { false },
                moveData: (URL) throws -> Void = {
                    try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                }) async throws -> [String] {
        let app = plan.app
        try verify(app)
        let chosen = plan.items.filter { selected.contains($0.id) }
        let allowed = Set(candidates(app).map { library.appendingPathComponent($0.0, isDirectory: false).path })
        guard chosen.count == selected.count, Set(chosen.map(\.id)) == selected,
              chosen.allSatisfy({ allowed.contains($0.id) && under($0.url, library) })
        else { throw CatalogFailure(L("Список файлов изменился. Открой предварительный просмотр заново.", "The file list changed. Reopen the review.")) }
        if !chosen.isEmpty {
            let matches = try bundles().filter { $0.identifier.lowercased() == app.identifier.lowercased() }
            guard matches.count == 1, matches.first?.stamp == app.stamp else {
                throw CatalogFailure(L("Обнаружена другая копия программы. Проверь связанные данные заново.", "Another copy of the app was found. Review the data again."))
            }
        }
        // Check only selected companions. The app-only path needs no access
        // to user data and can still be used with a changing or locked cache.
        for item in chosen {
            try Task.checkCancellation()
            guard await !stopRequested() else { throw RemovalIssue.cancelled }
            guard item.matchesReview() else {
                try Task.checkCancellation()
                throw CatalogFailure(L("Данные изменились. Проверь выбор заново или удали только приложение.\n",
                                       "Data changed. Review the selection again or remove only the app.\n") + item.id)
            }
        }
        // Check the current process list after potentially slow folder checks.
        guard await !running() else { throw RemovalIssue.running }
        try Task.checkCancellation()
        await progress(.package)
        guard await !stopRequested() else { throw RemovalIssue.cancelled }
        try verify(app)
        let destination = try await recycle(app.url)
        // A successful submission is not a successful removal. In particular,
        // a cancellation or an empty workspace receipt must never start cleanup.
        var info = stat()
        guard destination.isFileURL, destination.path != app.id,
              lstat(app.id, &info) == -1, errno == ENOENT else { throw RemovalIssue.unverified }
        guard !chosen.isEmpty else { return [] }
        // There may have been a long authorization dialog. Protect data if the
        // program was relaunched, reinstalled or replaced in the meantime.
        var leftovers: [String] = []
        for (index, item) in chosen.enumerated() {
            await progress(.data(item.name))
            guard await !stopRequested(), !Task.isCancelled,
                  let remaining = try? bundles(),
                  !remaining.contains(where: { $0.identifier.lowercased() == app.identifier.lowercased() }),
                  await !running() else { return leftovers + chosen[index...].map(\.id) }
            guard item.matchesReview(), await !stopRequested(), await !running(),
                  !Task.isCancelled, (try? FileTrashStamp(item.url)) == item.stamp
            else { leftovers.append(item.id); continue }
            do {
                try moveData(item.url)
                var dataInfo = stat()
                guard lstat(item.id, &dataInfo) == -1, errno == ENOENT else {
                    leftovers.append(item.id)
                    continue
                }
            } catch { leftovers.append(item.id + " — " + error.localizedDescription) }
        }
        return leftovers
    }
}
