import SwiftUI
import AppKit

// This flag records only that the introduction was shown. macOS owns the grant.
@MainActor
final class DiskAccess: ObservableObject {
    private let defaults: UserDefaults
    private let key = "didReviewDiskAccess"
    @Published var presented = false
    @Published var openedSettings = false
    @Published var failed = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func presentIfNeeded() {
        if !defaults.bool(forKey: key) { present() }
    }

    func present() {
        openedSettings = false
        failed = false
        presented = true
    }

    func finish() {
        defaults.set(true, forKey: key)
        presented = false
    }

    func openSettings() {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        guard let url = URL(string: address), NSWorkspace.shared.open(url) else {
            failed = true
            return
        }
        // Settings can quit and relaunch the app immediately after approval.
        defaults.set(true, forKey: key)
        failed = false
        openedSettings = true
    }
}

struct AccessView: View {
    @ObservedObject var access: DiskAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "lock.shield.fill").font(.system(size: 38)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Полный доступ к диску").font(.title.bold())
                    Text("Для сканирования всего Mac").foregroundStyle(.secondary)
                }
            }
            Text("Разрешение открывает доступ к личным данным, включая почту и сообщения. Права пользователя и другие ограничения macOS остаются в силе. Сканер диска читает имена и размеры файлов.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Открой «Системные настройки» → «Конфиденциальность и безопасность» → «Полный доступ к диску».")
                step(2, "Включи MacDirStat. Если его нет в списке, нажми «+» и выбери эту копию приложения.")
                Button("Показать приложение в Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }.buttonStyle(.link).padding(.leading, 32)
                step(3, "После изменения прав перезапусти MacDirStat и обнови карту через ⌘R.")
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            if access.failed {
                Text("Не удалось открыть настройки. Перейди в раздел вручную по инструкции выше.")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(access.openedSettings ? "Продолжить" : "Позже") { access.finish() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(access.openedSettings ? "Открыть настройки ещё раз" : "Открыть настройки") {
                    access.openSettings()
                }
                .buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }.padding(26).frame(width: 520).interactiveDismissDisabled()
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(n)).font(.callout.bold()).foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 22).background(Color.accentColor.opacity(0.12), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
