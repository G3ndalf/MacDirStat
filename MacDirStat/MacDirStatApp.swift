import SwiftUI
import AppKit

@main
struct MacDirStatApp: App {
    @StateObject private var model = Model(archive: .live)
    @StateObject private var apps = ApplicationsModel()
    @StateObject private var access = DiskAccess()
    var body: some Scene {
        Window("MacDirStat", id: "main") {
            MainView(access: access, model: model, apps: apps)
                .frame(minWidth: 930, minHeight: 620)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.flush()
                }
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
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
                Button("Полный доступ к диску…") { access.present() }
                    .keyboardShortcut(",").disabled(model.showIssues || access.presented)
            }
            CommandGroup(replacing: .newItem) {
                Button("Выбрать папку…") { model.choose() }.keyboardShortcut("o")
                Button("Сканировать заново") { if let url = model.source { model.scan(url) } }
                    .keyboardShortcut("r").disabled(model.source == nil || model.progress != nil)
                Button("На уровень выше") { model.jump(model.stack.count - 2) }
                    .keyboardShortcut(.upArrow).disabled(model.homeVisible || model.stack.count < 2)
                Button("Показать в Finder") { model.reveal(model.selected) }
                    .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(model.homeVisible || model.level == nil)
            }
        }
    }
}

struct MainView: View {
    @ObservedObject var access: DiskAccess
    @ObservedObject var model: Model
    @ObservedObject var apps: ApplicationsModel
    var body: some View {
        Group {
            if model.loadingMap {
                VStack(spacing: 18) {
                    ProgressView().controlSize(.large)
                    Text("Открываю сохранённую карту").font(.title2.bold())
                    Button("Отмена") { model.cancel() }.keyboardShortcut(.cancelAction)
                }
            } else if let progress = model.progress, !model.previewVisible {
                VStack(spacing: 18) {
                    ProgressView().controlSize(.large)
                    Text(progress.inCloud ? "Сканирование облачной папки" : "Сканирование").font(.largeTitle.bold())
                    Text("\(sizeText(progress.bytes, detailed: true))  ·  Файлов: \(progress.files.formatted())")
                        .font(.title2.monospacedDigit())
                    ScanSpeed(progress: progress)
                    Text(progress.folder).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).frame(maxWidth: 550)
                    Button("Остановить") { model.cancel() }.keyboardShortcut(.cancelAction)
                        .controlSize(.large).padding(.top, 8)
                }.padding(35)
            } else if !model.homeVisible, let level = model.level {
                VStack(spacing: 0) {
                    if let result = model.result, !result.pending.isEmpty {
                        CloudStatus(model: model, pending: result.pending)
                        Divider()
                    }
                    Explorer(model: model, level: level).id(level.id)
                }
            } else {
                Dashboard(model: model, access: access, apps: apps)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if model.dropping { RoundedRectangle(cornerRadius: 16).stroke(Color.accentColor, lineWidth: 4).padding(5) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            model.openOrScan(url)
            return true
        } isTargeted: { model.dropping = $0 }
        .toolbar {
            if !model.homeVisible && model.level != nil && (model.progress == nil || model.previewVisible) {
                ToolbarItemGroup(placement: .navigation) {
                    Button("Начальный экран", systemImage: "house") { model.home() }
                    Button("Назад", systemImage: "chevron.left") { model.jump(model.stack.count - 2) }
                        .disabled(model.stack.count <= 1)
                }
                ToolbarItem(placement: .principal) {
                    Picker("Режим", selection: Binding(get: { model.level?.absolute ?? false }, set: model.largest)) {
                        Text("Все папки").tag(false)
                        Text("Крупные файлы").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 252)
                }
                ToolbarItemGroup {
                    Button("Обновить", systemImage: "arrow.clockwise") {
                        if let url = model.source { model.scan(url) }
                    }.disabled(model.progress != nil)
                    Button("Выбрать папку…", systemImage: "folder.badge.plus") { model.choose() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let message = model.saveWarning {
                HStack { Text(message); Spacer(); Button("Закрыть") { model.saveWarning = nil } }
                    .padding(10).background(.regularMaterial)
            }
        }
        .alert("Не удалось открыть карту", isPresented: Binding(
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
                Text("Ожидание ответа файловой системы · \(age) с")
            } else if progress.filesPerSecond > 0 {
                Text("\(progress.filesPerSecond.formatted()) файлов/с")
            } else {
                Text("Подсчёт файлов…")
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
                        Text("Облачные папки ещё не учтены").fontWeight(.medium)
                        ScanSpeed(progress: progress)
                    }
                    Text(progress.folder).lineLimit(1).truncationMode(.middle)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Завершить без них") { model.cancel() }
            } else if model.completed != nil {
                Image(systemName: "checkmark.icloud")
                Text("Сканирование завершено. На карте пока нет облачных папок.")
                Spacer()
                Button("Показать полный результат") { model.showComplete() }.buttonStyle(.borderedProminent)
            } else {
                Image(systemName: "icloud.slash")
                Text("Облачные папки не учтены (\(pending.count))").fontWeight(.medium)
                Spacer()
                Button("Сканировать заново") { if let url = model.source { model.scan(url) } }
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 11)
        .background(Color.accentColor.opacity(0.08))
        .help(pending.joined(separator: "\n"))
    }
}
