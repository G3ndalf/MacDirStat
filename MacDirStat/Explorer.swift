import SwiftUI
import AppKit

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
    @StateObject private var preview = FilePreview()
    @State private var searching = false
    @State private var selecting = false
    @State private var checked: [String: Entry] = [:]
    @State private var anchor: Int?
    @State private var trash: MapTrashSelection?

    private var selectedFile: Entry? {
        if selecting {
            guard checked.count == 1, let item = checked.values.first, item.children == nil else { return nil }
            return item
        }
        return model.selected
    }

    private func toggle(_ entry: Entry, index: Int) {
        let flags = NSEvent.modifierFlags
        if !selecting && !flags.contains(.command) && !flags.contains(.shift) {
            model.open(entry)
            return
        }
        if !selecting {
            if let current = model.selected {
                checked[current.name] = current
                anchor = level.entries.firstIndex { $0 === current }
            }
            selecting = true
            model.selected = nil
        }
        if flags.contains(.shift), let anchor {
            let start = min(anchor, index)
            let end = max(anchor, index)
            for item in level.entries[start...end] { checked[item.name] = item }
        } else if checked.removeValue(forKey: entry.name) == nil {
            checked[entry.name] = entry
        }
        anchor = index
    }

    private func endSelection() {
        checked.removeAll()
        anchor = nil
        selecting = false
    }

    private func review(_ entry: Entry?) {
        let chosen: [Entry]
        if let entry, !selecting || checked[entry.name] == nil { chosen = [entry] }
        else { chosen = Array(checked.values).sorted(by: Entry.larger) }
        guard !chosen.isEmpty else { return }
        trash = MapTrashSelection(chosen.map { FileSearchMatch(url: level.path($0), entry: $0) })
    }

    @ViewBuilder private func actions(_ entry: Entry) -> some View {
        ItemActions(model: model, level: level, entry: entry)
        if entry.children == nil {
            Button("Quick Look") { preview.open(level.path(entry), entry: entry) }
        }
        Divider()
        Button(role: .destructive) { review(entry) } label: {
            let count = checked[entry.name] == nil ? 1 : checked.count
            Label(L("В Корзину", "Move to Trash") + " · " + count.formatted() + "…", systemImage: "trash")
        }.disabled(model.progress != nil)
    }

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
                    Text(level.absolute ? L("До 100 самых крупных файлов всей карты", "Up to 100 largest files in the scan") :
                            L("Файлов: ", "Files: ") + level.count.formatted() + L("   ·   Объектов на уровне: ", "   ·   Items here: ") + level.entries.count.formatted())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    searching = true
                } label: {
                    Label(L("Поиск", "Search"), systemImage: "magnifyingglass")
                }.keyboardShortcut("f", modifiers: .command).help(L("Поиск по карте  ⌘F", "Search the scan  ⌘F"))
                Button {
                    if selecting { endSelection() }
                    else { selecting = true; model.selected = nil }
                } label: {
                    Label(selecting ? L("Готово", "Done") : L("Выбрать", "Select"), systemImage: selecting ? "checkmark.circle.fill" : "checkmark.circle")
                }.disabled(level.entries.isEmpty)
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
                    ContentUnavailableView(L("Здесь нет файлов", "No files here"), systemImage: "folder")
                } else {
                    rows.frame(minWidth: 300, idealWidth: 322, maxWidth: 348)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
                        .padding(.leading, 12).padding(.vertical, 10)
                    if level.bytes == 0 {
                        ContentUnavailableView(L("Нет занятого места", "No allocated space"), systemImage: "square.grid.2x2")
                    } else {
                        map.padding(10)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer.frostedPanel(18).padding(.horizontal, 12).padding(.bottom, 10)
        }
        .modifier(FilePreviewPanel(preview: preview))
        .sheet(isPresented: $searching) { FileSearchView(model: model) }
        .sheet(item: $trash) { selection in
            FileTrashReview(urls: selection.urls, expected: selection.expected) { urls in
                endSelection()
                model.refreshChangedPaths(urls)
            }
        }
    }

    private var rows: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(level.entries.indices, id: \.self) { i in
                        let entry = level.entries[i]
                        let warning = PathWarning.at(level.path(entry))
                        let active = model.selected === entry || model.hover === entry || checked[entry.name] != nil
                        Button { toggle(entry, index: i) } label: {
                            HStack(spacing: 9) {
                                if selecting {
                                    Image(systemName: checked[entry.name] == nil ? "circle" : "checkmark.circle.fill")
                                        .foregroundStyle(checked[entry.name] == nil ? Color.secondary : Color.accentColor)
                                }
                                Image(systemName: entry.children == nil ? "doc.fill" : "folder.fill")
                                    .font(.title3).foregroundStyle(tileColor(i)).frame(width: 23)
                                VStack(spacing: 6) {
                                    HStack {
                                        Text(level.absolute ? level.path(entry).lastPathComponent : entry.name)
                                            .fontWeight(.medium).truncationMode(.middle).lineLimit(1)
                                        if let warning {
                                            Image(systemName: "exclamationmark.shield.fill")
                                                .foregroundStyle(.orange).help(warning.message)
                                                .accessibilityLabel(warning.title)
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
                        .contextMenu { actions(entry) }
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
        return Button {
            if group { model.open(entry, group: true) }
            else { toggle(entry, index: tile.id) }
        } label: {
            MapCell(title: title, entry: entry, isGroup: group, total: level.bytes,
                    color: group ? .gray : tileColor(tile.id), size: box.size,
                    active: model.hover === entry || model.selected === entry || (!group && checked[entry.name] != nil), warning: warning)
        }
        .buttonStyle(.plain)
        .onHover { inside in if !group { hover(entry, inside) } }
        .help((group ? entry.name : url.path) + " · " + sizeText(entry.bytes) + (warning.map { "\n" + $0.message } ?? ""))
        .contextMenu { if !group { actions(entry) } }
        .position(x: box.midX, y: box.midY)
    }

    private var footer: some View {
        let target = model.selected
        let trail = FileTrail(url: target.map(level.path) ?? level.url, isFile: target != nil)
        return HStack(spacing: 14) {
            if let skipped = model.result?.progress.skipped, skipped > 0 {
                let systemOnly = model.result?.issues?.onlySystem == true
                Button { model.showIssues = true } label: {
                    Label(L("Пропущено: ", "Skipped: ") + skipped.formatted(), systemImage: systemOnly ? "info.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(systemOnly ? Color.secondary : Color.orange)
                }.buttonStyle(.plain).help(L("Открыть отчёт о пропусках", "View skipped items"))
            }
            if selecting {
                Text(L("Выбрано: ", "Selected: ") + checked.count.formatted() + " · " + sizeText(checked.values.reduce(0) { $0 + $1.bytes }))
                    .fontWeight(.medium).monospacedDigit()
                Spacer()
                Button(L("Снять выделение", "Clear selection")) { endSelection() }.keyboardShortcut(.cancelAction)
            } else {
                PathBar(model: model, trail: trail).frame(maxWidth: .infinity)
            }
            if model.selected != nil && !selecting {
                Button(L("Снять выделение", "Clear selection"), systemImage: "xmark.circle.fill") { model.selected = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            Button {
                if let file = selectedFile { preview.open(level.path(file), entry: file) }
            } label: { Label("Quick Look", systemImage: "eye") }
                .labelStyle(.iconOnly).help(L("Быстрый просмотр · Пробел", "Quick Look · Space"))
                .keyboardShortcut(.space, modifiers: []).disabled(selectedFile == nil)
            Button {
                if selecting { NSWorkspace.shared.activateFileViewerSelecting(checked.values.map(level.path)) }
                else { model.reveal(model.selected) }
            } label: {
                Label(L("Показать в Finder", "Show in Finder"), systemImage: "magnifyingglass")
            }.disabled(selecting && checked.isEmpty)
            Button(role: .destructive) { review(selecting ? nil : model.selected) } label: {
                Label(L("В Корзину…", "Move to Trash…"), systemImage: "trash")
            }
            .help(L("Проверить и переместить в Корзину  ⌘⌫", "Review and move to Trash  ⌘⌫"))
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(model.progress != nil || (selecting ? checked.isEmpty : model.selected == nil))
        }.padding(.horizontal, 16).frame(height: 47)
    }
}
