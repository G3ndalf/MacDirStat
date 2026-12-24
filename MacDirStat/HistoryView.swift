import SwiftUI

struct HistoryView: View {
    @ObservedObject var model: Model
    var body: some View {
        ScrollView { RecentList(model: model, compact: false).padding(28) }
    }
}

struct HistoryComparison: View {
    @ObservedObject var model: Model
    let location: MapInfo
    @Environment(\.dismiss) private var dismiss
    @State private var oldKey: UUID?
    @State private var newKey: UUID?
    @State private var chain: [HistoryDiff] = []
    @State private var rows: [HistoryDiff] = []
    @State private var loading = false
    @State private var failure: String?
    @State private var changedOnly = true

    private var versions: [MapInfo] {
        model.snapshots.filter { $0.path == location.path && !$0.partial }
    }
    private func candidates(for newer: MapInfo) -> [MapInfo] {
        Array(versions.drop { $0.key != newer.key }.dropFirst().filter {
            ($0.excludedCloud == true) == (newer.excludedCloud == true)
        })
    }
    private var newerOptions: [MapInfo] { versions.filter { !candidates(for: $0).isEmpty } }
    private var newer: MapInfo? { newerOptions.first { $0.key == newKey } ?? newerOptions.first }
    private var olderOptions: [MapInfo] { newer.map { candidates(for: $0) } ?? [] }
    private var older: MapInfo? { olderOptions.first { $0.key == oldKey } ?? olderOptions.first }
    private var comparisonID: String { (older?.key.uuidString ?? "") + (newer?.key.uuidString ?? "") }
    private var displayed: [HistoryDiff] {
        changedOnly ? rows.filter { $0.delta != 0 || $0.before == nil || $0.after == nil } : rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("Изменения на диске", "Storage changes")).font(.title.bold())
                Spacer()
                Button(L("Готово", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text(location.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if let older, let newer {
                HStack {
                    picker(L("Было", "Earlier"), options: olderOptions, selection: older.key) { oldKey = $0 }
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    picker(L("Стало", "Later"), options: newerOptions, selection: newer.key) { newKey = $0 }
                }
                if older.skipped > 0 || newer.skipped > 0 || older.adjusted == true || newer.adjusted == true {
                    Label(L("Есть пропуски или правки после удаления. Разница размеров может отличаться от изменения свободного места.",
                            "Skipped paths or removal adjustments may affect the comparison. The size change may differ from free space."),
                          systemImage: "info.circle").foregroundStyle(.secondary).font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if older.excludedCloud == true {
                    Label(L("Облачные папки исключены", "Cloud folders excluded"), systemImage: "icloud.slash")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Spacer()
                } else if let current = chain.last {
                    HStack {
                        Button { chain.removeLast() } label: { Image(systemName: "chevron.left") }
                            .disabled(chain.count < 2).help(L("На уровень выше", "Go up"))
                        Text(current.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        delta(current.delta)
                        Spacer()
                        Toggle(L("Только изменения", "Changes only"), isOn: $changedOnly).toggleStyle(.checkbox)
                    }
                    changesTable
                } else {
                    ProgressView(L("Сравниваю снимки…", "Comparing snapshots…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                Text(L("Нужны два завершённых снимка с одинаковыми настройками облака.",
                       "Select two completed snapshots with matching cloud settings."))
                Spacer()
            }
        }
        .padding(24).frame(width: 740, height: 515)
        .task(id: comparisonID) { await loadComparison() }
        .task(id: [comparisonID] + chain.map(\.name)) {
            rows.removeAll()
            guard let current = chain.last else { return }
            loading = true
            let result = await Task.detached(priority: .userInitiated) { current.changes() }.value
            guard !Task.isCancelled else { return }
            rows = result
            loading = false
        }
    }

    private func picker(_ title: String, options: [MapInfo], selection: UUID, set: @escaping (UUID) -> Void) -> some View {
        Picker(title, selection: Binding(get: { selection }, set: set)) {
            ForEach(options, id: \.key) { info in
                Text(info.timestamp + " · " + sizeText(info.bytes)).tag(info.key)
            }
        }.frame(maxWidth: .infinity)
    }

    @MainActor private func loadComparison() async {
        chain = []
        failure = nil
        guard let older, let newer else { return }
        do {
            let previous = try await model.version(older)
            try Task.checkCancellation()
            let next = try await model.version(newer)
            try Task.checkCancellation()
            chain = [HistoryDiff(name: location.title, before: previous.root, after: next.root)]
        } catch {
            if !Task.isCancelled {
                failure = L("Не удалось прочитать один из снимков.", "Could not read one of the snapshots.")
            }
        }
    }

    private func delta(_ bytes: Int64) -> some View {
        let prefix = bytes > 0 ? "+" : (bytes < 0 ? "−" : "")
        return Text(prefix + sizeText(abs(bytes))).monospacedDigit().fontWeight(.semibold)
            .foregroundStyle(bytes > 0 ? Color.orange : bytes < 0 ? Color.green : Color.secondary)
    }

    private var changesTable: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Объект", "Item"))
                Spacer()
                Text(L("Было", "Earlier")).frame(width: 90, alignment: .trailing)
                Text(L("Стало", "Later")).frame(width: 90, alignment: .trailing)
                Text(L("Разница", "Change")).frame(width: 105, alignment: .trailing)
                Color.clear.frame(width: 12, height: 1)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 8)
            Divider()
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayed.isEmpty {
                ContentUnavailableView(L("Размеры не изменились", "No size changes"), systemImage: "equal.circle",
                                       description: Text(L("Отключи фильтр, чтобы посмотреть вложенные папки.",
                                                           "Turn off the filter to browse subfolders.")))
            } else {
                List(displayed) { item in
                    HStack {
                        Image(systemName: item.folder ? "folder.fill" : "doc")
                            .foregroundStyle(item.folder ? Color.blue : Color.secondary)
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(item.before.map { sizeText($0.bytes) } ?? "—").frame(width: 90, alignment: .trailing)
                        Text(item.after.map { sizeText($0.bytes) } ?? "—").frame(width: 90, alignment: .trailing)
                        delta(item.delta).frame(width: 105, alignment: .trailing)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary).opacity(item.folder ? 1 : 0).frame(width: 12)
                    }.monospacedDigit().padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .onTapGesture { if item.folder { chain.append(item) } }
                        .help(item.name)
                }.listStyle(.plain)
            }
        }.background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}
