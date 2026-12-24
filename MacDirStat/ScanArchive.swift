import Foundation

struct MapInfo: Codable, Identifiable, Sendable {
    let key: UUID
    let path: String
    let title: String
    let time: Date
    let bytes: Int64
    let count: Int
    let skipped: Int
    let pending: [String]
    // 1.4 readers expect a flat list. Old maps have no per-area totals.
    let issues: [String]
    let breakdown: ScanIssues?
    let excludedCloud: Bool?
    let adjusted: Bool?
    var partial: Bool { !pending.isEmpty && excludedCloud != true }
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    var timestamp: String { time.formatted(date: .abbreviated, time: .standard) }

    init(_ scan: RecentScan, key: UUID) {
        self.key = key
        path = scan.id
        title = scan.title
        time = scan.time
        bytes = scan.result.root.bytes
        count = scan.result.root.count
        skipped = scan.result.progress.skipped
        pending = scan.result.pending
        breakdown = scan.result.issues
        excludedCloud = scan.result.excludedCloud
        adjusted = scan.result.adjusted
        issues = Array((breakdown?.samples ?? scan.result.legacyIssues).prefix(50))
    }
}

// Read only small headers on startup. A complete tree is loaded on demand.
// One serial writer prevents a delayed local preview from replacing the final scan.
final class ScanArchive: Sendable {
    static let live = ScanArchive(directory: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MacDirStat/Maps", isDirectory: true))
    private let directory: URL
    private let queue = DispatchQueue(label: "MacDirStat.maps", qos: .utility)
    private let magic = Data("MDSMAP02".utf8)
    private let legacyMagic = Data("MDSMAP01".utf8)
    private let invalid = CocoaError(.fileReadCorruptFile)

    init(directory: URL) { self.directory = directory }
    private func file(_ key: UUID) -> URL {
        directory.appendingPathComponent(key.uuidString + ".mds", isDirectory: false)
    }
    func flush() { queue.sync {} }

    private func header(_ file: URL) throws -> (MapInfo, Int, Bool) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let version = try handle.read(upToCount: 8), version == magic || version == legacyMagic,
              let data = try handle.read(upToCount: 4), data.count == 4 else { throw invalid }
        let length = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian })
        guard length <= 4_194_304, let block = try handle.read(upToCount: length), block.count == length else { throw invalid }
        let info = try JSONDecoder().decode(MapInfo.self, from: block)
        guard info.path.hasPrefix("/"), !info.path.utf8.contains(0),
              !info.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              info.key.uuidString == file.deletingPathExtension().lastPathComponent,
              info.count >= 0, info.bytes >= 0, info.skipped >= 0,
              abs(info.time.timeIntervalSince1970) <= Double(Int64.max) else { throw invalid }
        return (info, length + 12, version == magic)
    }

    func index() -> [MapInfo] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
                        includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { $0.pathExtension == "mds" }.compactMap { try? header($0).0 }
            .sorted { $0.time > $1.time }
    }

    func save(_ info: MapInfo, result: ScanResult, pruning: [MapInfo] = [], done: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])
                let block = try JSONEncoder().encode(info)
                guard block.count <= 4_194_304 else { throw invalid }
                var data = magic
                func number<T: FixedWidthInteger>(_ n: T) {
                    withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) }
                }
                number(UInt32(block.count))
                data.append(block)
                // Negative sizes represent the bitwise complement of a child count.
                func append(_ item: Entry) {
                    number(UInt32(item.name.utf8.count))
                    data.append(contentsOf: item.name.utf8)
                    number(item.children.map { ~Int64($0.count) } ?? item.bytes)
                    // 2.0 stores modification time and the inode captured during enumeration.
                    // A legacy tree refreshed after deletion may still lack this metadata.
                    number((item.modified?.timeIntervalSince1970 ?? .nan).bitPattern)
                    number(item.diskIdentity?.device ?? 0)
                    number(item.diskIdentity?.inode ?? 0)
                    if let children = item.children { for child in children { append(child) } }
                }
                append(result.root)
                number(UInt32(result.largest.count))
                for item in result.largest { append(item) }
                let destination = file(info.key)
                try data.write(to: destination, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                // Never prune a previously valid version before a successful atomic write.
                for old in pruning where old.key != info.key && old.path == info.path {
                    try? FileManager.default.removeItem(at: file(old.key))
                }
                done(nil)
            } catch { done(error.localizedDescription) }
        }
    }

    func remove(_ info: MapInfo, done: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            do { try FileManager.default.removeItem(at: file(info.key)); done(nil) }
            catch let e as CocoaError where e.code == .fileNoSuchFile { done(nil) }
            catch { done(error.localizedDescription) }
        }
    }

    func load(_ info: MapInfo, done: @escaping @Sendable (Result<ScanResult,Error>) -> Void) {
        queue.async { [self] in done(Result { try decode(info) }) }
    }

    func readSnapshot(_ info: MapInfo) async throws -> ScanResult {
        try await withCheckedThrowingContinuation { continuation in
            load(info) { continuation.resume(with: $0) }
        }
    }

    private func decode(_ info: MapInfo) throws -> ScanResult {
        let url = file(info.key)
        let (stored, start, metadata) = try header(url)
        guard stored.path == info.path else { throw invalid }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> ScanResult in
            var offset = start
            var remainingBytes = stored.bytes
            var remainingFiles = stored.count
            var largestBytes = stored.bytes
            let prefix = stored.path == "/" ? "/" : stored.path + "/"
            func number<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
                let width = MemoryLayout<T>.size
                guard offset <= raw.count - width else { throw invalid }
                defer { offset += width }
                return raw.loadUnaligned(fromByteOffset: offset, as: type).littleEndian
            }
            func read(depth: Int, top: Bool = false) throws -> Entry {
                let length = Int(try number(UInt32.self))
                guard depth < 512, length <= 1_048_576, offset <= raw.count - length,
                      let name = String(bytes: raw[offset..<(offset + length)], encoding: .utf8),
                      !name.utf8.contains(0) else { throw invalid }
                offset += length
                if depth > 0 && (name.isEmpty || name == "." || name == ".." || name.contains("/")) { throw invalid }
                let value = try number(Int64.self)
                var modified: Date?
                var identity: DiskIdentity?
                if metadata {
                    let seconds = Double(bitPattern: try number(UInt64.self))
                    let device = try number(Int32.self)
                    let inode = try number(UInt64.self)
                    if seconds.isNaN {
                        // Missing metadata is encoded as one sentinel, including when
                        // a legacy scan is saved again after a confirmed removal.
                        guard device == 0, inode == 0 else { throw invalid }
                    } else {
                        guard abs(seconds) <= Double(Int64.max) else { throw invalid }
                        modified = Date(timeIntervalSince1970: seconds)
                        if inode != 0 { identity = DiskIdentity(device: device, inode: inode) }
                    }
                }
                if top {
                    guard value > 0, value <= largestBytes, name.hasPrefix(prefix) else { throw invalid }
                    largestBytes -= value
                    return Entry(file: name, bytes: value, modified: modified, diskIdentity: identity)
                }
                if value >= 0 {
                    guard remainingFiles > 0, value <= remainingBytes else { throw invalid }
                    remainingFiles -= 1
                    remainingBytes -= value
                    return Entry(file: name, bytes: value, modified: modified, diskIdentity: identity)
                }
                let count = Int(~value)
                guard count <= (raw.count - offset) / (metadata ? 32 : 12) else { throw invalid }
                var children: [Entry] = []
                for _ in 0..<count { children.append(try read(depth: depth + 1)) }
                return Entry(folder: name, children: children, modified: modified, diskIdentity: identity)
            }
            let root = try read(depth: 0)
            let n = try number(UInt32.self)
            guard n <= 100, Int(n) <= stored.count, root.children != nil,
                  remainingFiles == 0, remainingBytes == 0 else { throw invalid }
            // The serialized top list is a second copy, not a second source of
            // truth. Validate against the stored tree without touching live files.
            var largest: [Entry] = []
            var paths = Set<String>()
            for _ in 0..<n {
                let item = try read(depth: 0, top: true)
                guard paths.insert(item.name).inserted else { throw invalid }
                var match = root
                let path = item.name.dropFirst(prefix.count)
                for part in path.split(separator: "/", omittingEmptySubsequences: false) {
                    guard let next = match.children?.first(where: { $0.name == part }) else { throw invalid }
                    match = next
                }
                guard match.children == nil, item.bytes == match.bytes, item.modified == match.modified,
                      item.diskIdentity == match.diskIdentity else { throw invalid }
                largest.append(item)
            }
            guard offset == raw.count else { throw invalid }
            let progress = ScanProgress(files: root.count, bytes: root.bytes, skipped: stored.skipped, folder: stored.path)
            return ScanResult(root: root, progress: progress, issues: stored.breakdown, legacyIssues: stored.breakdown == nil ? stored.issues : [], largest: largest,
                              pending: stored.pending, excludedCloud: stored.excludedCloud ?? false,
                              adjusted: stored.adjusted ?? false)
        }
    }
}
