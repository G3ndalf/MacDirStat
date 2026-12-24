import SwiftUI
import AppKit

enum SearchMedia: CaseIterable, Hashable, Sendable {
    case any, video, photo, audio, document, archive
    var title: String {
        switch self {
        case .any: return L("Все типы", "Any type")
        case .video: return L("Видео", "Video")
        case .photo: return L("Фото", "Images")
        case .audio: return L("Аудио", "Audio")
        case .document: return L("Документы", "Documents")
        case .archive: return L("Архивы", "Archives")
        }
    }
    static func classify(_ ext: String) -> Self {
        switch ext {
        case "mov", "mp4", "m4v", "avi", "mkv", "webm", "mpeg", "mpg", "3gp", "mts", "m2ts": return .video
        case "jpg", "jpeg", "heic", "heif", "png", "gif", "webp", "svg", "tiff", "tif", "dng", "raw", "avif", "bmp", "cr2", "nef": return .photo
        case "mp3", "m4a", "aac", "wav", "flac", "aiff", "caf", "ogg", "opus": return .audio
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "rtf", "txt", "md", "pages", "numbers", "key", "odt", "epub": return .document
        case "tar", "gz", "bz2", "xz", "tgz", "zip", "rar", "7z", "dmg", "iso", "xip", "zst": return .archive
        default: return .any
        }
    }
}

enum SearchAge: CaseIterable, Hashable, Sendable {
    case all, sixMonths, before, since
    var title: String {
        switch self {
        case .all: return L("Любая дата", "Any date")
        case .sixMonths: return L("Старше 6 месяцев", "Older than 6 months")
        case .before: return L("Изменены до", "Modified before")
        case .since: return L("Изменены с", "Modified since")
        }
    }
}

struct FileSearchQuery: Equatable, Sendable {
    var name = ""
    var suffix = ""
    var media = SearchMedia.any
    var minimum: Int64 = 0
    var age = SearchAge.all
    var date = Date()
    var page = 0
    var fileExtension: String {
        suffix.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).lowercased()
    }
    var active: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !fileExtension.isEmpty ||
        media != .any || minimum != 0 || age != .all
    }
}

struct FileSearchMatch: Identifiable, Sendable {
    let url: URL
    let entry: Entry
    var id: String { url.path }
}

struct FileSearchResults: Sendable {
    static let pageSize = 250
    var matches: [FileSearchMatch] = []
    var count = 0
    var unknownDates = false

    // Walk saved entries only. Retain one page of paths even for millions of hits.
    static func find(in root: Entry, url: URL, query: FileSearchQuery, now: Date = Date()) throws -> Self {
        let term = query.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = query.fileExtension
        let calendar = Calendar.current
        let date = query.age == .sixMonths ? calendar.date(byAdding: .month, value: -6, to: now) ?? now : calendar.startOfDay(for: query.date)
        let start = query.page * pageSize
        var results = Self()
        func visit(_ entry: Entry, directory: URL) throws {
            try Task.checkCancellation()
            for (index, child) in (entry.children ?? []).enumerated() {
                if index % 256 == 0 { try Task.checkCancellation() }
                if child.children != nil {
                    try visit(child, directory: directory.appendingPathComponent(child.name, isDirectory: true))
                    continue
                }
                if query.minimum > 0 && child.bytes <= query.minimum { continue }
                if !term.isEmpty && !child.name.localizedCaseInsensitiveContains(term) { continue }
                if query.media != .any || !suffix.isEmpty {
                    let ext = (child.name as NSString).pathExtension.lowercased()
                    if !suffix.isEmpty && suffix != ext { continue }
                    if query.media != .any && SearchMedia.classify(ext) != query.media { continue }
                }
                if query.age != .all {
                    guard let modified = child.modified else { results.unknownDates = true; continue }
                    if (query.age == .since ? modified < date : modified >= date) { continue }
                }
                if results.count >= start && results.matches.count < pageSize {
                    let file = directory.appendingPathComponent(child.name, isDirectory: false)
                    results.matches.append(FileSearchMatch(url: file, entry: child))
                }
                results.count += 1
            }
        }
        try visit(root, directory: url)
        return results
    }
}

