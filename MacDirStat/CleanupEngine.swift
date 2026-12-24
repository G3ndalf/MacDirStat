import Foundation
import Darwin
import CryptoKit

enum CleanupCategory: String, Sendable, CaseIterable {
    case cache, telegram, browsers, logs, installers, downloads, leftovers, trash
    case derived, simulators, docker, modules, npm, pip, brew, virtualenv
    case identical

    var name: String {
        switch self {
        case .cache: return L("Кеш приложений", "App caches")
        case .telegram: return L("Кеш Telegram", "Telegram cache")
        case .browsers: return L("Кеш браузеров", "Browser caches")
        case .logs: return L("Журналы", "Logs")
        case .installers: return L("Установщики старше 30 дней", "Installers over 30 days old")
        case .downloads: return L("Архивы старше 90 дней", "Archives over 90 days old")
        case .leftovers: return L("Возможные остатки программ", "Possible app leftovers")
        case .trash: return L("Корзина", "Trash")
        case .derived: return "Xcode · DerivedData"
        case .simulators: return L("Симуляторы Xcode", "Xcode simulators")
        case .docker: return "Docker Desktop"
        case .modules: return "node_modules"
        case .npm: return L("Кеш npm", "npm cache")
        case .pip: return L("Кеш pip", "pip cache")
        case .brew: return L("Кеш Homebrew", "Homebrew cache")
        case .virtualenv: return L("Окружения Python", "Python environments")
        case .identical: return L("Дубликаты", "Duplicates")
        }
    }

    var symbol: String {
        switch self {
        case .cache, .browsers, .npm, .pip, .brew: return "externaldrive"
        case .telegram: return "paperplane"
        case .logs: return "text.alignleft"
        case .installers: return "shippingbox"
        case .downloads: return "arrow.down.circle"
        case .leftovers: return "questionmark.folder"
        case .trash: return "trash"
        case .derived: return "hammer"
        case .simulators: return "iphone"
        case .docker: return "cube"
        case .modules, .virtualenv: return "chevron.left.forwardslash.chevron.right"
        case .identical: return "doc.on.doc"
        }
    }

    var guidance: String {
        switch self {
        case .trash: return L("Просмотри файлы в Корзине через Finder.", "Review the Trash in Finder.")
        case .leftovers: return L("Программа с таким идентификатором не найдена в папках приложений. Данные могут быть общими.", "No matching bundle ID in Applications. These files may still be shared.")
        case .docker: return L("В образе могут быть базы и тома. Управляй ими в Docker Desktop.", "Images may hold databases and volumes. Manage them in Docker Desktop.")
        case .simulators: return L("Здесь хранятся данные устройств. Для удаления используй Xcode.", "Includes device data. Manage it in Xcode.")
        case .virtualenv, .modules: return L("Проверь, что зависимости можно переустановить. Локальные изменения могут быть уникальными.", "Check that dependencies can be reinstalled. Local edits may be unique.")
        case .derived: return L("Закрой Xcode. Следующая сборка может занять больше времени.", "Quit Xcode. Your next build may take longer.")
        case .downloads, .installers: return L("Возраст рассчитан по дате изменения. Проверь, есть ли другие копии.", "Age is based on modification date. Check for other copies.")
        case .logs: return L("Журналы могут понадобиться для диагностики.", "Logs may be useful for troubleshooting.")
        case .identical: return L("Сохрани хотя бы один экземпляр каждой группы.", "Keep at least one file in each group.")
        default: return L("Закрой программу. Для восстановления кеша может понадобиться интернет.", "Quit the app. Rebuilding the cache may require Internet access.")
        }
    }
}

