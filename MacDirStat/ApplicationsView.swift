import SwiftUI
import AppKit

@MainActor
final class ApplicationsModel: ObservableObject {
    @Published var list: [InstalledApp] = []
    @Published var query = ""
    @Published var bySize = true
    @Published var status: String?
    @Published var plan: RemovalPlan?
    @Published var checked = Set<String>()
    @Published var confirm = false
    @Published var notice: String?
    @Published private(set) var stage: RemovalStage?
    @Published private(set) var slow = false
    @Published var minimized = false
    @Published var problem: RemovalIssue?
    @Published private(set) var running = false
    var removing: Bool { stage != nil }
    private var reminder: Task<Void, Never>?
    private var reviewJob: Task<RemovalPlan, Error>?
    @Published var didScan = false
    private var scanJob: Task<[InstalledApp], Error>?
    private var token = UUID()
    private let catalog: AppCatalog
    private let recycle: @MainActor (URL) async throws -> URL

    init(catalog: AppCatalog = .live,
         recycle: @escaping @MainActor (URL) async throws -> URL = { try await SystemTrash.recycle($0) }) {
        self.catalog = catalog
        self.recycle = recycle
    }

    var filtered: [InstalledApp] {
        let matches = query.isEmpty ? list : list.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.identifier.localizedCaseInsensitiveContains(query)
        }
        return bySize ? matches : matches.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func stop() {
        token = UUID()
        reviewJob?.cancel()
        reviewJob = nil
        scanJob?.cancel()
        scanJob = nil
        status = nil
    }

    func scan() {
        guard !removing else { return }
        stop()
        let current = token
        status = "Поиск приложений…"
        let report: @Sendable (Int, Int) -> Void = { [weak self] index, count in
            Task { @MainActor in
                guard let self, self.token == current, self.scanJob != nil else { return }
                self.status = "Подсчёт размеров · \(index) из \(count)"
            }
        }
        let job = Task.detached(priority: .utility) { [catalog] in try catalog.scan(progress: report) }
        scanJob = job
        Task {
            let response = await job.result
            guard token == current else { return }
            status = nil
            scanJob = nil
            switch response {
            case .success(let found): list = found; didScan = true
            case .failure(let error): notice = error.localizedDescription
            }
        }
    }

    func review(_ app: InstalledApp) {
        guard status == nil, plan == nil, !removing, !app.protected else { return }
        let current = token
        status = "Поиск данных · " + app.name
        let job = Task.detached { [catalog] in try catalog.plan(app) }
        reviewJob = job
        Task {
            let result = await job.result
            guard token == current else { return }
            reviewJob = nil
            status = nil
            switch result {
            case .success(let value):
                checked = Set(value.items.filter(\.suggested).map(\.id))
                plan = value
                problem = nil
                minimized = false
                updateRunning()
            case .failure(let error): notice = error.localizedDescription
            }
        }
    }

    func dismissReview() {
        if removing {
            minimized = true
        } else {
            plan = nil
            problem = nil
        }
    }

    func updateRunning() {
        guard let app = plan?.app else { return }
        running = SystemTrash.running(app)
        if !running, problem == .running { problem = nil }
    }

    func requestQuit() {
        guard let app = plan?.app, !removing else { return }
        guard let instance = SystemTrash.instance(app) else { updateRunning(); return }
        if !instance.terminate() {
            problem = .other("Не удалось запросить выход. Сохрани проекты и закрой «\(app.name)» через ⌘Q.")
        }
        updateRunning()
    }

    private func showProgress(_ value: RemovalStage?) {
        reminder?.cancel()
        slow = false
        stage = value
        guard value != nil else { return }
        reminder = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
            self?.slow = true
        }
    }

    func trash() {
        guard let value = plan, !removing else { return }
        let ids = checked
        problem = nil
        notice = nil
        showProgress(.checking)
        Task {
            let result = await Task.detached(priority: .userInitiated) { [self, catalog, recycle] in
                try await catalog.remove(value, selected: ids,
                    running: { await SystemTrash.running(value.app) },
                    progress: { await self.showProgress($0) },
                    recycle: { try await recycle($0) })
            }.result
            showProgress(nil)
            switch result {
            case .failure(let error):
                updateRunning()
                problem = RemovalIssue.describe(error)
                minimized = false
            case .success(let left):
                plan = nil
                minimized = false
                list.removeAll { $0.id == value.app.id }
                if left.isEmpty {
                    notice = "«\(value.app.name)» и выбранные данные перемещены в Корзину. Чтобы обновить карту диска, нажми ⌘R на карте."
                } else {
                    notice = "Приложение перемещено в Корзину. Остались на диске\n" + left.joined(separator: "\n")
                }
            }
        }
    }
}

