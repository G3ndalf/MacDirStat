import AppKit
import SwiftUI

struct CleanupView: View {
    @ObservedObject var model: Model
    let developers: Bool

    var body: some View {
        CleanupPane(model: model, mode: developers ? .developer : .smart).id(developers)
    }
}

struct DuplicatesView: View {
    @ObservedObject var model: Model

    var body: some View {
        CleanupPane(model: model, mode: .duplicates)
    }
}

enum CleanupMode: Sendable {
    case smart, developer, duplicates

    var title: String {
        switch self {
        case .smart: return L("Очистка", "Cleanup")
        case .developer: return L("Разработка", "Developer")
        case .duplicates: return L("Дубликаты", "Duplicates")
        }
    }

    var symbol: String {
        switch self {
        case .smart: return "sparkles"
        case .developer: return "hammer"
        case .duplicates: return "doc.on.doc"
        }
    }

    var subtitle: String {
        switch self {
        case .smart:
            return L("Кеш, журналы, старые установщики и архивы в Загрузках. Сначала проверь список.",
                     "Caches, logs, old installers and archives in Downloads. Review the list before moving anything.")
        case .developer:
            return L("Проверим кеши инструментов и выбранную папку проектов. Данные Docker и симуляторов доступны для просмотра.",
                     "Check tool caches and your projects folder. Docker and simulator data are for review only.")
        case .duplicates:
            return L("Сравним содержимое локальных файлов по байтам. Пропустим пакеты, ссылки, скрытые и облачные файлы.",
                     "Compare local files byte by byte. Packages, links, hidden and cloud files are skipped.")
        }
    }
}

struct CleanupReview: Identifiable, Sendable {
    let id = UUID()
    let urls: [URL]
    let report: CleanupReport
    let preferred: [String:String]
    let keepers: [String:CleanupItem]
    let duplicates: Bool
}

@MainActor
final class CleanupSession: ObservableObject {
    @Published var root = FileManager.default.homeDirectoryForCurrentUser
    @Published var minimum: Int64 = 1_000_000
    @Published var report: CleanupReport?
    @Published var status: String?
    @Published var error: String?
    @Published var query = ""
    @Published var selected = [String:CleanupItem]()
    @Published var keep = [String:String]()
    @Published var review: CleanupReview?
    private var job: Task<CleanupReport,Error>?
    private var request = UUID()

    func reset() {
        stop()
        report = nil
        error = nil
        query = ""
        selected = [:]
        keep = [:]
    }

    func choose() {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.allowsMultipleSelection = false
        dialog.directoryURL = root
        dialog.prompt = L("Выбрать", "Choose")
        if dialog.runModal() == .OK, let url = dialog.url {
            reset()
            root = url.standardizedFileURL
        }
    }

    func stop() {
        request = UUID()
        job?.cancel()
        job = nil
        status = nil
    }

    func run(_ mode: CleanupMode) {
        reset()
        let current = request
        let scope = root
        let limit = minimum
        status = L("Подготовка…", "Preparing…")
        let update: @Sendable (String) -> Void = { [weak self] label in
            Task { @MainActor in
                guard let self, self.request == current, self.job != nil else { return }
                self.status = label
            }
        }
        let worker = Task.detached(priority: .utility) {
            switch mode {
            case .duplicates: return try CleanupDuplicates(root:scope, minimum:limit).scan(progress:update)
            case .smart: return try CleanupScanner().scan(progress:update)
            case .developer: return try CleanupScanner(projectRoot:scope).scan(progress:update)
            }
        }
        job = worker
        Task { [weak self] in
            let result = await worker.result
            guard let self, self.request == current else { return }
            self.job = nil
            self.status = nil
            switch result {
            case .success(let value): self.report = value
            case .failure(let failure): self.error = failure.localizedDescription
            }
        }
    }

    func beginReview(_ mode: CleanupMode) {
        guard let report, !selected.isEmpty else { return }
        let urls = selected.values.map(\.url).sorted { $0.path < $1.path }
        review = CleanupReview(urls:urls, report:report, preferred:keep,
                               keepers:report.keepers(for:urls, preferring:keep), duplicates:mode == .duplicates)
    }

    func apply(_ moved: [URL]) {
        guard let report else { return }
        let gone = Set(moved.map(\.path))
        let groups: [CleanupGroup] = report.groups.compactMap { group in
            let items = group.items.filter { !gone.contains($0.id) }
            guard items.count >= (group.category == .identical ? 2 : 1) else { return nil }
            return CleanupGroup(group.category, items)
        }
        self.report = CleanupReport(groups:groups, skipped:report.skipped)
        selected.removeAll()
        keep.removeAll()
    }
}

@MainActor
struct CleanupPane: View {
    @ObservedObject var model: Model
    let mode: CleanupMode
    @StateObject private var session: CleanupSession
    @StateObject private var preview = FilePreview()

