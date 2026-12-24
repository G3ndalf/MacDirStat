import Foundation

// Advisory path labels, not a check of SIP or a guarantee of deletability.
enum PathWarning: String {
    case system = "Система"
    case support = "Служебные данные"
    case application = "Приложение"

    var title: String {
        switch self {
        case .system: return L(rawValue, "System")
        case .support: return L(rawValue, "Support data")
        case .application: return L(rawValue, "Application")
        }
    }

    var message: String {
        switch self {
        case .system: return L("Системный путь macOS. Не удаляй файлы вручную.", "macOS system path. Avoid deleting files here manually.")
        case .support: return L("Здесь могут храниться настройки и данные приложений. Не удаляй их без проверки.", "This location may contain app settings or data. Check before deleting.")
        case .application: return L("Файлы приложений. Удаление отдельных компонентов может нарушить работу программы.", "App files. Removing individual components could break the app.")
        }
    }

    static func at(_ url: URL) -> Self? {
        var parts = url.pathComponents.dropFirst()
        if parts.starts(with: ["System", "Volumes", "Data"]) {
            parts = parts.dropFirst(3)
            if parts.isEmpty { return .system }
        }
        guard let first = parts.first else { return nil }
        switch first {
        case "System", "bin", "sbin", "dev", "etc", "cores", "mach_kernel", "vm", "net":
            return .system
        case "usr":
            return parts.dropFirst().first == "local" ? .support : .system
        case "var", "private", "tmp":
            return .system
        case "Library", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100", ".vol", "opt":
            return .support
        case "Applications":
            return .application
        case "Users":
            let home = parts.dropFirst(2)
            if home.first == "Applications" { return .application }
            if home.first == "Library" {
                // User documents in synced storage aren't macOS internals.
                if let child = home.dropFirst().first, ["Mobile Documents", "CloudStorage"].contains(child) {
                    return nil
                }
                return .support
            }
        default: break
        }
        return nil
    }
}
