import Foundation
import Darwin

struct DiskIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
}

// Keep only the basename in the tree. Storing full paths for millions of files
// costs considerably more memory. Children are sorted once, off the main thread.
final class Entry: Identifiable, Sendable {
    let name: String
    let bytes: Int64
    let children: [Entry]?
    let count: Int
    let modified: Date?
    let diskIdentity: DiskIdentity?

    init(file name: String, bytes: Int64, modified: Date? = nil, diskIdentity: DiskIdentity? = nil) {
        self.modified = modified
        self.diskIdentity = diskIdentity
        self.name = name
        self.bytes = bytes
        children = nil
        count = 1
    }

    init(folder name: String, children: [Entry], modified: Date? = nil, diskIdentity: DiskIdentity? = nil) {
        self.modified = modified
        self.diskIdentity = diskIdentity
        self.name = name
        self.children = children.sorted(by: Self.larger)
        bytes = children.reduce(0) { $0 + $1.bytes }
        count = children.reduce(0) { $0 + $1.count }
    }

    static func larger(_ a: Entry, _ b: Entry) -> Bool {
        a.bytes == b.bytes ? a.name < b.name : a.bytes > b.bytes
    }
}

struct ScanProgress: Sendable {
    var files = 0
    var bytes: Int64 = 0
    var skipped = 0
    var folder = ""
    var filesPerSecond = 0
    var inCloud = false
    var updated = DispatchTime.now().uptimeNanoseconds
}

struct ScanResult: Sendable {
    let root: Entry
    let progress: ScanProgress
    let issues: ScanIssues?
    var legacyIssues: [String] = []
    let largest: [Entry]
    let pending: [String]
    var excludedCloud = false
    var adjusted = false
}

struct ScanError: LocalizedError {
    let path: String
    let code: Int32
    var errorDescription: String? {
        L("Не удалось прочитать ", "Unable to read ") + path + "\n" + String(cString: strerror(code))
    }
}

struct CloudExcludedError: LocalizedError {
    var errorDescription: String? {
        L("Облачные папки исключены. Измени настройку перед сканированием этой папки.",
          "Cloud folders are excluded. Change this setting before scanning this folder.")
    }
}

final class DiskScanner {
    private struct Key: Hashable {
        let volume: dev_t
        let inode: ino_t
    }
    private var links = Set<Key>()
    private var volumes = Set<dev_t>()
    private var progress = ScanProgress()
    private var issues = ScanIssues()
    private let homePath = FileManager.default.homeDirectoryForCurrentUser.path
    private var largest: [Entry] = []
    private var previousFiles = 0
    private var previousTime = DispatchTime.now().uptimeNanoseconds
    private var deferred: [(parent: String, name: String)] = []
    private let report: @Sendable (ScanProgress) -> Void
    private let preview: @Sendable (ScanResult) -> Void
    private let excludeCloud: Bool
    private let useBulk: Bool
    private let capacity = 64 * 1024
    private let buffer: UnsafeMutableRawPointer

    init(useBulk: Bool = true, excludeCloud: Bool = false, preview: @escaping @Sendable (ScanResult) -> Void = { _ in },
         report: @escaping @Sendable (ScanProgress) -> Void = { _ in }) {
        self.excludeCloud = excludeCloud
        self.report = report
        self.preview = preview
        self.useBulk = useBulk
        buffer = .allocate(byteCount: capacity, alignment: 8)
    }

    deinit { buffer.deallocate() }

    private func tick(_ path: String, force: Bool = false) throws {
        try Task.checkCancellation()
        let now = DispatchTime.now().uptimeNanoseconds
        guard force || now - progress.updated >= 180_000_000 else { return }
        let elapsed = now - previousTime
        if elapsed >= 800_000_000 || force {
            progress.filesPerSecond = force ? 0 : Int(Double(progress.files - previousFiles) * 1e9 / Double(elapsed))
            previousFiles = progress.files
            previousTime = now
        }
        progress.updated = now
        progress.folder = path
        report(progress)
        try Task.checkCancellation()
    }