enum CleanupError: LocalizedError {
    case unavailable, changed, noOriginal
    var errorDescription: String? {
        switch self {
        case .unavailable: return L("Выбери доступную локальную папку вне облачного хранилища и пакетов программ.", "Choose a readable local folder outside cloud storage and app bundles.")
        case .changed: return L("Файлы изменились или стали недоступны. Повтори проверку.", "Files changed or became inaccessible. Scan again.")
        case .noOriginal: return L("В каждой группе должен остаться проверенный экземпляр.", "Each group needs a verified copy to keep.")
        }
    }
}

// Comparisons refer to the exact files inspected. Re-read the identity and times
// on open and after reading, and again at the review-to-Trash boundary.
struct CleanupStamp: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let directory: Bool
    let size: Int64
    let allocated: Int64
    let owner: uid_t
    let modifiedSeconds: Int
    let modifiedNanos: Int
    let changedSeconds: Int
    let changedNanos: Int
    var date: Date { Date(timeIntervalSince1970: Double(modifiedSeconds)) }

    init?(_ info: stat) {
        let type = info.st_mode & S_IFMT
        // SF_DATALESS is set on evicted, on-demand placeholders.
        guard info.st_flags & 0x40000000 == 0,
              type == S_IFDIR || (type == S_IFREG && info.st_nlink == 1) else { return nil }
        device = info.st_dev
        inode = info.st_ino
        directory = type == S_IFDIR
        size = info.st_size
        allocated = max(0, info.st_blocks * 512)
        owner = info.st_uid
        modifiedSeconds = Int(info.st_mtimespec.tv_sec)
        modifiedNanos = Int(info.st_mtimespec.tv_nsec)
        changedSeconds = Int(info.st_ctimespec.tv_sec)
        changedNanos = Int(info.st_ctimespec.tv_nsec)
    }

    static func at(_ url: URL) -> CleanupStamp? {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0 else { return nil }
        return CleanupStamp(info)
    }

    static func canonical(_ url: URL) -> Bool {
        guard url.isFileURL, !url.pathComponents.contains(where: {
            let part = $0.lowercased()
            return part == "cloudstorage" || part == "mobile documents" ||
                part.hasSuffix(".app") || part.hasSuffix(".photoslibrary") || part.hasSuffix(".photolibrary")
        }) else { return false }
        return url.standardizedFileURL.resolvingSymlinksInPath().path == url.path
    }

    static func local(_ url: URL) -> Bool {
        // Ignore the directory enumerator's cached values at every review.
        let fresh = URL(fileURLWithPath: url.path, isDirectory: url.hasDirectoryPath)
        guard let flags = try? fresh.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey]) else { return false }
        return flags.volumeIsLocal == true && flags.isUbiquitousItem != true
    }
}

struct CleanupItem: Identifiable, Sendable {
    let url: URL
    let stamp: CleanupStamp
    let bytes: Int64
    let selectable: Bool
    var id: String { url.path }
}

struct CleanupGroup: Identifiable, Sendable {
    let category: CleanupCategory
    let items: [CleanupItem]
    let bytes: Int64
    let potential: Int64
    var id: String { category == .identical ? (items.first?.id ?? "") : category.rawValue }

    init(_ category: CleanupCategory, _ items: [CleanupItem]) {
        self.category = category
        self.items = items
        self.bytes = items.reduce(0) { $0 + $1.bytes }
        let candidates = category == .identical ? items.dropFirst() : items[...]
        self.potential = candidates.reduce(0) { $0 + ($1.selectable ? $1.bytes : 0) }
    }
}

struct CleanupReport: Sendable {
    var groups: [CleanupGroup] = []
    var skipped = 0

