import SwiftUI
import AppKit

struct ScanIssuesView: View {
    @ObservedObject var model: Model
    @ObservedObject var access: DiskAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Пропущено: \(model.result?.progress.skipped ?? 0)").font(.title.bold())
                Spacer()
                if let info = model.maps.first(where: { $0.id == model.source?.path }) {
                    Text(info.timestamp).foregroundStyle(.secondary)
                }
            }
            Text("Размеры на карте учитывают только доступные данные. Даже с полным доступом к диску некоторые служебные папки остаются закрыты.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let report = model.result?.issues {
                        summary(report)
                        ForEach(ScanIssues.Area.allCases, id: \.self) { area in
                            if let bucket = report.areas[area] {
                                DisclosureGroup {
                                    if bucket.count > bucket.examples.count {
                                        Text("Показано первых записей: \(bucket.examples.count) из \(bucket.count)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    paths(bucket.examples)
                                } label: {
                                    HStack {
                                        Text(area.title).fontWeight(.medium)
                                        Spacer()
                                        Text(bucket.count.formatted()).monospacedDigit()
                                    }.contentShape(Rectangle())
                                }
                                Divider()
                            }
                        }
                    } else {
                        Text("Карта версии 1.4 содержит только первые 50 записей или меньше. Запусти сканирование заново, чтобы увидеть статистику по разделам.")
                            .foregroundStyle(.secondary)
                        paths(model.result?.legacyIssues ?? [])
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                Text("Если пропущены личные папки, проверь разрешение для запущенной копии. После смены прав перезапусти приложение и обнови карту.")
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                } label: {
                    Label(Bundle.main.bundleURL.path, systemImage: "magnifyingglass")
                        .lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.link).help("Показать эту копию в Finder")
            }.font(.callout)
            HStack {
                Button("Настройки доступа…") { access.openSettings() }
                Spacer()
                Button("Сканировать заново") {
                    guard let url = model.source else { return }
                    model.showIssues = false
                    model.scan(url)
                }.disabled(model.source == nil || model.progress != nil)
                Button("Готово") { model.showIssues = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 650, height: 525)
    }

    private func paths(_ lines: [String]) -> some View {
        Text(lines.joined(separator: "\n\n"))
            .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
    }

    @ViewBuilder private func summary(_ report: ScanIssues) -> some View {
        if report.onlySystem {
            Label("Все отказы в этом проходе относятся к системным путям и общей библиотеке.",
                  systemImage: "info.circle").foregroundStyle(.secondary)
        }
        if report.denied > 0 {
            Text("EACCES · \(report.denied) — недостаточно прав у текущего пользователя.")
        }
        if report.restricted > 0 {
            Text("EPERM · \(report.restricted) — macOS запретила операцию. По этому коду нельзя определить, выдан ли полный доступ к диску.")
        }
        Divider()
    }
}
