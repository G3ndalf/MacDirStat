import SwiftUI
import AppKit

@main
struct MacDirStatApp: App {
    @StateObject private var model = Model(archive: .live)
    @StateObject private var apps = ApplicationsModel()
    @StateObject private var access = DiskAccess()
    @StateObject private var monitor = StorageMonitor()
    @StateObject private var updates = UpdateCenter()
    @AppStorage("menuMonitor") private var showMonitor = false
    @AppStorage("interfaceLanguage") private var language = "auto"
    @AppStorage("appearance") private var appearance = "system"
    @State private var launched = false
    private var theme: ColorScheme? { appearance == "dark" ? .dark : appearance == "light" ? .light : nil }

    var body: some Scene {
        Window("MacDirStat", id: "main") {
            MainView(access: access, model: model, apps: apps, monitor: monitor, updates: updates)
                .id(language)
                .environment(\.locale, Locale(identifier: appEnglish ? "en" : "ru"))
                .preferredColorScheme(theme)
                .frame(minWidth: 930, minHeight: 620)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.flush()
                }
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                    guard !launched else { return }
                    launched = true
                    apps.onMoved = { [weak model] urls in model?.refreshChangedPaths(urls) }
                    monitor.start(updates: updates)
                    access.presentIfNeeded()
                    let args = CommandLine.arguments
                    if let pos = args.firstIndex(of: "--scan"), args.indices.contains(pos + 1) {
                        model.scan(URL(fileURLWithPath: args[pos + 1]))
                    }
                }
        }
        .defaultSize(width: 1120, height: 750)
        .commands {
            CommandGroup(after: .appSettings) {
                Button(L("Настройки…", "Settings…")) {
                    model.home()
                    model.section = .preferences
                }.keyboardShortcut(",").disabled(model.showIssues || access.presented || model.loadingMap || model.progress != nil)
                Button(L("Полный доступ к диску…", "Full Disk Access…")) { access.present() }
                    .disabled(model.showIssues || access.presented)
            }
            CommandGroup(replacing: .newItem) {
                Button(L("Выбрать папку…", "Choose Folder…")) { model.choose() }.keyboardShortcut("o")
                Button(L("Сканировать заново", "Rescan")) { if let url = model.source { model.scan(url) } }
                    .keyboardShortcut("r").disabled(model.source == nil || model.progress != nil)
                Button(L("На уровень выше", "Go Up")) { model.jump(model.stack.count - 2) }
                    .keyboardShortcut(.upArrow).disabled(model.homeVisible || model.stack.count < 2)
                Button(L("Показать в Finder", "Show in Finder")) { model.reveal(model.selected) }
                    .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model.homeVisible || model.level == nil)
            }
        }

        MenuBarExtra(isInserted: $showMonitor) {
            MonitorPanel(monitor: monitor, model: model).id(language).preferredColorScheme(theme)
        } label: {
            Label("MacDirStat", systemImage: "internaldrive.fill")
        }.menuBarExtraStyle(.window)
    }
}

