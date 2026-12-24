import SwiftUI

struct RecentList: View {
    @ObservedObject var model: Model
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(compact ? "Недавние карты" : "История сканирований")
                    .font(compact ? .title2.bold() : .largeTitle.bold())
                Spacer()
                if compact && model.maps.count > 3 {
                    Button("Все карты") { model.section = .history }.buttonStyle(.link)
                }
            }
            if !compact {
                Text("Снимки хранятся на этом Mac. Круглая стрелка обновит карту, а крестик удалит только снимок.")
                    .foregroundStyle(.secondary)
            }
            if model.maps.isEmpty {
                HStack(spacing: 14) {
                    Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(.secondary)
                    Text("После сканирования карта появится здесь и останется доступна после перезапуска.")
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
                            Text(running ? "Проверка облачных папок…" : "Без облачных папок").foregroundStyle(.orange).font(.caption)
                        } else if scan.skipped > 0 {
                            Text("Пропущено: \(scan.skipped)").foregroundStyle(scan.breakdown?.onlySystem == true ? Color.secondary : Color.orange).font(.caption)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(sizeText(scan.bytes)).fontWeight(.medium).monospacedDigit()
                        Text(scan.timestamp).font(.caption).foregroundStyle(.secondary)
                    }.fixedSize()
                }.lineLimit(1).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Открыть карту\n" + scan.id)
            Button("Обновить карту", systemImage: "arrow.clockwise") { model.scan(scan.url) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(running).help("Сканировать заново")
            Button("Удалить снимок", systemImage: "xmark") { model.forgetMap(scan) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                .help(running ? "Прервать проверку и удалить карту" : "Удалить только карту, сохранив файлы")
        }.padding(.horizontal, 18).padding(.vertical, 12)
    }
}
