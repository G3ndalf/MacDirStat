import SwiftUI
import QuickLook

@MainActor
final class FilePreview: ObservableObject {
    @Published var url: URL?
    @Published var failure: String?
    private var check: Task<Void, Never>?

    func open(_ target: URL, entry: Entry) {
        check?.cancel()
        if url == target { url = nil; return }
        check = Task {
            let status = await Task.detached(priority: .userInitiated) {
                if FileTrashPolicy.cloudPath(target) { throw FileActionError.cloud }
                let stamp = try FileTrashStamp(target, ownerOnly: false)
                guard !stamp.directory else { throw FileActionError.unavailable }
                if entry.diskIdentity != nil { try stamp.compare(entry) }
                let metadata = try target.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey])
                guard metadata.isUbiquitousItem != true, metadata.volumeIsLocal == true,
                      FileManager.default.isReadableFile(atPath: target.path) else { throw FileActionError.unavailable }
            }.result
            guard !Task.isCancelled else { return }
            switch status {
            case .success: url = target
            case .failure(let issue):
                failure = (issue as? FileActionError) == .cloud
                    ? L("Просматривай облачные файлы в Finder, чтобы управлять загрузкой.", "Preview cloud files in Finder to control downloads.")
                    : issue.localizedDescription
            }
        }
    }

    func close() { check?.cancel(); url = nil }
}

struct FilePreviewPanel: ViewModifier {
    @ObservedObject var preview: FilePreview
    func body(content: Content) -> some View {
        content.quickLookPreview($preview.url)
            .onDisappear { preview.close() }
            .alert("Quick Look", isPresented: Binding(get: { preview.failure != nil }, set: { if !$0 { preview.failure = nil } })) {
                Button("OK") { preview.failure = nil }
            } message: { Text(preview.failure ?? "") }
    }
}
