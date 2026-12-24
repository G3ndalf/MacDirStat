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
                    Text(L("Полный доступ к диску", "Full Disk Access")).font(.title.bold())
                    Text(L("Для сканирования всего Mac", "For scanning your entire Mac")).foregroundStyle(.secondary)
                }
            }
            Text(L("Разрешение открывает доступ к личным данным, включая почту и сообщения. Права пользователя и другие ограничения macOS остаются в силе. Сканер диска читает имена и метаданные файлов.", "This permits access to private data including Mail and Messages. Other macOS restrictions still apply. The disk scanner reads file names and metadata."))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                step(1, L("Открой «Системные настройки» → «Конфиденциальность и безопасность» → «Полный доступ к диску».", "Open System Settings → Privacy & Security → Full Disk Access."))
                step(2, L("Включи MacDirStat. Если его нет в списке, нажми «+» и выбери эту копию приложения.", "Enable MacDirStat. If it isn’t listed, click + and select this copy of the app."))
                Button(L("Показать приложение в Finder", "Show App in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }.buttonStyle(.link).padding(.leading, 32)
                step(3, L("После изменения прав перезапусти MacDirStat и обнови карту через ⌘R.", "Restart MacDirStat after changing permissions and refresh your map with ⌘R."))
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            if access.failed {
                Text(L("Не удалось открыть настройки. Перейди в раздел вручную по инструкции выше.", "Couldn’t open settings. Follow the instructions above to open them manually."))
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(access.openedSettings ? L("Продолжить", "Continue") : L("Позже", "Later")) { access.finish() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(access.openedSettings ? L("Открыть настройки ещё раз", "Reopen Settings") : L("Открыть настройки", "Open Settings")) {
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
