import AppKit
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var access: DiskAccess
    @ObservedObject var monitor: StorageMonitor
    @ObservedObject var updates: UpdateCenter
    @AppStorage("interfaceLanguage") private var language = "auto"
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("excludeCloud") private var excludeCloud = false
    @AppStorage("menuMonitor") private var menu = false
    @AppStorage("lowSpaceAlerts") private var alerts = false
    @AppStorage("lowSpaceGB") private var threshold = 10
    @AppStorage("checkGitHub") private var automatic = false
    @AppStorage("autoFetchDMG") private var fetch = false
    @State private var requesting = false
    var body: some View {
        Form {
            Section(L("Интерфейс", "Interface")) {
                Picker(L("Язык", "Language"), selection: $language) {
                    Text(L("Системный", "System")).tag("auto")
                    Text("Русский").tag("ru")
                    Text("English").tag("en")
                }
                Picker(L("Оформление", "Appearance"), selection: $appearance) {
                    Text(L("Системное", "System")).tag("system")
                    Text(L("Светлое", "Light")).tag("light")
                    Text(L("Тёмное", "Dark")).tag("dark")
                }.pickerStyle(.segmented)
            }
            Section(L("Сканирование", "Scanning")) {
                Toggle(L("Пропускать iCloud Drive и CloudStorage", "Skip iCloud Drive and CloudStorage"), isOn: $excludeCloud)
                Text(L("Применится при следующем сканировании. Локальные копии в этих папках тоже будут пропущены.", "Applies to the next scan. This also skips local copies in those folders."))
                    .foregroundStyle(.secondary)
                Button(L("Полный доступ к диску…", "Full Disk Access…")) { access.present() }
            }
            Section(L("Мониторинг", "Monitoring")) {
                Toggle(L("Показывать диск в строке меню", "Show storage in the menu bar"), isOn: $menu)
                Toggle(L("Предупреждать, если мало места", "Warn me about low storage"), isOn: Binding(get: { alerts }, set: { enabled in
                    if enabled {
                        requesting = true
                        Task {
                            alerts = await monitor.enableAlerts()
                            requesting = false
                            monitor.refresh()
                        }
                    } else { alerts = false }
                })).disabled(requesting)
                if alerts {
                    Stepper(L("Меньше \(threshold) ГБ", "Below \(threshold) GB"), value: $threshold, in: 1...250)
                        .onChange(of: threshold) { _,_ in monitor.refresh() }
                }
                if let warning = monitor.warning { Text(warning).foregroundStyle(.orange) }
                Text(L("Пока приложение работает, оно измеряет свободное место каждые пять минут. Значения за двое суток хранятся на Mac.", "While running, the app checks free space every five minutes and keeps two days of readings on this Mac."))
                    .foregroundStyle(.secondary)
            }
            Section(L("Обновления", "Updates") + " · MacDirStat " + updates.installed) {
                Toggle(L("Проверять GitHub раз в день", "Check GitHub daily"), isOn: $automatic)
                    .onChange(of: automatic) { _, on in
                        if on { Task { await updates.check() } } else { fetch = false }
                    }
                Toggle(L("Скачивать проверенные обновления автоматически", "Download verified updates automatically"), isOn: $fetch)
                    .disabled(!automatic)
                Text(L("Запросы к GitHub не содержат данных сканирования. Перед установкой проверь источник. Контрольная сумма образа не заменяет подпись Apple.", "GitHub requests contain no scan data. Check the source before installing. The checksum does not replace Apple code signing."))
                    .foregroundStyle(.secondary)
                if !updates.status.isEmpty { Text(updates.status).textSelection(.enabled) }
                HStack {
                    Button(L("Проверить сейчас", "Check now")) { Task { await updates.check() } }.disabled(updates.busy)
                    if updates.busy { ProgressView().controlSize(.small) }
                    if let file = updates.downloaded {
                        Button(L("Показать в Finder", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    } else if updates.available?.installer != nil {
                        Button(L("Скачать DMG", "Download DMG")) { Task { await updates.download() } }.disabled(updates.busy)
                    }
                    Spacer()
                    Link("GitHub Releases", destination: PublicRelease.releasesURL)
                }
            }
        }.formStyle(.grouped).navigationTitle(L("Настройки", "Settings"))
    }
}
