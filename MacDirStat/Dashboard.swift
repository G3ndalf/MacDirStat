import SwiftUI
import AppKit

extension View {
    // Let progress, empty states and lists use exactly the same remaining space.
    func scanContentArea() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }

    @ViewBuilder func frostedPanel(_ radius: CGFloat = 20) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
        }
    }

    @ViewBuilder func primaryAction() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent).tint(.blue)
        } else { self.buttonStyle(.borderedProminent) }
    }
}

struct Dashboard: View {
    @ObservedObject var model: Model
    @ObservedObject var access: DiskAccess
    @ObservedObject var apps: ApplicationsModel
    @ObservedObject var monitor: StorageMonitor
    @ObservedObject var updates: UpdateCenter
    private var shortcuts: [(String,String,FileManager.SearchPathDirectory)] { [
        (L("Загрузки", "Downloads"), "arrow.down.circle.fill", .downloadsDirectory),
        (L("Документы", "Documents"), "doc.text.fill", .documentDirectory),
        (L("Рабочий стол", "Desktop"), "desktopcomputer", .desktopDirectory)
    ] }

    private func refresh() {
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey],
                                                            options: [.skipHiddenVolumes]) ?? []
        model.disks = [URL(fileURLWithPath: "/", isDirectory: true)] + mounted.filter {
            $0.path.hasPrefix("/Volumes/") && (try? $0.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $model.section) {
                Section("MacDirStat") {
                    Label(L("Обзор", "Overview"), systemImage: "internaldrive").tag(WorkspaceSection.overview)
                    Label(L("Карта диска", "Disk map"), systemImage: "rectangle.3.group").tag(WorkspaceSection.map)
                    Label(L("Крупные файлы", "Large files"), systemImage: "doc.text.magnifyingglass").tag(WorkspaceSection.largest)
                    Label(L("История", "History"), systemImage: "clock.arrow.circlepath").badge(model.maps.count).tag(WorkspaceSection.history)
                }
                Section(L("Управление", "Manage")) {
                    Label(L("Приложения", "Applications"), systemImage: "square.grid.2x2").tag(WorkspaceSection.applications)
                    Label(L("Дубликаты", "Duplicates"), systemImage: "doc.on.doc").tag(WorkspaceSection.duplicates)
                    Label(L("Очистка", "Cleanup"), systemImage: "sparkles").tag(WorkspaceSection.cleanup)
                    Label(L("Разработка", "Developer files"), systemImage: "hammer").tag(WorkspaceSection.developers)
                }
                Section(L("Быстрый доступ", "Favorites")) {
                    ForEach(shortcuts, id: \.0) { item in
                        Button {
                            if let url = FileManager.default.urls(for: item.2, in: .userDomainMask).first {
                                model.openOrScan(url)
                            }
                        } label: { Label(item.0, systemImage: item.1) }.buttonStyle(.plain)
                    }
                    Button { model.choose() } label: { Label(L("Другая папка…", "Other folder…"), systemImage: "folder.badge.plus") }
                        .buttonStyle(.plain)
                }
                Section {
                    Label(L("Настройки", "Settings"), systemImage: "gearshape")
                        .badge(updates.available == nil ? 0 : 1).tag(WorkspaceSection.preferences)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                Button { access.present() } label: {
                    Label(L("Доступ к диску", "Disk access"), systemImage: "lock.shield").frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).padding(18)
            }
            .navigationSplitViewColumnWidth(min: 186, ideal: 214, max: 250)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .toolbar {
                    Button(L("Выбрать папку", "Choose folder"), systemImage: "folder.badge.plus") { model.choose() }
                        .help(L("Выбрать папку  ⌘O", "Choose folder  ⌘O"))
                }
        }
        .onAppear(perform: refresh)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
    }

    @ViewBuilder private var detail: some View {
        switch model.section {
        case .overview: overview
        case .map: maps(large: false)
        case .largest: maps(large: true)
        case .history: HistoryView(model: model)
        case .applications: ApplicationsView(apps: apps)
        case .cleanup: CleanupView(model: model, developers: false)
        case .developers: CleanupView(model: model, developers: true)
        case .duplicates: DuplicatesView(model: model)
        case .preferences: PreferencesView(access: access, monitor: monitor, updates: updates)
        }
    }

    private func maps(large: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(large ? L("Крупные файлы", "Large files") : L("Карта диска", "Disk map")).font(.largeTitle.bold())
                Text(L("Выбери сохранённую карту или запусти новое сканирование.", "Choose a saved map or start a new scan."))
                    .foregroundStyle(.secondary)
                HStack {
                    Button(L("Сканировать Mac", "Scan this Mac")) { model.scan(StorageMonitor.root) }
                        .primaryAction().controlSize(.large)
                    Button(L("Выбрать папку…", "Choose folder…")) { model.choose() }.controlSize(.large)
                }.padding(.bottom, 8)
                LazyVStack(spacing: 10) {
                    ForEach(model.maps) { map in
                        Button {
                            if large { model.openLargest(map) } else { model.openMap(map) }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: map.id == "/" ? "internaldrive.fill" : "folder.fill")
                                    .foregroundStyle(.blue.gradient).font(.title2).frame(width: 32)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(map.title).font(.headline)
                                    Text(map.id).truncationMode(.middle).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 4) {
                                    Text(sizeText(map.bytes)).monospacedDigit()
                                    Text(map.timestamp).foregroundStyle(.secondary).font(.caption)
                                }
                                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }.lineLimit(1).padding(16).contentShape(Rectangle())
                        }.buttonStyle(.plain).frostedPanel(16)
                    }
                }
            }.frame(maxWidth: 940, alignment: .leading).padding(28).frame(maxWidth: .infinity)
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Хранилище", "Storage")).font(.system(size: 30, weight: .bold))
                        Text(L("Выбери диск или перетащи папку в окно", "Choose a drive or drop a folder here")).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { model.choose() } label: { Label(L("Выбрать папку", "Choose folder"), systemImage: "folder") }
                        .controlSize(.large)
                }
                ForEach(model.disks, id: \.path) { url in
                    let saved = model.maps.first { $0.id == url.path }
                    VolumePanel(url: url, saved: saved != nil, trend: url.path == "/" ? monitor.deltaLabel : nil,
                                open: { model.openOrScan(url) }, refresh: { model.scan(url) })
                }
                RecentList(model: model, compact: true)
                Button { model.section = .applications } label: {
                    HStack(spacing: 15) {
                        Image(systemName: "square.grid.2x2.fill").font(.title2)
                            .foregroundStyle(.white).frame(width: 42, height: 42)
                            .background(.indigo.gradient, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("Управление приложениями", "Manage applications")).font(.headline)
                            Text(L("Размер программ, связанные файлы и удаление", "Review application sizes, related files and removal options")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.padding(16).contentShape(Rectangle())
                }.buttonStyle(.plain).frostedPanel(18)
            }.frame(maxWidth: 940).padding(28).frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
    }
}

