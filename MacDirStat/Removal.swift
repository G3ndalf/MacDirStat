import AppKit
import Darwin

enum RemovalStage: Equatable, Sendable {
    case checking, package, data(String)

    var title: String {
        switch self {
        case .checking: return "Проверяю приложение и выбранные файлы…"
        case .package: return "Жду подтверждения переноса от macOS…"
        case .data(let name): return "Переношу в Корзину · " + name
        }
    }
}

enum RemovalIssue: LocalizedError, Equatable {
    case running, cancelled, unverified
    case denied(String), other(String)

    static func describe(_ error: Error) -> RemovalIssue {
        if let issue = error as? RemovalIssue { return issue }
        if let failure = error as? CatalogFailure { return .other(failure.message) }
        let root = error as NSError
        var current = root
        for _ in 0..<5 {
            let code = current.code
            if (current.domain == NSCocoaErrorDomain && code == CocoaError.userCancelled.rawValue) ||
                (current.domain == NSOSStatusErrorDomain && code == -128) ||
                (current.domain == NSPOSIXErrorDomain && code == ECANCELED) { return .cancelled }
            if (current.domain == NSCocoaErrorDomain && [CocoaError.fileWriteNoPermission.rawValue,
                    CocoaError.fileReadNoPermission.rawValue].contains(code)) ||
                (current.domain == NSPOSIXErrorDomain && (code == EPERM || code == EACCES)) ||
                (current.domain == NSOSStatusErrorDomain && code == -54) {
                return .denied("\(current.domain) \(code)")
            }
            guard let cause = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = cause
        }
        return .other("\(root.localizedDescription) (\(root.domain) \(root.code))")
    }

    var errorDescription: String? {
        switch self {
        case .running: return "Приложение ещё работает. Сохрани изменения и закрой его через ⌘Q."
        case .cancelled: return "Перенос отменён. Выбранные данные остались на месте."
        case .unverified: return "Не удалось подтвердить перенос приложения. Проверь его в Finder и обнови список. Выбранные данные не затронуты."
        case .denied(let detail):
            return "macOS не разрешила перенос. Проверь MacDirStat в разделе «Конфиденциальность и безопасность» → «Управление приложениями». Можно также открыть приложение в Finder и нажать ⌘⌫. \(detail)"
        case .other(let text): return text
        }
    }
}

@MainActor
enum SystemTrash {
    static func running(_ app: InstalledApp) -> Bool {
        NSWorkspace.shared.runningApplications.contains { process in
            !process.isTerminated && (process.bundleIdentifier?.lowercased() == app.identifier.lowercased()
                || process.bundleURL?.standardizedFileURL.path == app.id)
        }
    }

    // Only the exact installed copy may receive a normal quit request.
    static func instance(_ app: InstalledApp) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            !$0.isTerminated && $0.bundleIdentifier?.lowercased() == app.identifier.lowercased()
                && $0.bundleURL?.standardizedFileURL.path == app.id
        }
    }

    // Finder may wait for authentication. Keep the system call off the UI actor.
    nonisolated static func recycle(_ url: URL) async throws -> URL {
        let moved = try await NSWorkspace.shared.recycle([url])
        guard let entry = moved.first(where: { $0.key.isFileURL && $0.key.path == url.path })
        else { throw RemovalIssue.unverified }
        return entry.value
    }
}