struct ApplicationsView: View {
    @ObservedObject var apps: ApplicationsModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Приложения").font(.largeTitle.bold())
                    if let stage = apps.stage, let app = apps.plan?.app {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(app.name + " · " + stage.title).lineLimit(1).truncationMode(.middle)
                        }
                    } else if let status = apps.status {
                        HStack { ProgressView().controlSize(.small); Text(status) }
                    } else {
                        Text("Найдено: \(apps.list.count)   ·   \(sizeText(apps.list.reduce(0) { $0 + $1.bytes })) на диске")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if apps.removing {
                    Button("Подробнее") { apps.minimized = false }
                } else if apps.status != nil {
                    Button("Остановить") { apps.stop() }
                } else {
                    Button("Обновить", systemImage: "arrow.clockwise") { apps.scan() }
                }
            }.padding(.horizontal, 26).padding(.top, 24)
            HStack(spacing: 16) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Название или идентификатор", text: $apps.query).textFieldStyle(.plain)
                    if !apps.query.isEmpty {
                        Button { apps.query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                    }
                }.padding(9).background(.quaternary.opacity(0.55), in: Capsule())
                Picker("Сортировка", selection: $apps.bySize) {
                    Text("Размер").tag(true)
                    Text("Имя").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 156)
            }.padding(.horizontal, 26).padding(.vertical, 16)
            if let message = apps.notice {
                HStack(alignment: .top) {
                    ScrollView {
                        Text(message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 76).scrollBounceBehavior(.basedOnSize)
                    Spacer()
                    Button("Закрыть", systemImage: "xmark") { apps.notice = nil }.labelStyle(.iconOnly)
                }.padding(12).background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 24)
            }
            if apps.filtered.isEmpty {
                ContentUnavailableView(apps.status != nil ? "Проверяю папки программ" : "Нет приложений для показа",
                                       systemImage: "square.grid.2x2", description: Text(apps.status == nil ? "Измени запрос или обнови список." : "Размер каждого пакета считается по занятому месту."))
            } else {
                List(apps.filtered) { app in
                    HStack(spacing: 14) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)).resizable().frame(width: 40,height: 40)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(app.name).font(.headline).lineLimit(1).truncationMode(.middle)
                                Text(app.version).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(app.id).font(.callout).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(sizeText(app.bytes)).monospacedDigit().fixedSize()
                        Button("Показать в Finder", systemImage: "magnifyingglass") {
                            NSWorkspace.shared.activateFileViewerSelecting([app.url])
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        if app.protected {
                            Label("Защищено", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary).frame(width: 104)
                        } else {
                            Button("Удалить…") { apps.review(app) }.buttonStyle(.bordered)
                                .disabled(apps.status != nil || apps.removing).frame(width: 104)
                        }
                    }.padding(.vertical, 5).help(app.id)
                }.listStyle(.inset).scrollContentBackground(.hidden)
            }
        }
        .onAppear { if !apps.didScan && apps.status == nil { apps.scan() } }
        .sheet(isPresented: Binding(get: { apps.plan != nil && !apps.minimized },
                                    set: { if !$0 && !apps.minimized { apps.dismissReview() } })) {
            if let plan = apps.plan { RemovalView(apps: apps, plan: plan) }
        }
    }
}

struct RemovalView: View {
    @ObservedObject var apps: ApplicationsModel
    let plan: RemovalPlan
    private var total: Int64 {
        plan.items.filter { apps.checked.contains($0.id) }.reduce(plan.app.bytes) { $0 + $1.bytes }
    }