    func validate(_ urls: [URL], preferring preferred: [String:String] = [:]) throws {
        var remaining = Set(urls.map(\.path))
        guard !remaining.isEmpty, remaining.count == urls.count else { throw CleanupError.changed }
        for group in groups {
            let chosen = group.items.filter { remaining.contains($0.id) }
            guard !chosen.isEmpty else { continue }
            for item in chosen {
                try Task.checkCancellation()
                guard item.selectable, CleanupStamp.canonical(item.url), CleanupStamp.local(item.url),
                      CleanupStamp.at(item.url) == item.stamp else { throw CleanupError.changed }
            }
            if group.category == .identical {
                guard let original = group.keeper(excluding: remaining, preferred: preferred[group.id]) else {
                    throw CleanupError.noOriginal
                }
                for item in chosen {
                    guard try CleanupDuplicates.equal(original, item) else { throw CleanupError.changed }
                }
            }
            remaining.subtract(chosen.map(\.id))
        }
        guard remaining.isEmpty else { throw CleanupError.changed }
    }
}

// Explicitly selected local folders only. No packages, hidden items, hard links,
// placeholders, library trees or mount crossings. Equal size alone never qualifies.
struct CleanupDuplicates {
    let root: URL
    let minimum: Int64
    private static let chunk = 512 * 1024

