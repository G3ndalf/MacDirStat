import Foundation
import Darwin

// Keep counts for the entire scan. A busy system directory must not consume
// the sample budget for user files or for unrelated I/O errors.
struct ScanIssues: Codable, Sendable {
    enum Area: String, Codable, CaseIterable, Sendable {
        case home, other, failures, system, templates

        var title: String {
            switch self {
            case .home: return "Моя домашняя папка"
            case .other: return "Другие расположения"
            case .failures: return "Другие ошибки чтения"
            case .system: return "Система и общая библиотека"
            case .templates: return "Шаблоны macOS"
            }
        }

        static func classify(_ path: String, code: Int32, home: String) -> Area {
            guard code == EACCES || code == EPERM else { return .failures }
            let prefix = "/System/Volumes/Data"
            let location = path.hasPrefix(prefix + "/") ? String(path.dropFirst(prefix.count)) : path
            if location == home || location.hasPrefix(home + "/") { return .home }
            if location == "/System/Library/Templates" || location.hasPrefix("/System/Library/Templates/") {
                return .templates
            }
            switch location.split(separator: "/", maxSplits: 1).first {
            case "System", "Library", "usr", "private", "bin", "sbin", "dev", "etc", "var", "cores":
                return .system
            default: return .other
            }
        }
    }

    struct Bucket: Codable, Sendable {
        var count = 0
        var examples: [String] = []
    }

    private(set) var areas: [Area: Bucket] = [:]
    private(set) var denied = 0
    private(set) var restricted = 0
    var total: Int { areas.values.reduce(0) { $0 + $1.count } }
    var samples: [String] { Area.allCases.flatMap { areas[$0]?.examples ?? [] } }
    var onlySystem: Bool {
        total > 0 && areas.keys.allSatisfy { $0 == .system || $0 == .templates }
    }

    mutating func record(_ path: String, code: Int32, home: String) {
        let area = Area.classify(path, code: code, home: home)
        if code == EACCES { denied += 1 }
        if code == EPERM { restricted += 1 }
        areas[area, default: Bucket()].count += 1
        if areas[area, default: Bucket()].count <= 50 {
            let reason: String
            switch code {
            case EACCES: reason = "Недостаточно прав пользователя (EACCES)"
            case EPERM: reason = "macOS запретила операцию (EPERM)"
            default: reason = String(cString: strerror(code)) + " (\(code))"
            }
            areas[area, default: Bucket()].examples.append(path + " — " + reason)
        }
    }
}
