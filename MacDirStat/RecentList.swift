import SwiftUI

struct RecentList: View {
    @ObservedObject var model: Model
    let compact: Bool
    @State private var comparison: MapInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(compact ? L("Недавние карты", "Recent maps") : L("История сканирований", "Scan history"))
                    .font(compact ? .title2.bold() : .largeTitle.bold())
                Spacer()
                if compact && model.maps.count > 3 {
                    Button(L("Все карты", "All maps")) { model.section = .history }.buttonStyle(.link)
                }
            }
            if !compact {
                Text(L("На этом Mac хранится до пяти завершённых снимков каждой папки. Для сравнения обнови одну и ту же карту дважды с одинаковыми настройками облака.",
                       "This Mac keeps up to five completed snapshots per location. Compare two scans of the same location with matching cloud settings."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.maps.isEmpty {
                HStack(spacing: 14) {
                    Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(.secondary)
                    Text(L("После сканирования карта появится здесь и останется доступна после перезапуска.",
                           "Your scanned maps will appear here and stay available after restarting."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }.padding(20).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(model.maps.prefix(compact ? 3 : model.maps.count)) { scan in
                        if scan.id != model.maps.first?.id { Divider().padding(.leading, 60) }
                        row(scan)
                    }
                }
                .background(.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
            }
        }
        .sheet(item: $comparison) { scan in
            HistoryComparison(model: model, location: scan)
        }
    }

    private func row(_ scan: MapInfo) -> some View {
        let running = model.previewVisible && model.source?.path == scan.id
        return HStack(spacing: 14) {
            Button { model.openMap(scan) } label: {
                HStack(spacing: 12) {
                    Image(systemName: scan.id == "/" ? "internaldrive.fill" : "folder.fill")
                        .foregroundStyle(.blue.gradient).font(.title2).frame(width: 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(scan.title).font(.headline).truncationMode(.middle)
                        Text(scan.id).font(.callout).truncationMode(.middle).foregroundStyle(.secondary)
                        if !scan.pending.isEmpty {
                            Text(running ? L("Проверка облачных папок…", "Scanning cloud folders…") :
                                    L("Без облачных папок", "Cloud folders excluded")).foregroundStyle(.orange).font(.caption)
                        }
                        if scan.adjusted == true {
                            Text(L("Обновлено после удаления", "Updated after removal"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if scan.skipped > 0 {
                            Text(L("Пропущено", "Skipped") + " · " + scan.skipped.formatted())
                                .foregroundStyle(scan.breakdown?.onlySystem == true ? Color.secondary : Color.orange).font(.caption)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(sizeText(scan.bytes)).fontWeight(.medium).monospacedDigit()
                        Text(scan.timestamp).font(.caption).foregroundStyle(.secondary)
                    }.fixedSize()
                }.lineLimit(1).contentShape(Rectangle())
            }.buttonStyle(.plain).help(L("Открыть карту", "Open map") + "\n" + scan.id)
            if !compact {
                let versions = model.snapshots.filter { $0.id == scan.id && !$0.partial }
                let eligible = versions.filter { item in versions.contains { $0.key != item.key &&
                    ($0.excludedCloud == true) == (item.excludedCloud == true) } }
                Button(L("Сравнить", "Compare")) { comparison = scan }
                    .disabled(eligible.isEmpty)
                    .help(L("Сравнить два завершённых снимка одной папки", "Compare two completed snapshots of the same folder"))
            }
            Button(L("Обновить карту", "Refresh map"), systemImage: "arrow.clockwise") { model.scan(scan.url) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(running).help(L("Сканировать заново", "Rescan"))
            Button(L("Удалить снимок", "Remove snapshot"), systemImage: "xmark") { model.forgetMap(scan) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                .help(running ? L("Прервать проверку и удалить снимок", "Stop scan and remove snapshot") :
                        L("Удалить только последний снимок, сохранив файлы", "Remove the latest snapshot only. Files are kept."))
        }.padding(.horizontal, 18).padding(.vertical, 12)
    }
}