struct VolumePanel: View {
    let url: URL
    let saved: Bool
    let trend: String?
    let open: () -> Void
    let refresh: () -> Void

    var body: some View {
        let data = try? url.resourceValues(forKeys: [.volumeNameKey,.volumeTotalCapacityKey,.volumeAvailableCapacityKey])
        let total = Int64(data?.volumeTotalCapacity ?? 0)
        let free = Int64(data?.volumeAvailableCapacity ?? 0)
        let used = max(0, total - free)
        let ratio = min(1, Double(used) / Double(max(1, total)))
        return HStack(spacing: 28) {
            StorageGauge(ratio: ratio, valid: total > 0).frame(width: 136,height: 136)
            VStack(alignment: .leading, spacing: 9) {
                Text(data?.volumeName ?? url.lastPathComponent).font(.title.bold()).lineLimit(1)
                if total > 0 {
                    Text(L("Занято \(sizeText(used)) из \(sizeText(total))", "\(sizeText(used)) of \(sizeText(total)) used")).font(.title3).monospacedDigit()
                    Text(L("Свободно \(sizeText(free))", "\(sizeText(free)) free")).foregroundStyle(.secondary)
                }
                if let trend { Text(trend).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button(saved ? L("Открыть карту", "Open map") : L("Сканировать диск", "Scan disk"), action: open).primaryAction().controlSize(.large)
                    if saved {
                        Button(L("Сканировать заново", "Rescan"), systemImage: "arrow.clockwise", action: refresh)
                            .labelStyle(.iconOnly).controlSize(.large).help(L("Сканировать заново", "Rescan"))
                    }
                }.padding(.top, 5)
            }
            Spacer(minLength: 0)
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 84,height: 84)
        }
        .padding(25).frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.blue.opacity(0.12), .cyan.opacity(0.06), .indigo.opacity(0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 26))
        .frostedPanel(26)
    }
}

struct StorageGauge: View {
    let ratio: Double
    let valid: Bool
    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 13)
            Circle().trim(from: 0, to: ratio)
                .stroke(AngularGradient(colors: [.cyan, .blue, .indigo, .cyan], center: .center),
                        style: StrokeStyle(lineWidth: 13, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 1) {
                Text(valid ? "\(Int((ratio * 100).rounded()))%" : "—")
                    .font(.system(size: 29, weight: .semibold, design: .rounded))
                Text(L("занято", "used")).foregroundStyle(.secondary).font(.callout)
            }
        }.padding(7)
    }
}
