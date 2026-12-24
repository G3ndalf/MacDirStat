import AppKit
import CryptoKit
import SwiftUI

struct PublishedVersion: Comparable {
    let parts: [Int]
    init?(_ name: String) {
        let version = name.hasPrefix("v") ? String(name.dropFirst()) : name
        let fields = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count),
              fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && Int($0) != nil }) else { return nil }
        parts = fields.compactMap { Int($0) } + (fields.count == 2 ? [0] : [])
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct PublicRelease: Decodable, Sendable {
    struct Asset: Decodable, Sendable {
        let name: String
        let browser_download_url: URL
        let size: Int64
        let digest: String?
    }

    static let project = "https://github.com/G3ndalf/MacDirStat"
    static let releasesURL = URL(string: project + "/releases")!
    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]

    func newer(than version: String) -> Bool {
        guard !draft, !prerelease, let release = PublishedVersion(tag_name), let installed = PublishedVersion(version)
        else { return false }
        return release > installed
    }

    var installer: Asset? {
        guard !draft, !prerelease, tag_name.first == "v", PublishedVersion(tag_name) != nil else { return nil }
        let name = "MacDirStat-\(tag_name.dropFirst()).dmg"
        let path = Self.project + "/releases/download/" + tag_name + "/" + name
        return assets.first { item in
            guard item.name == name, item.browser_download_url.absoluteString == path,
                  item.size > 0, item.size < 256_000_000, let digest = item.digest,
                  digest.hasPrefix("sha256:"), digest.utf8.count == 71 else { return false }
            return digest.dropFirst(7).allSatisfy(\.isHexDigit)
        }
    }

    static func verify(_ data: Data, for asset: Asset) -> Bool {
        guard data.count == asset.size else { return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return asset.digest?.lowercased() == "sha256:" + hash
    }

    func download() async throws -> URL {
        guard let asset = installer else { throw URLError(.badServerResponse) }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (temp, response) = try await session.download(from: asset.browser_download_url)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let source = response.url, source.scheme == "https",
              let host = source.host, host == "github.com" || host.hasSuffix(".githubusercontent.com"),
              try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(asset.size),
              Self.verify(try Data(contentsOf: temp, options: .mappedIfSafe), for: asset)
        else { throw URLError(.cannotDecodeContentData) }
        try Task.checkCancellation()
        // Never install or launch code silently. The user opens the DMG in Finder.
        let fm = FileManager.default
        let cache = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("local.macdirstat.MacDirStat/Updates", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let destination = cache.appendingPathComponent(asset.name)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else { try fm.moveItem(at: temp, to: destination) }
        return destination
    }
}

@MainActor
final class UpdateCenter: ObservableObject {
    @Published private(set) var available: PublicRelease?
    @Published private(set) var downloaded: URL?
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    var installed: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0" }
    private let defaults = UserDefaults.standard

    func check(automatic: Bool = false) async {
        guard !busy else { return }
        if automatic {
            guard defaults.bool(forKey: "checkGitHub"),
                  Date().timeIntervalSince1970 - defaults.double(forKey: "lastReleaseCheck") >= 86400 else { return }
        }
        busy = true
        defer { busy = false }
        status = L("Проверяю GitHub…", "Checking GitHub…")
        defaults.set(Date().timeIntervalSince1970, forKey: "lastReleaseCheck")
        do {
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let url = URL(string: "https://api.github.com/repos/G3ndalf/MacDirStat/releases/latest")!
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.setValue("MacDirStat/" + installed, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let result = try JSONDecoder().decode(PublicRelease.self, from: data)
            guard PublishedVersion(result.tag_name) != nil else { throw URLError(.cannotParseResponse) }
            available = result.newer(than: installed) ? result : nil
            downloaded = nil
            guard let release = available else {
                status = L("Установлена последняя версия.", "You’re up to date.")
                return
            }
            status = L("Доступна версия \(release.tag_name).", "\(release.tag_name) is available.")
            if release.installer == nil {
                status += L(" Проверь состав релиза на GitHub.", " Check the assets on GitHub.")
            } else if automatic && defaults.bool(forKey: "autoFetchDMG") && defaults.bool(forKey: "checkGitHub") {
                await fetch(release)
            }
        } catch { status = L("Не удалось проверить обновления. ", "Update check failed. ") + error.localizedDescription }
    }

    func download() async {
        guard !busy, let release = available, release.installer != nil else { return }
        busy = true
        defer { busy = false }
        await fetch(release)
    }
    private func fetch(_ release: PublicRelease) async {
        status = L("Загружаю образ и проверяю SHA-256…", "Downloading and verifying SHA-256…")
        do {
            downloaded = try await release.download()
            status = L("Образ \(release.tag_name) проверен. Для установки открой его в Finder.",
                       "\(release.tag_name) verified. Open the disk image in Finder to install.")
        } catch {
            status = L("Не удалось загрузить или проверить образ. ", "Couldn’t download or verify the installer. ") + error.localizedDescription
        }
    }
}
