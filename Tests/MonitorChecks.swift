import Foundation

@main
struct MonitorChecks {
    static func main() async throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        let now = SpaceSample(time: t, total: 120, free: 8)
        let day = t.addingTimeInterval(-86_400)
        let yesterday = SpaceSample(time: day, total: 120, free: 19)
        let wrongDisk = SpaceSample(time: day, total: 200, free: 60)
        let stale = SpaceSample(time: day.addingTimeInterval(-1801), total: 120, free: 22)
        precondition(now.dailyChange(history: [now, stale, wrongDisk]) == nil)
        precondition(now.dailyChange(history: [stale, yesterday, now]) == 11)
        precondition(now.shouldWarn(limit: 10, lastWarning: nil))
        precondition(!now.shouldWarn(limit: 8, lastWarning: nil))
        precondition(!now.shouldWarn(limit: 10, lastWarning: t.addingTimeInterval(-100)))
        precondition(now.shouldWarn(limit: 10, lastWarning: day))

        precondition(PublishedVersion("v2.0") == PublishedVersion("2.0.0"))
        precondition(PublishedVersion("v2.10")! > PublishedVersion("v2.9.9")!)
        for invalid in ["", "v2", "2..1", "2.0-beta", "2.-1", "2.0/other", "2.0.1.0"] {
            precondition(PublishedVersion(invalid) == nil)
        }
        let name = "MacDirStat-2.1.dmg"
        let url = URL(string: PublicRelease.project + "/releases/download/v2.1/" + name)!
        let digest = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let asset = PublicRelease.Asset(name: name, browser_download_url: url, size: 3, digest: digest)
        let release = PublicRelease(tag_name: "v2.1", prerelease: false, draft: false, assets: [asset])
        precondition(release.newer(than: "2.0") && !release.newer(than: "2.1"))
        precondition(release.installer?.name == name)
        precondition(PublicRelease.verify(Data("abc".utf8), for: asset))
        precondition(!PublicRelease.verify(Data("abd".utf8), for: asset))
        let mismatched = PublicRelease.Asset(name: name, browser_download_url: URL(string: "https://example.org/" + name)!, size: 3, digest: digest)
        let unverified = PublicRelease.Asset(name: name, browser_download_url: url, size: 3, digest: nil)
        let bad = PublicRelease(tag_name: "v2.1", prerelease: false, draft: false, assets: [unverified, mismatched])
        let beta = PublicRelease(tag_name: "v2.1", prerelease: true, draft: false, assets: [asset])
        precondition(bad.installer == nil && beta.installer == nil && !beta.newer(than: "1.5"))
        precondition(L("Привет", "Hello") == (appEnglish ? "Hello" : "Привет"))
    }
}
