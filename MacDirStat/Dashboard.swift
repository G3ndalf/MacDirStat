import SwiftUI
import AppKit

extension View {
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
    private let shortcuts: [(String,String,FileManager.SearchPathDirectory)] = [
        ("Загрузки", "arrow.down.circle.fill", .downloadsDirectory),
        ("Документы", "doc.text.fill", .documentDirectory),
        ("Рабочий стол", "desktopcomputer", .desktopDirectory)
    ]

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
                    Label("Обзор", systemImage: "internaldrive").tag(WorkspaceSection.overview)
                    Label("Приложения", systemImage: "square.grid.2x2").tag(WorkspaceSection.applications)
                    Label("История", systemImage: "clock.arrow.circlepath").badge(model.maps.count).tag(WorkspaceSection.history)
                }
                Section("Быстрый доступ") {
                    ForEach(shortcuts, id: \.0) { item in
                        Button {
                            if let url = FileManager.default.urls(for: item.2, in: .userDomainMask).first {
                                model.openOrScan(url)
                            }
                        } label: { Label(item.0, systemImage: item.1) }.buttonStyle(.plain)
                    }
                    Button { model.choose() } label: { Label("Другая папка…", systemImage: "folder.badge.plus") }
                        .buttonStyle(.plain)
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                Button { access.present() } label: {
                    Label("Доступ к диску", systemImage: "lock.shield").frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain).padding(18)
            }
            .navigationSplitViewColumnWidth(min: 186, ideal: 214, max: 250)
        } detail: {
            Group {
                switch model.section {
                case .overview: overview
                case .applications: ApplicationsView(apps: apps)
                case .history:
                    ScrollView { RecentList(model: model, compact: false).padding(28) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RadialGradient(colors: [.cyan.opacity(0.11), .blue.opacity(0.045), .clear],
                               center: .topTrailing, startRadius: 5, endRadius: 660).ignoresSafeArea()
            }
            .toolbar {
                ToolbarItem {
                    Button("Выбрать папку…", systemImage: "folder.badge.plus") { model.choose() }
                        .help("Выбрать папку  ⌘O")
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refresh() }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Хранилище").font(.system(size: 30, weight: .bold))
                        Text("Выбери диск или перетащи папку в окно").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { model.choose() } label: { Label("Выбрать папку", systemImage: "folder") }
                        .controlSize(.large)
                }
                ForEach(model.disks, id: \.path) { url in
                    let saved = model.maps.first { $0.id == url.path }
                    VolumePanel(url: url, saved: saved != nil,
                                open: { model.openOrScan(url) }, refresh: { model.scan(url) })
                }
                RecentList(model: model, compact: true)
                Button { model.section = .applications } label: {
                    HStack(spacing: 15) {
                        Image(systemName: "square.grid.2x2.fill").font(.title2)
                            .foregroundStyle(.white).frame(width: 42, height: 42)
                            .background(.indigo.gradient, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Управление приложениями").font(.headline)
                            Text("Размер программ, связанные файлы и удаление").foregroundStyle(.secondary)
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
                    Text("Занято \(sizeText(used)) из \(sizeText(total))").font(.title3).monospacedDigit()
                    Text("Свободно \(sizeText(free))").foregroundStyle(.secondary)
                }
                HStack {
                    Button(saved ? "Открыть карту" : "Сканировать диск", action: open).primaryAction().controlSize(.large)
                    if saved {
                        Button("Сканировать заново", systemImage: "arrow.clockwise", action: refresh)
                            .labelStyle(.iconOnly).controlSize(.large).help("Сканировать заново")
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
                Text("занято").foregroundStyle(.secondary).font(.callout)
            }
        }.padding(7)
    }
}
