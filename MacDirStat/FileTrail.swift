import AppKit
import SwiftUI

struct FileTrail {
    let url: URL
    let isFile: Bool
    let folders: [URL]

    init(url: URL, isFile: Bool) {
        self.url = url
        self.isFile = isFile
        var path = isFile ? url.deletingLastPathComponent() : url
        var parents = [path]
        while path.path != "/" && !path.path.isEmpty {
            path.deleteLastPathComponent()
            parents.append(path)
        }
        folders = parents.reversed()
    }

    static func inside(_ url: URL, root: URL) -> Bool {
        url.pathComponents.starts(with: root.pathComponents)
    }

    // Reconstruct real levels from the scan, including when viewing a virtual
    // "largest files" or "remaining" level. Never rescan an ancestor.
    static func levels(to folder: URL, from root: Level) -> [Level]? {
        guard inside(folder, root: root.url) else { return nil }
        var result = [root]
        var current = root
        for part in folder.pathComponents.dropFirst(root.url.pathComponents.count) {
            guard let entry = current.entries.first(where: { $0.name == part && $0.children != nil })
            else { return nil }
            current = Level(entry, url: current.path(entry), title: part)
            result.append(current)
        }
        return result
    }

    static func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    static func inFinder(_ folder: URL) {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
    }
}

extension Model {
    func navigate(to folder: URL, file: URL?) {
        guard let root = stack.first, let route = FileTrail.levels(to: folder, from: root) else {
            FileTrail.inFinder(folder)
            return
        }
        stack = route
        hover = nil
        selected = nil
        if let file, file.deletingLastPathComponent().path == folder.path {
            selected = level?.entries.first { $0.children == nil && $0.name == file.lastPathComponent }
        }
    }
}

struct FolderChoices: View {
    @ObservedObject var model: Model
    let trail: FileTrail
    var body: some View {
        ForEach(trail.folders.reversed(), id: \.path) { folder in
            let inside = model.stack.first.map { FileTrail.inside(folder, root: $0.url) } ?? false
            Button {
                model.navigate(to: folder, file: trail.isFile ? trail.url : nil)
            } label: {
                Label(folder.path + (inside ? "" : "  ↗ Finder"), systemImage: inside ? "folder" : "arrow.up.forward.square")
            }
        }
    }
}

struct ItemActions: View {
    @ObservedObject var model: Model
    let level: Level
    let entry: Entry

    var body: some View {
        let url = level.path(entry)
        let trail = FileTrail(url: url, isFile: entry.children == nil)
        if let warning = PathWarning.at(url) {
            Label(warning.rawValue + " · Не удаляй без проверки", systemImage: "exclamationmark.shield.fill")
            Divider()
        }
        Button("Показать в Finder") { model.reveal(entry) }
        Button("Скопировать путь") { FileTrail.copy(url) }
        Menu("Перейти к папке") { FolderChoices(model: model, trail: trail) }
    }
}

struct PathBar: View {
    @ObservedObject var model: Model
    let trail: FileTrail
    var body: some View {
        HStack(spacing: 8) {
            Menu {
                FolderChoices(model: model, trail: trail)
            } label: {
                Label("Все папки пути", systemImage: "list.bullet.indent")
            }
            .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
            .help("Все папки пути")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(trail.folders, id: \.path) { folder in
                        component(folder)
                        if trail.isFile || folder.path != trail.url.path {
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    if trail.isFile {
                        Text(trail.url.lastPathComponent).fontWeight(.medium).help(trail.url.path)
                    }
                }.lineLimit(1).fixedSize().padding(.horizontal, 2).frame(height: 32)
            }
            .defaultScrollAnchor(.trailing)
            .id(trail.url.path)
            .frame(height: 32)
            Button { FileTrail.copy(trail.url) } label: {
                Label("Скопировать путь", systemImage: "doc.on.doc")
            }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Скопировать путь\n" + trail.url.path)
        }
    }

    private func component(_ folder: URL) -> some View {
        let inside = model.stack.first.map { FileTrail.inside(folder, root: $0.url) } ?? false
        let title = folder.path == "/" ? "/" : folder.lastPathComponent
        return Button {
            model.navigate(to: folder, file: trail.isFile ? trail.url : nil)
        } label: {
            HStack(spacing: 3) {
                if folder.path == "/" { Image(systemName: "internaldrive") }
                Text(title)
                if !inside { Image(systemName: "arrow.up.forward").font(.caption2) }
            }
        }
        .buttonStyle(.link)
        .help((inside ? "Перейти в MacDirStat" : "Открыть в Finder") + "\n" + folder.path)
        .contextMenu {
            Button("Открыть в Finder") { FileTrail.inFinder(folder) }
            Button("Скопировать путь") { FileTrail.copy(folder) }
        }
    }
}