    func scan(_ url: URL) throws -> ScanResult {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        // An explicitly excluded cloud root should not trigger a metadata traversal.
        progress.inCloud = path.contains("/Library/Mobile Documents/") || path.hasSuffix("/Library/Mobile Documents")
            || path.contains("/Library/CloudStorage/") || path.hasSuffix("/Library/CloudStorage")
        if excludeCloud && progress.inCloud { throw CloudExcludedError() }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ScanError(path: path, code: errno) }
        var rootInfo = stat()
        guard fstat(fd, &rootInfo) == 0 else {
            let code = errno
            close(fd)
            throw ScanError(path: path, code: code)
        }
        volumes.insert(rootInfo.st_dev)
        if path == "/" {
            var data = stat()
            if lstat("/System/Volumes/Data", &data) == 0 { volumes.insert(data.st_dev) }
        }
        var root = try read(fd, path: path, name: url.lastPathComponent)
        if !deferred.isEmpty {
            let paths = deferred.map { $0.parent + "/" + $0.name }
            if excludeCloud {
                return ScanResult(root: root, progress: progress, issues: issues, largest: largest,
                                  pending: paths, excludedCloud: true)
            }
            preview(ScanResult(root: root, progress: progress, issues: issues, largest: largest, pending: paths))
            progress.inCloud = true
            for (index, item) in deferred.enumerated() {
                let folder = paths[index]
                try tick(folder, force: true)
                let child = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { skip(folder, code: errno); continue }
                do {
                    let entry = try read(child, path: folder, name: item.name)
                    let suffix = item.parent.dropFirst(path.count).split(separator: "/")
                    root = inserting(entry, into: root, through: suffix[...])
                } catch let error as ScanError {
                    skip(error.path, code: error.code)
                }
            }
        }
        try Task.checkCancellation()
        return ScanResult(root: root, progress: progress, issues: issues, largest: largest, pending: [])
    }

    // Copy only the ancestors of a deferred directory. The visible preview stays immutable.
    private func inserting(_ entry: Entry, into node: Entry, through path: ArraySlice<Substring>) -> Entry {
        var children = node.children ?? []
        if let component = path.first {
            guard let index = children.firstIndex(where: { $0.name == component && $0.children != nil }) else {
                return node
            }
            children[index] = inserting(entry, into: children[index], through: path.dropFirst())
        } else {
            children.append(entry)
        }
        return Entry(folder: node.name, children: children, modified: node.modified, diskIdentity: node.diskIdentity)
    }

    private func skip(_ path: @autoclosure () -> String, code: Int32) {
        progress.skipped += 1
        issues.record(path(), code: code, home: homePath)
    }

    private struct Item {
        let name: String
        let bytes: Int64? // nil means directory
        let link: Key?
        var modified: Date? = nil
        var identity: DiskIdentity? = nil
    }

    private func date(_ time: timespec) -> Date {
        Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
    }

    private func read(_ fd: Int32, path: String, name: String) throws -> Entry {
        defer { close(fd) }
        try tick(path)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ScanError(path: path, code: errno) }
        guard volumes.contains(info.st_dev) else { return Entry(folder: name, children: []) }
        var children: [Entry] = []
        var folders: [String] = []
        let prefix = path == "/" ? "/" : path + "/"
        // Finish the directory before recursion so all levels share a single bulk buffer.
        let items = try (useBulk ? bulk(fd, path: path) : nil) ?? individual(fd, path: path)
        for (i, item) in items.enumerated() {
            if i % 256 == 0 { try tick(path) }
            guard let bytes = item.bytes else {
                if !progress.inCloud && name == "Library" &&
                    (item.name == "Mobile Documents" || item.name == "CloudStorage") {
                    deferred.append((path, item.name))
                } else {
                    folders.append(item.name)
                }
                continue
            }
            if let link = item.link, !links.insert(link).inserted { continue }
            progress.files += 1
            progress.bytes += bytes
            children.append(Entry(file: item.name, bytes: bytes, modified: item.modified, diskIdentity: item.identity))
            if bytes > 0 && (largest.count < 100 || bytes > largest.last!.bytes) {
                let entry = Entry(file: prefix + item.name, bytes: bytes, modified: item.modified, diskIdentity: item.identity)
                let index = largest.firstIndex { Entry.larger(entry, $0) } ?? largest.endIndex
                largest.insert(entry, at: index)
                if largest.count > 100 { largest.removeLast() }
            }
        }
        for folder in folders {
            let subpath = prefix + folder
            if subpath == "/System/Volumes" || subpath == "/Volumes" { continue }
            try tick(subpath)
            let child = openat(fd, folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { skip(subpath, code: errno); continue }
            do {
                children.append(try read(child, path: subpath, name: folder))
            } catch let error as ScanError {
                skip(error.path, code: error.code)
            }
        }
        try Task.checkCancellation()
        return Entry(folder: name, children: children, modified: date(info.st_mtimespec),
                     diskIdentity: DiskIdentity(device: info.st_dev, inode: info.st_ino))
    }

    // Darwin packs fields in attribute order with 4-byte alignment. With
    // FSOPT_PACK_INVAL_ATTRS the fixed fields through fileID occupy 68 bytes
    // (including a 16-byte ATTR_CMN_MODTIME before the file identifier).
    // Only regular files have the subsequent link count and allocated size.
    // No counters are committed until the entire directory validates.
    private func bulk(_ fd: Int32, path: String) throws -> [Item]? {
        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) |
            attrgroup_t(ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FILEID)
        attrs.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
        var items: [Item] = []
        while true {
            try tick(path)
            let count = getattrlistbulk(fd, &attrs, buffer, capacity, UInt64(FSOPT_PACK_INVAL_ATTRS))
            if count == 0 { return items }
            if count < 0 { return nil }
            var offset = 0
            for _ in 0..<count {
                guard offset <= capacity - 68 else { return nil }
                let p = buffer.advanced(by: offset)
                let length = Int(p.loadUnaligned(as: UInt32.self))
                guard length >= 68, length <= capacity - offset else { return nil }
                offset += length
                let returned = p.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                guard returned.commonattr & attrs.commonattr == attrs.commonattr,
                      p.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 0 else { return nil }
                let kind = p.loadUnaligned(fromByteOffset: 40, as: UInt32.self)
                guard kind == VDIR.rawValue || kind == VREG.rawValue else { continue }
                let volume = p.loadUnaligned(fromByteOffset: 36, as: dev_t.self)
                guard volumes.contains(volume) else { continue }
                let ref = p.loadUnaligned(fromByteOffset: 28, as: attrreference_t.self)
                let start = 28 + Int(ref.attr_dataoffset)
                let end = start + Int(ref.attr_length)
                guard start >= 68, end > start + 1, end <= length,
                      p.load(fromByteOffset: end - 1, as: UInt8.self) == 0 else { return nil }
                let name = String(decoding: UnsafeRawBufferPointer(start: p.advanced(by: start),
                                                                   count: end - 1 - start), as: UTF8.self)
                guard name != ".", name != ".." else { continue }
                if kind == VDIR.rawValue {
                    items.append(Item(name: name, bytes: nil, link: nil))
                } else {
                    guard start >= 80, returned.fileattr & attrs.fileattr == attrs.fileattr else { return nil }
                    let nlink = p.loadUnaligned(fromByteOffset: 68, as: UInt32.self)
                    let bytes = p.loadUnaligned(fromByteOffset: 72, as: Int64.self)
                    let inode = p.loadUnaligned(fromByteOffset: 60, as: ino_t.self)
                    let key = nlink > 1 ? Key(volume: volume, inode: inode) : nil
                    items.append(Item(name: name, bytes: max(bytes, 0), link: key,
                                      modified: date(p.loadUnaligned(fromByteOffset: 44, as: timespec.self)),
                                      identity: DiskIdentity(device: volume, inode: inode)))
                }
            }
        }
    }

    // Never mix readdir and getattrlistbulk on the same open file description.
    private func individual(_ fd: Int32, path: String) throws -> [Item] {
        let fresh = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fresh >= 0 else { throw ScanError(path: path, code: errno) }
        guard let dir = fdopendir(fresh) else {
            let code = errno
            close(fresh)
            throw ScanError(path: path, code: code)
        }
        defer { closedir(dir) }
        var items: [Item] = []
        while true {
            try tick(path)
            errno = 0
            guard let item = readdir(dir) else {
                if errno != 0 {
                    if items.isEmpty { throw ScanError(path: path, code: errno) }
                    skip(path, code: errno)
                }
                return items
            }
            var info = stat()
            let filename = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1024) { ptr -> String? in
                    if ptr[0] == 46 && (ptr[1] == 0 || (ptr[1] == 46 && ptr[2] == 0)) { return nil }
                    guard fstatat(fd, ptr, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                        skip((path == "/" ? "/" : path + "/") + String(cString: ptr), code: errno)
                        return nil
                    }
                    return String(validatingUTF8: ptr)
                }
            }
            guard let filename, volumes.contains(info.st_dev) else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                items.append(Item(name: filename, bytes: nil, link: nil))
            case S_IFREG:
                let link = info.st_nlink > 1 ? Key(volume: info.st_dev, inode: info.st_ino) : nil
                items.append(Item(name: filename, bytes: max(0, Int64(info.st_blocks) * 512), link: link,
                                  modified: date(info.st_mtimespec),
                                  identity: DiskIdentity(device: info.st_dev, inode: info.st_ino)))
            default: continue
            }
        }
    }
}