struct MainView: View {
    @ObservedObject var access: DiskAccess
    @ObservedObject var model: Model
    @ObservedObject var apps: ApplicationsModel
    @ObservedObject var monitor: StorageMonitor
    @ObservedObject var updates: UpdateCenter
    var body: some View {
        Group {
            if model.loadingMap {
                VStack(spacing: 18) {
                    ProgressView().controlSize(.large)
                    Text(L("Открываю сохранённую карту", "Opening saved map")).font(.title2.bold())
                    Button(L("Отмена", "Cancel")) { model.cancel() }.keyboardShortcut(.cancelAction)
                }
            } else if let progress = model.progress, !model.previewVisible {
                VStack(spacing: 18) {
                    ProgressView().controlSize(.large)
                    Text(progress.inCloud ? L("Сканирование облачной папки", "Scanning cloud storage") : L("Сканирование", "Scanning")).font(.largeTitle.bold())
                    Text(L("\(sizeText(progress.bytes, detailed: true))  ·  Файлов: \(progress.files.formatted())", "\(sizeText(progress.bytes, detailed: true))  ·  \(progress.files.formatted()) files"))
                        .font(.title2.monospacedDigit())
                    ScanSpeed(progress: progress)
                    Text(progress.folder).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).frame(maxWidth: 550)
                    Button(L("Остановить", "Stop")) { model.cancel() }.keyboardShortcut(.cancelAction)
                        .controlSize(.large).padding(.top, 8)
                }.padding(35)
            } else if !model.homeVisible, let level = model.level {
                VStack(spacing: 0) {
                    if let result = model.result, !result.pending.isEmpty {
                        CloudStatus(model: model, pending: result.pending)
                        Divider()
                    }
                    if model.result?.adjusted == true {
                        Label(L("Перенесённые пути убраны. Новое сканирование учтёт Корзину.",
                                "Moved paths removed. Rescan to include the Trash."), systemImage: "trash")
                            .font(.callout).foregroundStyle(.secondary).padding(8)
                    }
                    Explorer(model: model, level: level).id(level.id)
                }
            } else {
                Dashboard(model: model, access: access, apps: apps, monitor: monitor, updates: updates)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if model.dropping { RoundedRectangle(cornerRadius: 16).stroke(Color.accentColor, lineWidth: 4).padding(5) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.refreshing, model.progress == nil, !model.loadingMap, !apps.removing,
                  urls.count == 1, let url = urls.first, url.isFileURL,
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
            model.openOrScan(url)
            return true
        } isTargeted: { model.dropping = $0 }
        .toolbar {
            if !model.homeVisible && model.level != nil && (model.progress == nil || model.previewVisible) {
                ToolbarItemGroup(placement: .navigation) {
                    Button(L("Начальный экран", "Home"), systemImage: "house") { model.home() }
                    Button(L("Назад", "Back"), systemImage: "chevron.left") { model.jump(model.stack.count - 2) }
                        .disabled(model.stack.count <= 1)
                }
                ToolbarItem(placement: .principal) {
                    Picker(L("Режим", "View"), selection: Binding(get: { model.level?.absolute ?? false }, set: model.largest)) {
                        Text(L("Все папки", "All folders")).tag(false)
                        Text(L("Крупные файлы", "Large files")).tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 252)
                }
                ToolbarItemGroup {
                    Button(L("Обновить", "Refresh"), systemImage: "arrow.clockwise") {
                        if let url = model.source { model.scan(url) }
                    }.disabled(model.progress != nil)
                    Button(L("Выбрать папку…", "Choose Folder…"), systemImage: "folder.badge.plus") { model.choose() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if model.refreshing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L("Обновляю сохранённые карты…", "Updating saved maps…"))
                }.padding(9).background(.regularMaterial, in: Capsule())
            }
            if let message = model.saveWarning {
                HStack { Text(message); Spacer(); Button(L("Закрыть", "Close")) { model.saveWarning = nil } }
                    .padding(10).background(.regularMaterial)
            }
        }
        .alert(L("Не удалось открыть карту", "Can’t open the map"), isPresented: Binding(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } }
        )) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        .sheet(isPresented: $access.presented) { AccessView(access: access) }
        .sheet(isPresented: $model.showIssues) {
            ScanIssuesView(model: model, access: access)
        }
    }
}

struct ScanSpeed: View {
    let progress: ScanProgress

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let age = (DispatchTime.now().uptimeNanoseconds - progress.updated) / 1_000_000_000
            if age >= 2 {
                Text(L("Ожидание ответа файловой системы · \(age) с", "Waiting for the file system · \(age) s"))
            } else if progress.filesPerSecond > 0 {
                Text(L("\(progress.filesPerSecond.formatted()) файлов/с", "\(progress.filesPerSecond.formatted()) files/s"))
            } else {
                Text(L("Подсчёт файлов…", "Counting files…"))
            }
        }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
    }
}

struct CloudStatus: View {
    @ObservedObject var model: Model
    let pending: [String]
    var body: some View {
        HStack(spacing: 12) {
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("Облачные папки ещё не учтены", "Cloud folders not counted yet")).fontWeight(.medium)
                        ScanSpeed(progress: progress)
                    }
                    Text(progress.folder).lineLimit(1).truncationMode(.middle)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("Завершить без них", "Finish without them")) { model.cancel() }
            } else if model.completed != nil {
                Image(systemName: "checkmark.icloud")
                Text(L("Сканирование завершено. На карте пока нет облачных папок.", "Scan complete. This view doesn’t yet include cloud data."))
                Spacer()
                Button(L("Показать полный результат", "Show full results")) { model.showComplete() }.buttonStyle(.borderedProminent)
            } else if model.result?.excludedCloud == true {
                Image(systemName: "icloud.slash")
                Text(L("Облачные папки пропущены по настройке. Изменить это можно в настройках сканирования.",
                       "Cloud folders were skipped by preference. You can change this in Settings."))
                Spacer()
            } else {
                Image(systemName: "icloud.slash")
                Text(L("Облачные папки не учтены (\(pending.count))", "Cloud folders excluded (\(pending.count))")).fontWeight(.medium)
                Spacer()
                Button(L("Сканировать заново", "Rescan")) { if let url = model.source { model.scan(url) } }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 11)
        .background(Color.accentColor.opacity(0.08))
        .help(pending.joined(separator: "\n"))
    }
}