    private static func openChecked(_ item: CleanupItem) throws -> FileHandle {
        // Eviction can happen after enumeration. Check SF_DATALESS again *before*
        // open, then recheck the descriptor before reading any file contents.
        guard CleanupStamp.canonical(item.url), CleanupStamp.at(item.url) == item.stamp,
              CleanupStamp.local(item.url) else {
            throw CleanupError.changed
        }
        let fd = open(item.id, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CleanupError.changed }
        var state = stat()
        guard fstat(fd, &state) == 0, CleanupStamp(state) == item.stamp,
              !item.stamp.directory, item.stamp.owner == geteuid() else {
            close(fd)
            throw CleanupError.changed
        }
        // A nonempty resource fork can make two equal data forks different files.
        errno = 0
        let fork = fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0)
        guard fork == 0 || (fork < 0 && (errno == ENOATTR || errno == ENOTSUP)) else {
            close(fd)
            throw CleanupError.changed
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func fingerprint(_ item: CleanupItem) throws -> Data {
        let file = try openChecked(item)
        defer { try? file.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let block = try readBlock(file), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
            count += Int64(block.count)
        }
        guard count == item.stamp.size, CleanupStamp.at(item.url) == item.stamp else { throw CleanupError.changed }
        return Data(hash.finalize())
    }

    private static func readBlock(_ file: FileHandle) throws -> Data? {
        try autoreleasepool { try file.read(upToCount: chunk) }
    }

    static func equal(_ a: CleanupItem, _ b: CleanupItem) throws -> Bool {
        guard a.stamp.size == b.stamp.size,
              a.stamp.device != b.stamp.device || a.stamp.inode != b.stamp.inode else { return false }
        let first = try openChecked(a)
        defer { try? first.close() }
        let second = try openChecked(b)
        defer { try? second.close() }
        var count: Int64 = 0
        while let left = try readBlock(first), !left.isEmpty {
            try Task.checkCancellation()
            guard let right = try readBlock(second), left == right else { return false }
            count += Int64(left.count)
        }
        guard count == a.stamp.size, CleanupStamp.at(a.url) == a.stamp, CleanupStamp.at(b.url) == b.stamp else {
            throw CleanupError.changed
        }
        return true
    }

    func scan(progress: @Sendable (String) -> Void = { _ in }) throws -> CleanupReport {
        let keys: Set<URLResourceKey> = [.isPackageKey, .isUbiquitousItemKey, .isHiddenKey, .volumeIsLocalKey]
        var skipped = 0
        guard CleanupStamp.canonical(root),
              !root.pathComponents.contains("Library"),
              let source = CleanupStamp.at(root), source.directory,
              let flags = try? root.resourceValues(forKeys: keys),
              flags.isPackage != true, flags.volumeIsLocal == true, flags.isUbiquitousItem != true
        else { throw CleanupError.unavailable }

        var buckets: [Int64:[CleanupItem]] = [:]
        var examined = 0
        // Build every path from the validated root. Foundation's recursive
        // enumerator can return a different spelling of the same volume path.
        // Never allow such an alias to silently disqualify an entire scan.
        var folders = [(root, source.inode)]
        while let (folder, inode) = folders.popLast() {
            try Task.checkCancellation()
            guard CleanupStamp.canonical(folder), let live = CleanupStamp.at(folder),
                  live.directory, live.inode == inode, live.device == source.device,
                  CleanupStamp.local(folder),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
                if folder == root { throw CleanupError.unavailable }
                skipped += 1
                continue
            }
            for name in names where !name.hasPrefix(".") {
                try Task.checkCancellation()
                examined += 1
                if examined % 512 == 0 { progress(L("Проверено путей", "Paths checked") + " · " + examined.formatted()) }
                let candidate = folder.appendingPathComponent(name, isDirectory: false)
                guard let stamp = CleanupStamp.at(candidate), stamp.device == source.device else {
                    skipped += 1
                    continue
                }
                if stamp.directory {
                    let child = folder.appendingPathComponent(name, isDirectory: true)
                    guard !["library", "mobile documents", "cloudstorage", "applications"].contains(name.lowercased()),
                          !FileTrashPolicy.protectedComponent(name),
                          let flags = try? child.resourceValues(forKeys: keys), flags.isPackage != true,
                          flags.isUbiquitousItem != true, flags.isHidden != true, flags.volumeIsLocal == true else {
                        skipped += 1
                        continue
                    }
                    folders.append((child, stamp.inode))
                    continue
                }
                guard stamp.size >= max(1,minimum), stamp.owner == geteuid() else { continue }
                guard let flags = try? candidate.resourceValues(forKeys: [.isUbiquitousItemKey, .isHiddenKey]),
                      flags.isHidden != true, flags.isUbiquitousItem != true else { skipped += 1; continue }
                // Obtain a fresh stamp after querying metadata. openChecked requires
                // the same identity and metadata immediately before reading bytes.
                guard let current = CleanupStamp.at(candidate), current.device == stamp.device,
                      current.inode == stamp.inode, current.size == stamp.size, current.owner == stamp.owner,
                      !current.directory else { skipped += 1; continue }
                let item = CleanupItem(url:URL(fileURLWithPath:candidate.path, isDirectory:false),
                                       stamp:current, bytes:current.allocated, selectable:true)
                buckets[current.size, default: []].append(item)
            }
        }
        try Task.checkCancellation()
        var groups: [CleanupGroup] = []
        let matches = buckets.values.filter { $0.count > 1 }
        buckets.removeAll()
        let count = matches.reduce(0) { $0 + $1.count }
        #if MACDIRSTAT_CHECKS
        print("Duplicate test enumeration", examined, "entries,", count, "size matches,", skipped, "skipped")
        #endif
        var done = 0
        var lastUpdate = Date.distantPast
        for sameSize in matches {
            var hashes: [Data:[CleanupItem]] = [:]
            for item in sameSize {
                try Task.checkCancellation()
                if Date().timeIntervalSince(lastUpdate) > 0.2 {
                    progress(L("Сравнение содержимого", "Comparing contents") + " · \(done)/\(count)")
                    lastUpdate = Date()
                }
                do {
                    let key = try Self.fingerprint(item)
                    hashes[key, default:[]].append(item)
                } catch is CancellationError { throw CancellationError() }
                catch {
                    #if MACDIRSTAT_CHECKS
                    print("Duplicate test fingerprint failed", item.url.lastPathComponent, error,
                          "unchanged", CleanupStamp.at(item.url) == item.stamp, "canonical", CleanupStamp.canonical(item.url))
                    #endif
                    skipped += 1
                }
                done += 1
            }
            for set in hashes.values where set.count > 1 {
                let ordered = set.sorted {
                    $0.stamp.date == $1.stamp.date ? $0.id < $1.id : $0.stamp.date < $1.stamp.date
                }
                guard let first = ordered.first else { continue }
                var verified = [first]
                for item in ordered.dropFirst() {
                    try Task.checkCancellation()
                    do {
                        if try Self.equal(first, item) { verified.append(item) }
                        else { skipped += 1 }
                    } catch is CancellationError { throw CancellationError() }
                    catch { skipped += 1 }
                }
                if verified.count > 1 { groups.append(CleanupGroup(.identical, verified)) }
            }
        }
        try Task.checkCancellation()
        groups.sort { $0.potential == $1.potential ? $0.id < $1.id : $0.potential > $1.potential }
        return CleanupReport(groups:groups, skipped:skipped)
    }
}

