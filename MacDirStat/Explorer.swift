import SwiftUI

private let palette: [Color] = [
    Color(red: 0.09, green: 0.39, blue: 0.86), Color(red: 0.04, green: 0.59, blue: 0.57),
    Color(red: 0.48, green: 0.30, blue: 0.83), Color(red: 0.91, green: 0.40, blue: 0.13),
    Color(red: 0.79, green: 0.23, blue: 0.45), Color(red: 0.15, green: 0.54, blue: 0.75),
    Color(red: 0.33, green: 0.42, blue: 0.62), Color(red: 0.27, green: 0.58, blue: 0.28)
]

private func tileColor(_ index: Int) -> Color { palette[index % palette.count] }

struct Explorer: View {
    @ObservedObject var model: Model
    let level: Level

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if model.stack.count > 4 {
                            Menu("…") {
                                ForEach(model.stack.dropLast(4)) { ancestor in
                                    Button(ancestor.title) { model.jump(model.stack.firstIndex { $0.id == ancestor.id } ?? 0) }
                                }
                            }.fixedSize()
                        }
                        ForEach(model.stack.suffix(4)) { ancestor in
                            if ancestor.id != level.id {
                                Button(ancestor.title) { model.jump(model.stack.firstIndex { $0.id == ancestor.id } ?? 0) }
                                    .buttonStyle(.link)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text(ancestor.title).font(.title2.bold())
                            }
                        }
                    }.lineLimit(1).truncationMode(.middle)
                    Text(level.absolute ? "До 100 самых крупных файлов во всей области сканирования" :
                            "Файлов: \(level.count.formatted())   ·   Объектов на этом уровне: \(level.entries.count.formatted())")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(sizeText(level.bytes)).font(.system(size: 30, weight: .semibold, design: .rounded))
                    if let scan = model.recent.first(where: { $0.id == model.source?.path }) {
                        Text(scan.timestamp).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(.horizontal, 22).padding(.vertical, 16)
            if let warning = PathWarning.at(model.selected.map(level.path) ?? level.url) {
                Label(warning.message, systemImage: "exclamationmark.shield.fill")
                    .font(.callout.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.vertical, 8).background(Color.orange.opacity(0.16))
            }
            HStack(spacing: 0) {
                if level.entries.isEmpty {
                    ContentUnavailableView("Здесь нет файлов", systemImage: "folder")
                } else {
                    rows.frame(minWidth: 300, idealWidth: 322, maxWidth: 348)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
                        .padding(.leading, 12).padding(.vertical, 10)
                    if level.bytes == 0 {
                        ContentUnavailableView("Нет занятого места", systemImage: "square.grid.2x2")
                    } else {
                        map.padding(10)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer.frostedPanel(18).padding(.horizontal, 12).padding(.bottom, 10)
        }
    }

    private var rows: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(level.entries.indices, id: \.self) { i in
                        let entry = level.entries[i]
                        let warning = PathWarning.at(level.path(entry))
                        let active = model.selected === entry || model.hover === entry
                        Button { model.open(entry) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: entry.children == nil ? "doc.fill" : "folder.fill")
                                    .font(.title3).foregroundStyle(tileColor(i)).frame(width: 23)
                                VStack(spacing: 6) {
                                    HStack {
                                        Text(level.absolute ? level.path(entry).lastPathComponent : entry.name)
                                            .fontWeight(.medium).truncationMode(.middle).lineLimit(1)
                                        if let warning {
                                            Image(systemName: "exclamationmark.shield.fill")
                                                .foregroundStyle(.orange).help(warning.message)
                                                .accessibilityLabel(warning.rawValue)
                                        }
                                        Spacer(minLength: 3)
                                        Text(sizeText(entry.bytes)).monospacedDigit().foregroundStyle(.secondary)
                                            .fixedSize()
                                    }
                                    HStack(spacing: 9) {
                                        GeometryReader { geo in
                                            Capsule().fill(.quaternary)
                                            Capsule().fill(tileColor(i)).frame(width: geo.size.width * Double(entry.bytes) / Double(max(1, level.bytes)))
                                        }.frame(height: 4)
                                        Text(shareText(entry.bytes, of: level.bytes))
                                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                if entry.children != nil {
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }
                            }.padding(.horizontal, 11).frame(height: 52)
                            .background(active ? tileColor(i).opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(entry.id)
                        .onHover { inside in hover(entry, inside) }
                        .contextMenu { ItemActions(model: model, level: level, entry: entry) }
                        .help(level.path(entry).path + (warning.map { "\n" + $0.message } ?? ""))
                    }
                }.padding(8)
            }.onChange(of: model.selected?.id, initial: true) { _, id in
                if let id { reader.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func hover(_ entry: Entry, _ inside: Bool) {
        if inside { model.hover = entry }
        else if model.hover === entry { model.hover = nil }
    }

    private var map: some View {
        let entries = level.items
        return GeometryReader { geo in
            let tiles = Treemap.layout(entries.map(\.bytes), in: CGRect(origin: .zero, size: geo.size))
            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    let entry = entries[tile.id]
                    let group = entry !== level.entries[tile.id]
                    if tile.frame.width > 5 && tile.frame.height > 5 {
                        tileButton(entry, tile: tile, group: group)
                    }
                }
            }.frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    private func tileButton(_ entry: Entry, tile: Tile, group: Bool) -> some View {
        let box = tile.frame.insetBy(dx: 2, dy: 2)
        let url = level.path(entry)
        let warning = group ? nil : PathWarning.at(url)
        let title = group ? entry.name : url.lastPathComponent
        return Button { model.open(entry, group: group) } label: {
            MapCell(title: title, entry: entry, isGroup: group, total: level.bytes,
                    color: group ? .gray : tileColor(tile.id), size: box.size,
                    active: model.hover === entry || model.selected === entry, warning: warning)
        }
        .buttonStyle(.plain)
        .onHover { inside in if !group { hover(entry, inside) } }
        .help((group ? entry.name : url.path) + " · " + sizeText(entry.bytes) + (warning.map { "\n" + $0.message } ?? ""))
        .contextMenu { if !group { ItemActions(model: model, level: level, entry: entry) } }
        .position(x: box.midX, y: box.midY)
    }

    private var footer: some View {
        let target = model.selected
        let trail = FileTrail(url: target.map(level.path) ?? level.url, isFile: target != nil)
        return HStack(spacing: 14) {
            if let skipped = model.result?.progress.skipped, skipped > 0 {
                let systemOnly = model.result?.issues?.onlySystem == true
                Button { model.showIssues = true } label: {
                    Label("Пропущено: \(skipped)", systemImage: systemOnly ? "info.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(systemOnly ? Color.secondary : Color.orange)
                }.buttonStyle(.plain).help("Открыть отчёт о пропусках")
            }
            PathBar(model: model, trail: trail)
                .frame(maxWidth: .infinity)
            if model.selected != nil {
                Button("Снять выделение", systemImage: "xmark.circle.fill") { model.selected = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            Button { model.reveal(model.selected) } label: {
                Label("Показать в Finder", systemImage: "magnifyingglass")
            }
        }.padding(.horizontal, 16).frame(height: 47)
    }
}

