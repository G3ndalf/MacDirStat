import AppKit
import SwiftUI

struct FileTrashReview: View {
    private let urls: [URL]
    private let policy: FileTrashPolicy
    private let expected: [String: Entry]
    private let validate: FileTrashPolicy.Validator?
    private let validateItem: FileTrashPolicy.ItemValidator?
    private let onMoved: ([URL]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var items: [FileTrashItem] = []
    @State private var failure: String?
    @State private var moved: [URL] = []
    @State private var confirmed = false
    @State private var completed = 0
    @State private var job: Task<FileTrashOutcome, Never>?
    @State private var stopping = false
    @State private var slow = false

    init(urls: [URL], mode: FileTrashMode = .map, expected: [String: Entry] = [:],
         validate: FileTrashPolicy.Validator? = nil, validateItem: FileTrashPolicy.ItemValidator? = nil,
         onMoved: @escaping ([URL]) -> Void) {
        self.urls = urls
        self.policy = FileTrashPolicy(mode: mode)
        self.expected = expected
        self.validate = validate
        self.validateItem = validateItem
        self.onMoved = onMoved
    }

    private var total: Int64 { items.reduce(0) { $0 + $1.bytes } }
    private var busy: Bool { job != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "trash.circle.fill").font(.system(size: 38)).foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Проверка перед удалением", "Review before moving")).font(.title2.bold())
                    Text(L("Выбрано объектов: ", "Items selected: ") + urls.count.formatted()).foregroundStyle(.secondary)
                }
                Spacer()
                if !items.isEmpty { Text(sizeText(total)).font(.title2.monospacedDigit()) }
            }
            if let failure {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(L("Перемещено в Корзину: ", "Moved to Trash: ") + moved.count.formatted(), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).font(.headline)
                        Text(failure).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if !moved.isEmpty {
                            Divider()
                            ForEach(moved, id: \.path) { url in
                                Label(url.path, systemImage: "checkmark").font(.caption).textSelection(.enabled)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
            } else if items.isEmpty {
                ProgressView(L("Проверяю пути и содержимое папок…", "Checking paths and folder contents…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            HStack {
                                Image(systemName: item.stamp.directory ? "folder.fill" : "doc.fill").foregroundStyle(.secondary)
                                Text(item.url.path).font(.callout).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Text(sizeText(item.bytes)).font(.callout.monospacedDigit()).fixedSize()
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                                } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless)
                                    .help(L("Показать в Finder", "Show in Finder")).disabled(busy)
                            }
                            Divider()
                        }
                    }.padding(12)
                }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                if busy {
                    ProgressView(value: Double(completed), total: Double(items.count)) {
                        Text(L("Перемещено: ", "Moved: ") + "\(completed) / \(items.count)")
                    }
                    if stopping || slow {
                        Text(L("Текущая операция macOS должна завершиться. Проверь системные запросы.",
                               "The current macOS operation needs to finish. Check for system prompts."))
                            .foregroundStyle(.secondary).font(.callout)
                    }
                } else {
                    Text(L("Папки попадут в Корзину целиком. Если включена синхронизация, изменения могут затронуть другие устройства. Фактически освобождённый объём после очистки Корзины может отличаться.",
                           "Folders move as a whole. If sync is enabled, changes can affect other devices. Space reclaimed after emptying Trash may vary."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                if busy {
                    Button(L("Остановить после текущего", "Stop after current item")) { stopping = true; job?.cancel() }
                        .disabled(stopping)
                } else {
                    Button(failure == nil ? L("Отмена", "Cancel") : L("Закрыть", "Close")) { finish() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if failure == nil && !items.isEmpty {
                        Button(L("В Корзину…", "Move to Trash…"), role: .destructive) { confirmed = true }
                            .buttonStyle(.borderedProminent).tint(.red)
                    }
                }
            }.controlSize(.large)
        }
        .padding(22).frame(width: 610, height: 465)
        .interactiveDismissDisabled(busy || !moved.isEmpty)
        .task {
            let review = Task.detached(priority: .userInitiated) { [policy, urls, expected] in
                try policy.review(urls, expected: expected)
            }
            do {
                items = try await withTaskCancellationHandler(operation: { try await review.value }, onCancel: { review.cancel() })
            } catch { failure = error.localizedDescription }
        }
        .alert(L("Переместить выбранные объекты в Корзину?", "Move the selected items to Trash?"), isPresented: $confirmed) {
            Button(L("Отмена", "Cancel"), role: .cancel) {}
            Button(L("Переместить", "Move to Trash"), role: .destructive) { start() }
        } message: { Text(L("Объектов: ", "Items: ") + "\(items.count) · " + sizeText(total)) }
    }

    @MainActor private func start() {
        guard !busy, !items.isEmpty else { return }
        let progress: @Sendable (Int) async -> Void = { @MainActor count in completed = count }
        let work = Task.detached(priority: .userInitiated) { [items, validate, validateItem, policy] in
            await policy.move(items, validate: validate, validateItem: validateItem, progress: progress)
        }
        job = work
        Task {
            let timer = Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if !Task.isCancelled { slow = true }
            }
            let result = await work.value
            timer.cancel()
            job = nil
            moved = result.moved
            failure = result.failure
            if result.failure == nil { finish() }
        }
    }

    private func finish() {
        dismiss()
        if !moved.isEmpty { onMoved(moved) }
    }
}
