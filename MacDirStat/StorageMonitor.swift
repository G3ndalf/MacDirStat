import SwiftUI
import AppKit
import UserNotifications

struct SpaceSample: Codable, Equatable, Sendable {
    let time: Date
    let total: Int64
    let free: Int64
    var used: Int64 { max(0, total - free) }

    static func read(_ volume: URL, now: Date = Date()) -> Self? {
        guard let data = try? volume.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let size = data.volumeTotalCapacity, size > 0, let available = data.volumeAvailableCapacity,
              available >= 0, available <= size else { return nil }
        return SpaceSample(time: now, total: Int64(size), free: Int64(available))
    }

    func dailyChange(history: [Self]) -> Int64? {
        let target = time.addingTimeInterval(-86_400)
        let close = history.filter { $0.total == total && abs($0.time.timeIntervalSince(target)) <= 1800 }
        guard let prior = close.min(by: { abs($0.time.timeIntervalSince(target)) < abs($1.time.timeIntervalSince(target)) })
        else { return nil }
        return used - prior.used
    }

    func shouldWarn(limit: Int64, lastWarning: Date?) -> Bool {
        free < limit && (lastWarning.map { time.timeIntervalSince($0) >= 86400 } ?? true)
    }
}

@MainActor
final class StorageMonitor: ObservableObject {
    static let root = URL(fileURLWithPath: "/", isDirectory: true)
    @Published private(set) var current: SpaceSample?
    @Published private(set) var change: Int64?
    @Published var warning: String?
    private var requesting = false
    private let defaults = UserDefaults.standard
    private let key = "diskUsageSamples.v1"
    private let lastWarning = "lastLowSpaceWarning"

    private var polling: Task<Void, Never>?

    func start(updates: UpdateCenter) {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refresh()
                Task { await updates.check(automatic: true) }
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    func refresh() {
        guard let now = SpaceSample.read(Self.root) else { current = nil; change = nil; return }
        var records = (try? JSONDecoder().decode([SpaceSample].self, from: defaults.data(forKey: key) ?? Data())) ?? []
        records = records.filter { let age = now.time.timeIntervalSince($0.time); return age >= 0 && age < 172800 }
        if let latest = records.last, now.time.timeIntervalSince(latest.time) < 280 { /* preserve the interval */ }
        else {
            records.append(now)
            defaults.set(try? JSONEncoder().encode(Array(records.suffix(620))), forKey: key)
        }
        change = now.dailyChange(history: records)
        current = now
        let limit = Int64(max(1, defaults.object(forKey: "lowSpaceGB") as? Int ?? 10)) * 1_000_000_000
        guard defaults.bool(forKey: "lowSpaceAlerts"), !requesting,
              now.shouldWarn(limit: limit, lastWarning: defaults.object(forKey: lastWarning) as? Date)
        else { return }
        let content = UNMutableNotificationContent()
        content.title = L("Заканчивается место на диске", "Low disk space")
        content.body = L("Свободно \(sizeText(now.free)). Проверь крупные файлы.", "\(sizeText(now.free)) available. Check your large files.")
        requesting = true
        Task {
            defer { requesting = false }
            do {
                try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "macdirstat.low", content: content, trigger: nil))
                defaults.set(now.time, forKey: lastWarning)
            } catch { warning = error.localizedDescription }
        }
    }

    func enableAlerts() async -> Bool {
        do {
            let yes = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            warning = yes ? nil : L("Разреши уведомления MacDirStat в системных настройках.", "Allow MacDirStat notifications in System Settings.")
            return yes
        } catch { warning = error.localizedDescription; return false }
    }

    var deltaLabel: String {
        guard let change else { return L("Сравнение появится через сутки наблюдений", "A daily comparison needs two readings 24 hours apart") }
        let value = (change > 0 ? "+" : change < 0 ? "−" : "") + sizeText(abs(change))
        return L("За сутки  \(value)", "24h change  \(value)")
    }
}

struct MonitorPanel: View {
    @ObservedObject var monitor: StorageMonitor
    @ObservedObject var model: Model
    @Environment(\.openWindow) private var openWindow

    private func reveal() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("MacDirStat", systemImage: "internaldrive.fill").font(.headline)
            if let sample = monitor.current {
                Text(L("Свободно \(sizeText(sample.free))", "\(sizeText(sample.free)) free")).font(.title2.bold())
                ProgressView(value: Double(sample.used), total: Double(sample.total))
                Text(L("Занято \(sizeText(sample.used)) из \(sizeText(sample.total))", "\(sizeText(sample.used)) of \(sizeText(sample.total)) used")).monospacedDigit()
                Text(monitor.deltaLabel).font(.caption).foregroundStyle(.secondary)
            } else { Text(L("Данные недоступны", "Storage unavailable")) }
            Button(L("Сканировать диск", "Scan disk")) {
                reveal()
                model.scan(StorageMonitor.root)
            }.disabled(model.progress != nil || model.loadingMap || model.refreshing || NSApp.modalWindow != nil || NSApp.windows.contains { $0.attachedSheet != nil })
                .buttonStyle(.borderedProminent)
            Divider()
            HStack {
                Button(L("Открыть", "Open")) { reveal() }
                Spacer()
                Button(L("Выйти", "Quit")) { NSApp.terminate(nil) }
            }
        }.padding(16).frame(width: 310).onAppear { monitor.refresh() }
            .environment(\.locale, Locale(identifier: appEnglish ? "en" : "ru"))
    }
}