private extension CleanupGroup {
    func keeper(excluding ids: Set<String>, preferred: String?) -> CleanupItem? {
        if let preferred, !ids.contains(preferred), let file = items.first(where: { $0.id == preferred }) {
            return file
        }
        return items.first { !ids.contains($0.id) }
    }
}

extension CleanupReport {
    /// Freeze one unselected path per group for the duration of a batch. No file
    /// already moved by the same batch can serve as the surviving copy.
    func keepers(for urls: [URL], preferring preferred: [String:String] = [:]) -> [String:CleanupItem] {
        let ids = Set(urls.map(\.path))
        var kept: [String:CleanupItem] = [:]
        for group in groups where group.category == .identical {
            if let original = group.keeper(excluding: ids, preferred: preferred[group.id]) {
                for file in group.items where ids.contains(file.id) { kept[file.id] = original }
            }
        }
        return kept
    }

    static func checkKeeper(_ keeper: CleanupItem?) throws {
        guard let keeper, CleanupStamp.canonical(keeper.url), CleanupStamp.local(keeper.url),
              CleanupStamp.at(keeper.url) == keeper.stamp else { throw CleanupError.noOriginal }
    }
}

struct CleanupScanner {
    let home: URL
    let projectRoot: URL?
    let now: Date
    let appRoots: [URL]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, projectRoot: URL? = nil,
         now: Date = Date(), appRoots: [URL]? = nil) {
        self.home = home
        self.projectRoot = projectRoot
        self.now = now
        self.appRoots = appRoots ?? [home.appendingPathComponent("Applications"),
                                     URL(fileURLWithPath: "/Applications"),
                                     URL(fileURLWithPath: "/System/Applications")]
    }

    private func identifierIndex() throws -> Set<String> {
        var ids = Set<String>()
        for directory in appRoots {
            guard CleanupStamp.canonical(directory),
                  let iterator = FileManager.default.enumerator(at: directory,
                    includingPropertiesForKeys: [.isSymbolicLinkKey], options:[.skipsHiddenFiles,.skipsPackageDescendants])
            else { continue }
            for case let file as URL in iterator {
                try Task.checkCancellation()
                guard let app = CleanupStamp.at(file), app.directory else {
                    iterator.skipDescendants()
                    continue
                }
                guard file.pathExtension.lowercased() == "app" else { continue }
                iterator.skipDescendants()
                let info = file.appendingPathComponent("Contents/Info.plist")
                guard file.standardizedFileURL.resolvingSymlinksInPath().path == file.path,
                      info.resolvingSymlinksInPath().path == info.path, CleanupStamp.local(info),
                      let stamp = CleanupStamp.at(info), !stamp.directory, stamp.size <= 16 * 1024 * 1024,
                      let data = try? Data(contentsOf:info),
                      let meta = try? PropertyListSerialization.propertyList(from:data, format:nil) as? [String:Any],
                      let id = meta["CFBundleIdentifier"] as? String else { continue }
                ids.insert(id.lowercased())
            }
        }
        return ids
    }

    func scan(progress: @Sendable (String) -> Void = { _ in }) throws -> CleanupReport {
        let fm = FileManager.default
        var results: [CleanupCategory:[CleanupItem]] = [:]
        var skipped = 0
        var seen = Set<String>()
        var lastUpdate = Date.distantPast
        func tick(_ url: URL) throws {
            try Task.checkCancellation()
            if Date().timeIntervalSince(lastUpdate) > 0.18 {
                progress(url.lastPathComponent)
                lastUpdate = Date()
            }
        }

        func children(_ directory: URL, includeVenv: Bool = false) -> [URL] {
            guard CleanupStamp.canonical(directory), CleanupStamp.at(directory)?.directory == true,
                  CleanupStamp.local(directory) else { return [] }
            do {
                return try fm.contentsOfDirectory(atPath: directory.path).compactMap { name -> URL? in
                    let venv = includeVenv && name == ".venv"
                    guard !name.hasPrefix(".") || venv else { return nil }
                    let node = directory.appendingPathComponent(name, isDirectory: false)
                    guard let info = CleanupStamp.at(node) else { return nil }
                    let child = directory.appendingPathComponent(name, isDirectory: info.directory)
                    guard venv || (try? child.resourceValues(forKeys: [.isHiddenKey]).isHidden) != true else { return nil }
                    return child
                }
            } catch { skipped += 1; return [] }
        }

        // Count allocated blocks without retaining a full map. Nested links and
        // mounts are never followed. Never offer partially unreadable trees.
        func add(_ url: URL, _ category: CleanupCategory, reviewOnly: Bool = false) throws {
            try tick(url)
            guard seen.insert(url.path).inserted, CleanupStamp.canonical(url),
                  let initial = CleanupStamp.at(url), initial.owner == geteuid() || reviewOnly,
                  CleanupStamp.local(url) else { return }
            var bytes = initial.directory ? 0 : initial.allocated
            var complete = true
            if initial.directory {
                guard let tree = fm.enumerator(at:url, includingPropertiesForKeys:nil, options:[],
                        errorHandler: { _, _ in complete = false; return true }) else { skipped += 1; return }
                for case let member as URL in tree {
                    try tick(url)
                    var info = stat()
                    guard reviewOnly || !FileTrashPolicy.protectedCleanupMember(member),
                          lstat(member.path, &info) == 0, info.st_dev == initial.device,
                          info.st_flags & 0x40000000 == 0 else {
                        tree.skipDescendants()
                        complete = false
                        continue
                    }
                    if info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1 {
                        bytes += max(0, info.st_blocks * 512)
                    }
                }
            }
            if !complete { skipped += 1 }
            guard bytes > 0 else { return }
            let item = CleanupItem(url: url, stamp: initial, bytes: bytes, selectable: !reviewOnly && complete)
            results[category, default: []].append(item)
        }

        func at(_ path: String) -> URL { home.appendingPathComponent(path) }
        if let scope = projectRoot {
            for project in children(at("Library/Developer/Xcode/DerivedData")) {
                try add(project, .derived)
            }
            try add(at("Library/Developer/CoreSimulator/Devices"), .simulators, reviewOnly: true)
            try add(at("Library/Containers/com.docker.docker/Data/vms"), .docker, reviewOnly: true)
            try add(at(".npm/_cacache"), .npm)
            for path in ["Library/Caches/pip", ".cache/pip"] { try add(at(path), .pip) }
            for path in ["Library/Caches/Homebrew", ".cache/Homebrew"] { try add(at(path), .brew) }

            guard CleanupStamp.canonical(scope), !scope.pathComponents.contains("Library"),
                  let stamp = CleanupStamp.at(scope), stamp.directory,
                  let properties = try? scope.resourceValues(forKeys: [.isPackageKey,.isUbiquitousItemKey,.volumeIsLocalKey]),
                  properties.volumeIsLocal == true, properties.isUbiquitousItem != true, properties.isPackage != true
            else { throw CleanupError.unavailable }
            var projects = [scope]
            while let project = projects.popLast() {
                try Task.checkCancellation()
                for folder in children(project, includeVenv: true) {
                    try tick(project)
                    let name = folder.lastPathComponent
                    guard let info = CleanupStamp.at(folder), info.directory, info.device == stamp.device,
                          !["library","applications","cloudstorage","mobile documents"].contains(name.lowercased()),
                          !FileTrashPolicy.protectedComponent(name),
                          let flags = try? folder.resourceValues(forKeys: [.isUbiquitousItemKey, .isPackageKey]),
                          flags.isUbiquitousItem != true, flags.isPackage != true else { continue }
                    if name == "node_modules" {
                        let package = project.appendingPathComponent("package.json", isDirectory: false)
                        if CleanupStamp.at(package)?.directory == false { try add(folder, .modules) }
                    } else if name == ".venv" || name == "venv" {
                        if CleanupStamp.at(folder.appendingPathComponent("pyvenv.cfg", isDirectory: false))?.directory == false {
                            try add(folder, .virtualenv)
                        }
                    } else {
                        projects.append(folder)
                    }
                }
            }
        } else {
            let ids = try identifierIndex()
            let telegram = ["ru.keepcoder.Telegram", "org.telegram.desktop"]
            let browser = ["com.apple.Safari", "Firefox", "com.google.Chrome", "com.microsoft.edgemac",
                           "org.mozilla.firefox", "company.thebrowser.Browser", "com.operasoftware.Opera"]
            for cache in children(at("Library/Caches")) {
                let name = cache.lastPathComponent
                if ["Homebrew","pip","Google","BraveSoftware"].contains(name) { continue }
                if telegram.contains(name) { try add(cache, .telegram) }
                else if browser.contains(name) { try add(cache, .browsers) }
                else if !name.lowercased().hasPrefix("com.apple.") { try add(cache, .cache) }
            }
            for path in ["Google/Chrome", "BraveSoftware/Brave-Browser"] {
                try add(at("Library/Caches/" + path), .browsers)
            }
            for app in telegram {
                for cached in children(at("Library/Containers/" + app + "/Data/Library/Caches")) {
                    try add(cached, .telegram)
                }
            }
            for folder in children(at("Library/Logs")) where !folder.lastPathComponent.lowercased().hasPrefix("com.apple.") {
                try add(folder, .logs, reviewOnly: folder.lastPathComponent == "DiagnosticReports")
            }
            for file in children(at("Downloads")) {
                guard let stamp = CleanupStamp.at(file), !stamp.directory else { continue }
                let ext = file.pathExtension.lowercased()
                let age = now.timeIntervalSince(stamp.date) / 86_400
                if ["dmg","pkg","iso","xip"].contains(ext), age >= 30 { try add(file, .installers) }
                if ["zip","tar","gz","rar","7z"].contains(ext), age >= 90 { try add(file, .downloads) }
            }
            // An unrecognized bundle identifier is only a hint. Never select
            // residual support data for removal, even on an explicit bulk action.
            for location in children(at("Library/Application Support")) {
                let id = location.lastPathComponent.lowercased()
                guard id.split(separator:".").count >= 3, !id.contains(" "), !id.hasPrefix("com.apple."),
                      !ids.contains(id) else { continue }
                try add(location, .leftovers, reviewOnly:true)
            }
            if home.path == fm.homeDirectoryForCurrentUser.path {
                try add(URL(fileURLWithPath:"/Library/Logs"), .logs, reviewOnly:true)
            }
            try add(at(".Trash"), .trash, reviewOnly:true)
        }
        try Task.checkCancellation()
        #if MACDIRSTAT_CHECKS
        print("Cleanup categories", results.keys.map(\.rawValue).sorted(), "skipped", skipped)
        #endif
        var report = CleanupReport()
        report.skipped = skipped
        report.groups = results.map { pair in
            CleanupGroup(pair.key, pair.value.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes })
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        return report
    }
}