    init(model: Model, mode: CleanupMode, session: CleanupSession? = nil) {
        self.model = model
        self.mode = mode
        _session = StateObject(wrappedValue: session ?? CleanupSession())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
            // Only the area below the controls changes between scan states.
            ZStack {
                if let report = session.report {
                    reportBody(report)
                } else {
                    empty
                }
            }.scanContentArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear { session.stop() }
        .modifier(FilePreviewPanel(preview: preview))
        .sheet(item: $session.review) { review in
            FileTrashReview(urls: review.urls, mode: review.duplicates ? .duplicates : .cleanup,
                            validate: { urls in try review.report.validate(urls, preferring:review.preferred) },
                            validateItem: { url in
                if review.duplicates {
                    try CleanupReport.checkKeeper(review.keepers[url.path])
                }
            }, onMoved: { moved in
                session.apply(moved)
                model.refreshChangedPaths(moved)
            })
        }
    }

    private var header: some View {
        let running = session.status != nil
        let rescan = session.report != nil
        let title = running ? L("Остановить", "Stop") : rescan ? L("Повторить", "Rescan") : L("Сканировать", "Scan")
        let symbol = running ? "stop.fill" : rescan ? "arrow.clockwise" : "magnifyingglass"
        return VStack(alignment:.leading, spacing:12) {
            HStack(spacing:14) {
                Text(mode.title).font(.largeTitle.bold())
                    #if MACDIRSTAT_CHECKS
                    .background(LayoutProbe(name: "title"))
                    #endif
                Spacer()
                Button {
                    if running { session.stop() } else { session.run(mode) }
                } label: {
                    Label(title, systemImage: symbol).lineLimit(1).frame(width: 132, height: 20)
                }.primaryAction().controlSize(.large)
                #if MACDIRSTAT_CHECKS
                .background(LayoutProbe(name: running ? "stop" : "scan"))
                #endif
            }
            Text(mode.subtitle).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
            if mode != .smart {
                HStack(spacing:14) {
                    Button { session.choose() } label: {
                        Label(session.root.path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    }.help(L("Выбрать папку", "Select folder")).buttonStyle(.link)
                    #if MACDIRSTAT_CHECKS
                    .background(LayoutProbe(name: "folder"))
                    #endif
                    Spacer(minLength:0)
                    if mode == .duplicates {
                        Picker(L("Размер", "Size"), selection:$session.minimum) {
                            Text(L("Все", "All")).tag(Int64(1))
                            Text("≥ " + sizeText(1_000_000)).tag(Int64(1_000_000))
                            Text("≥ " + sizeText(10_000_000)).tag(Int64(10_000_000))
                            Text("≥ " + sizeText(100_000_000)).tag(Int64(100_000_000))
                        }.frame(width:188).onChange(of:session.minimum) { _,_ in session.reset() }
                        #if MACDIRSTAT_CHECKS
                        .background(LayoutProbe(name: "minimum"))
                        #endif
                    }
                }.disabled(session.status != nil)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if let status = session.status {
            VStack(spacing:10) {
                ProgressView()
                Text(status).lineLimit(1).truncationMode(.middle).monospacedDigit()
                Text(L("Идёт проверка. Ничего не удаляется.", "Scanning only. No files are being removed."))
                    .foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,maxHeight:.infinity).padding()
        } else if let message = session.error {
            ContentUnavailableView(L("Не удалось завершить проверку", "Scan failed"),
                                   systemImage:"exclamationmark.triangle", description:Text(message))
        } else {
            ContentUnavailableView(L("Готово к проверке", "Ready to scan"), systemImage:mode.symbol,
                                   description:Text(L("Нажми «Сканировать». После проверки выбери, что отправить в Корзину.",
                                                       "Choose Scan, then decide which items to move to the Trash.")))
        }
    }

    private func matches(_ report: CleanupReport) -> [CleanupGroup] {
        let search = session.query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !search.isEmpty else { return report.groups }
        return report.groups.compactMap { group in
            if group.category.name.localizedCaseInsensitiveContains(search) { return group }
            let items = group.items.filter { $0.id.localizedCaseInsensitiveContains(search) }
            guard !items.isEmpty else { return nil }
            // Never filter away the protected original in a duplicate group.
            return group.category == .identical ? group : CleanupGroup(group.category,items)
        }
    }

    private func reportBody(_ report: CleanupReport) -> some View {
        let potential = report.groups.reduce(Int64(0)) { $0 + $1.potential }
        let visible = matches(report)
        return VStack(spacing:0) {
            HStack(spacing:14) {
                VStack(alignment:.leading, spacing:3) {
                    Text(L("Доступно для выбора", "Available to review")).font(.caption).foregroundStyle(.secondary)
                    Text("≈ " + sizeText(potential)).font(.title2.bold()).monospacedDigit()
                }
                VStack(alignment:.leading, spacing:3) {
                    Text(L("Групп", "Groups") + " · " + report.groups.count.formatted())
                    Text(L("Пропущено", "Skipped") + " · " + report.skipped.formatted()).foregroundStyle(.secondary)
                }.font(.callout)
                Spacer(minLength:4)
                TextField(L("Путь или имя", "Path or name"), text:$session.query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth:200)
            }.padding(14).frostedPanel(16).padding(.horizontal,24)
            ZStack {
                if visible.isEmpty {
                    ContentUnavailableView(L("Ничего не найдено", "No matches"), systemImage:"magnifyingglass")
                } else {
                    List(visible) { group in
                        CleanupGroupRow(group:group, session:session, preview:preview)
                    }.listStyle(.inset).scrollContentBackground(.hidden).padding(.horizontal,12)
                }
            }.scanContentArea()
            Divider()
            footer.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        let amount = session.selected.values.reduce(Int64(0)) { $0 + $1.bytes }
        return HStack(spacing:14) {
            VStack(alignment:.leading, spacing:4) {
                Text(L("Выбрано", "Selected") + " · \(session.selected.count) · " + sizeText(amount))
                    .fontWeight(.medium).monospacedDigit()
                Text(L("После очистки Корзины может освободиться меньше места.",
                       "Emptying the Trash may free less space than shown."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            Button(L("Снять выбор", "Clear")) { session.selected.removeAll() }
                .disabled(session.selected.isEmpty)
            Button(L("Проверить…", "Review…")) { session.beginReview(mode) }
                .primaryAction().disabled(session.selected.isEmpty)
                #if MACDIRSTAT_CHECKS
                .background(LayoutProbe(name: "review"))
                #endif
        }.padding(.horizontal,24).padding(.vertical,14)
    }
}

private struct CleanupGroupRow: View {
    let group: CleanupGroup
    @ObservedObject var session: CleanupSession
    let preview: FilePreview
    private var duplicate: Bool { group.category == .identical }
    private var original: String? { duplicate ? (session.keep[group.id] ?? group.items.first?.id) : nil }

    var body: some View {
        DisclosureGroup {
            VStack(alignment:.leading, spacing:10) {
                HStack {
                    Text(group.category.guidance).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                    Spacer()
                    if duplicate {
                        Button(L("Выбрать копии", "Select copies")) {
                            var updated = session.selected
                            for item in group.items where item.id != original && item.selectable {
                                if FileTrashPolicy.allowedLocation(item.url, mode:.duplicates) { updated[item.id] = item }
                            }
                            session.selected = updated
                        }.buttonStyle(.bordered)
                    }
                }
                ForEach(group.items) { item in
                    fileRow(item)
                }
            }.padding(.vertical,8)
        } label: {
            HStack(spacing:12) {
                Image(systemName:group.category.symbol).foregroundStyle(Color.accentColor)
                    .font(.title3).frame(width:24)
                Text(duplicate ? (group.items.first?.url.lastPathComponent ?? "") : group.category.name)
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Text(group.items.count.formatted()).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(sizeText(duplicate ? group.potential : group.bytes)).monospacedDigit()
                    .help(duplicate ? L("Размер копий без первого экземпляра", "Size excluding the first copy") : group.category.name)
            }.padding(.vertical,8).contentShape(Rectangle())
        }
    }

    private func fileRow(_ item: CleanupItem) -> some View {
        let saved = item.id == original
        let permitted = item.selectable && FileTrashPolicy.allowedLocation(item.url, mode:duplicate ? .duplicates : .cleanup)
        return HStack(spacing:10) {
            Toggle(isOn:Binding(get:{ session.selected[item.id] != nil },set:{ isOn in
                if isOn && !saved && permitted { session.selected[item.id] = item }
                else { session.selected.removeValue(forKey:item.id) }
            })) {
                VStack(alignment:.leading, spacing:3) {
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(item.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }.toggleStyle(.checkbox).disabled(saved || !permitted)
            Spacer(minLength:0)
            if !permitted {
                Text(L("Только просмотр", "View only")).foregroundStyle(.secondary).font(.caption)
            } else if saved {
                Label(L("Оставить", "Keeping"), systemImage:"checkmark.shield").foregroundStyle(.green).font(.callout)
            } else if duplicate {
                Button(L("Оставить", "Keep")) {
                    session.selected.removeValue(forKey:item.id)
                    session.keep[group.id] = item.id
                }.buttonStyle(.bordered)
            }
            Text(sizeText(item.bytes)).monospacedDigit().fixedSize()
            if !item.stamp.directory && permitted {
                Button {
                    let info = item.stamp
                    let modified = Date(timeIntervalSince1970:Double(info.modifiedSeconds) + Double(info.modifiedNanos)/1e9)
                    let identity = DiskIdentity(device:info.device, inode:info.inode)
                    preview.open(item.url, entry:Entry(file:item.url.lastPathComponent, bytes:item.bytes,
                                                       modified:modified,diskIdentity:identity))
                } label: { Image(systemName:"eye") }
                .buttonStyle(.borderless).help("Quick Look")
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName:"magnifyingglass")
            }.buttonStyle(.borderless).help(L("Показать в Finder", "Show in Finder"))
        }.help(item.id + " · " + item.stamp.date.formatted())
    }
}