struct FileSearchView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = FilePreview()
    @State private var filters = FileSearchQuery()
    @State private var page = 0
    @State private var results = FileSearchResults()
    @State private var searching = false
    @State private var selected: FileSearchMatch?
    @State private var checked = Set<String>()
    @State private var trash: MapTrashSelection?
    private enum Field { case name, suffix }
    @FocusState private var typing: Field?
    private var request: FileSearchQuery {
        var query = filters
        query.page = page
        return query
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L("Имя файла на карте", "File name in this map"), text: $filters.name)
                    .textFieldStyle(.plain).font(.title3).focused($typing, equals: .name)
                if searching { ProgressView().controlSize(.small) }
                Button(L("Сбросить", "Reset")) { filters = FileSearchQuery() }.disabled(!filters.active)
                Button(L("Готово", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let source = model.source {
                Text(source.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).font(.caption)
            }
            controls
            if results.unknownDates && filters.age != .all {
                Label(L("Файлы без даты пропущены. Обнови старые карты.", "Files without dates skipped. Refresh older snapshots."),
                      systemImage: "calendar.badge.exclamationmark").font(.callout).foregroundStyle(.secondary)
            }
            hits.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
            footer
        }
        .padding(22).frame(width: 840, height: 520)
        .modifier(FilePreviewPanel(preview: preview))
        .onAppear { typing = .name }
        .onChange(of: filters) { _, _ in page = 0 }
        .task(id: request) { await search(request) }
        .sheet(item: $trash) { selection in
            FileTrashReview(urls: selection.urls, expected: selection.expected) { urls in
                dismiss()
                model.refreshChangedPaths(urls)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            TextField(L("Формат, напр. jpg", "Extension, e.g. jpg"), text: $filters.suffix)
                .frame(width: 130).focused($typing, equals: .suffix)
            Picker(L("Тип", "Type"), selection: $filters.media) {
                ForEach(SearchMedia.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("Размер", "Size"), selection: $filters.minimum) {
                Text(L("Любой размер", "Any size")).tag(Int64(0))
                ForEach([Int64(100), 500, 1000, 5000, 10000], id: \.self) { amount in
                    Text("> " + sizeText(amount * 1_000_000)).tag(amount * 1_000_000)
                }
            }
            Picker(L("Дата изменения", "Modified"), selection: $filters.age) {
                ForEach(SearchAge.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if filters.age == .before || filters.age == .since {
                DatePicker("", selection: $filters.date, displayedComponents: .date).fixedSize()
            }
        }.labelsHidden()
    }

    @ViewBuilder private var hits: some View {
        if !filters.active {
            ContentUnavailableView(L("Поиск по всей карте", "Search this entire scan"), systemImage: "doc.text.magnifyingglass",
                description: Text(L("Введи имя или задай фильтры. Размер считается по занятому месту.", "Enter a name or choose filters. Sizes reflect allocated space.")))
        } else if searching {
            ProgressView(L("Поиск в сохранённых данных…", "Searching the scan…"))
        } else if results.matches.isEmpty {
            ContentUnavailableView(L("Ничего не найдено", "No matches"), systemImage: "magnifyingglass")
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(results.matches) { match in row(match) }
                }.padding(8)
            }.id(page)
        }
    }

    private func row(_ match: FileSearchMatch) -> some View {
        let warning = PathWarning.at(match.url)
        let permitted = match.entry.diskIdentity != nil && FileTrashPolicy.allowedLocation(match.url, mode: .map)
        return HStack(spacing: 10) {
            Toggle(match.entry.name, isOn: Binding(get: { checked.contains(match.id) }, set: { on in
                if on { checked.insert(match.id) } else { checked.remove(match.id) }
                selected = match
                typing = nil
            })).toggleStyle(.checkbox).labelsHidden().disabled(!permitted)
            Button {
                selected = match
                typing = nil
            } label: {
                HStack {
                    if let warning {
                        Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange).help(warning.message)
                    } else if !permitted {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary)
                            .help(L("Только просмотр", "View only"))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(match.entry.name).fontWeight(.medium)
                        Text(match.url.deletingLastPathComponent().path).foregroundStyle(.secondary).font(.caption)
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let date = match.entry.modified {
                        Text(date, style: .date).foregroundStyle(.secondary).font(.callout)
                    }
                    Text(sizeText(match.entry.bytes)).monospacedDigit().frame(width: 94, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { go(to: match) } label: { Image(systemName: "arrow.up.forward.square") }
                .buttonStyle(.borderless).help(L("Перейти на карте", "Go to map"))
        }
        .padding(.horizontal, 10).frame(height: 48)
        .background(selected?.id == match.id ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .help(match.id)
        .contextMenu {
            Button("Quick Look") { preview.open(match.url, entry: match.entry) }
            Button(L("Показать в Finder", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([match.url]) }
            Button(L("Скопировать путь", "Copy path")) { FileTrail.copy(match.url) }
            Button(L("Перейти на карте", "Go to map")) { go(to: match) }
            Divider()
            Button(L("В Корзину…", "Move to Trash…"), role: .destructive) {
                trash = MapTrashSelection([match])
            }.disabled(!permitted || model.progress != nil)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(L("Найдено: ", "Matches: ") + results.count.formatted()).monospacedDigit()
            if results.count > FileSearchResults.pageSize {
                Button { page -= 1 } label: { Image(systemName: "chevron.left") }.disabled(page == 0)
                Text("\(page + 1) / \((results.count - 1) / FileSearchResults.pageSize + 1)").monospacedDigit()
                Button { page += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled((page + 1) * FileSearchResults.pageSize >= results.count)
            }
            Spacer()
            Button("Quick Look") {
                if let selected { preview.open(selected.url, entry: selected.entry) }
            }.keyboardShortcut(.space, modifiers: []).disabled(selected == nil || typing != nil)
            Button(L("В Корзину", "Move to Trash") + " · \(checked.count)", role: .destructive) {
                let hits = results.matches.filter { checked.contains($0.id) }
                trash = MapTrashSelection(hits)
            }.disabled(checked.isEmpty || model.progress != nil).keyboardShortcut(.delete, modifiers: .command)
        }
    }

    private func go(to match: FileSearchMatch) {
        dismiss()
        model.navigate(to: match.url.deletingLastPathComponent(), file: match.url)
    }

    @MainActor private func search(_ query: FileSearchQuery) async {
        selected = nil
        checked.removeAll()
        results = FileSearchResults()
        searching = query.active
        guard query.active, let root = model.result?.root, let source = model.source else { searching = false; return }
        do {
            try await Task.sleep(nanoseconds: 220_000_000)
            let worker = Task.detached(priority: .userInitiated) {
                try FileSearchResults.find(in: root, url: source, query: query)
            }
            let found = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            results = found
        } catch { if Task.isCancelled { return } }
        searching = false
    }
}

struct MapTrashSelection: Identifiable {
    let id = UUID()
    let urls: [URL]
    let expected: [String: Entry]

    init(_ selection: [FileSearchMatch]) {
        urls = selection.map(\.url)
        expected = Dictionary(selection.map { ($0.id, $0.entry) }, uniquingKeysWith: { first, _ in first })
    }
}