    @ViewBuilder private var feedback: some View {
        if let stage = apps.stage {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(stage.title).fontWeight(.medium)
                }
                if stage == .package {
                    Text(apps.slow
                        ? "Проверь, нет ли запроса в другом окне. Можно свернуть это окно. Повторный перенос заблокирован до ответа macOS."
                        : "Если появится системный запрос, подтверди перенос или отмени его.")
                        .foregroundStyle(.secondary)
                    if apps.slow {
                        Button("Проверить в Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([plan.app.url])
                        }.buttonStyle(.link)
                    }
                } else if apps.slow {
                    Text("Операция ещё идёт. Можно свернуть это окно.").foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        } else if apps.running {
            HStack {
                Label("Сохрани изменения и закрой приложение. Если открыта другая копия, закрой её тоже.", systemImage: "pause.circle")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if SystemTrash.instance(plan.app) != nil {
                    Button("Запросить выход") { apps.requestQuit() }
                }
                Button("Проверить") { apps.updateRunning() }
            }.padding(12).background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        } else if let issue = apps.problem {
            VStack(alignment: .leading, spacing: 8) {
                let message = Text(issue.localizedDescription).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                ViewThatFits(in: .vertical) {
                    message
                    ScrollView { message }
                }.frame(maxHeight: 82)
                HStack {
                    if case .denied = issue {
                        Button("Управление приложениями…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    Button("Показать в Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([plan.app.url])
                    }
                }
            }.padding(12).background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        } else if plan.app.stamp.owner != geteuid() {
            Label("При переносе macOS может запросить подтверждение администратора.", systemImage: "person.badge.key.fill")
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: plan.app.id)).resizable().frame(width: 52,height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.app.name).font(.title.bold()).lineLimit(1)
                    Text(plan.app.id).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                Spacer()
                Text(sizeText(plan.app.bytes)).monospacedDigit()
            }
            Text("В Корзину попадёт весь пакет приложения. Отметь дополнительные данные для удаления. В контейнерах и папках поддержки могут храниться проекты и документы.")
                .fixedSize(horizontal: false, vertical: true)
            feedback
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(plan.notices, id: \.self) { text in
                        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let url = plan.uninstaller {
                        Button("Показать деинсталлятор в Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    if !plan.reviewOnly.isEmpty {
                        Text("Возможные общие данные и службы · только просмотр")
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                        ForEach(plan.reviewOnly, id: \.path) { url in
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } label: {
                                Label(url.path, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.link).help(url.path)
                        }
                    }
                    if plan.items.isEmpty {
                        Text("Доступных данных с точным идентификатором программы не найдено.").foregroundStyle(.secondary)
                    }
                    ForEach(plan.items) { item in
                        Divider()
                        HStack {
                            Toggle(isOn: Binding(get: { apps.checked.contains(item.id) }, set: { on in
                                if on { apps.checked.insert(item.id) } else { apps.checked.remove(item.id) }
                            })) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name).fontWeight(.medium)
                                    Text(item.id).font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }.toggleStyle(.checkbox)
                            Spacer()
                            Text(sizeText(item.bytes)).fixedSize()
                            Button("Показать", systemImage: "magnifyingglass") {
                                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                .disabled(apps.removing)
            Text("Общие хранилища, службы и системные расширения не удаляются. Место освободится после очистки Корзины.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(apps.removing ? "Свернуть" : "Закрыть") { apps.dismissReview() }.keyboardShortcut(.cancelAction)
                Spacer()
                if !apps.removing {
                    Button("В Корзину · " + sizeText(total), role: .destructive) { apps.confirm = true }
                        .buttonStyle(.borderedProminent).tint(.red).disabled(apps.running)
                }
            }.controlSize(.large)
        }.padding(22).frame(width: 610, height: 560)
        .onAppear { apps.updateRunning() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            apps.updateRunning()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            apps.updateRunning()
        }
        .interactiveDismissDisabled(apps.removing)
        .alert("Переместить «\(plan.app.name)» в Корзину?", isPresented: $apps.confirm) {
            Button("Отмена", role: .cancel) {}
            Button("Переместить в Корзину", role: .destructive) { apps.trash() }
        } message: {
            if plan.items.contains(where: { apps.checked.contains($0.id) && !$0.suggested }) {
                Text("Ты выбрал дополнительные данные. Среди них могут быть проекты и документы. Всего в Корзину попадёт около \(sizeText(total)).")
            } else {
                Text("Пакет приложения и выбранные объекты (\(apps.checked.count)) займут в Корзине около \(sizeText(total)).")
            }
        }
    }
}
