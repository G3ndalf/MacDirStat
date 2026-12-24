#if MACDIRSTAT_CHECKS
import AppKit
import SwiftUI

// A background takes its parent's proposed size without affecting the layout.
// Use real AppKit coordinates without Accessibility access or screen capture.
struct LayoutProbe: NSViewRepresentable {
    let name: String
    final class Marker: NSView {
        var name = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { view.name = name }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Marker, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height, w.isFinite, h.isFinite else { return nil }
        return CGSize(width: w, height: h)
    }
}

@MainActor
private final class RenderedPane {
    let window: NSWindow
    let host: NSHostingView<AnyView>
    var baseline: [String: CGRect] = [:]

    init(_ view: some View, size: CGSize) {
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
        host = NSHostingView(rootView: AnyView(view.transaction { $0.disablesAnimations = true }))
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
    }

    private func frames() -> [String: CGRect] {
        var results = [String: CGRect]()
        func visit(_ view: NSView) {
            if let marker = view as? LayoutProbe.Marker, !marker.bounds.isEmpty {
                var rect = marker.convert(marker.bounds, to: host)
                if !host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
                results[marker.name] = rect
            }
            for child in view.subviews { visit(child) }
        }
        visit(host)
        return results
    }

    func verify(_ state: String, _ expected: [String]) async throws {
        // Wait for the new hierarchy, including the stop/scan transition.
        var last = [String: CGRect]()
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 20_000_000)
            host.layoutSubtreeIfNeeded()
            let current = frames()
            if Set(current.keys) == Set(expected) && current == last { break }
            last = current
        }
        let context = "\(host.bounds.size) \(state)"
        precondition(Set(last.keys) == Set(expected), "\(context) expected \(expected), found \(last)")
        for (name, rect) in last {
            let key = name == "stop" ? "scan" : name == "appsStop" ? "appsAction" : name
            let old = baseline[key] ?? rect
            baseline[key] = old
            precondition(host.bounds.insetBy(dx: -1, dy: -1).contains(rect), "\(context) clipped \(name) \(rect)")
            let limit: CGFloat = ["title", "scan", "appsAction"].contains(key) ? 96 : 200
            let pinned = key == "review" ? host.bounds.height - rect.midY <= 80 : rect.midY <= limit
            precondition(pinned, "\(context) misplaced \(name) \(rect)")
            let horizontal = ["scan", "appsAction", "review"].contains(key) ? rect.midX - old.midX : rect.minX - old.minX
            precondition(abs(horizontal) <= 1.5 && abs(rect.midY - old.midY) <= 1.5,
                         "\(context) \(name) moved from \(old) to \(rect)")
        }
    }
}

@main
struct LayoutChecks {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Layout-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let app = InstalledApp(url: directory, stamp: FileStamp(directory)!, identifier: "local.test",
                               version: "1", bytes: 42, protected: true)
        let items = try ["First", "Second"].map { name -> CleanupItem in
            let url = directory.appendingPathComponent(name, isDirectory: false)
            try Data([1]).write(to: url)
            return CleanupItem(url: url, stamp: CleanupStamp.at(url)!, bytes: 4096, selectable: true)
        }
        let longText = String(repeating: "Очень длинное имя папки / ", count: 15)
        // Detail area after the sidebar and toolbar at minimum and default size.
        for size in [CGSize(width: 678, height: 568), CGSize(width: 906, height: 700)] {
            for mode in [CleanupMode.duplicates, .smart, .developer] {
                let session = CleanupSession()
                session.root = directory.appendingPathComponent(longText, isDirectory: true)
                let pane = RenderedPane(CleanupPane(model: Model(), mode: mode, session: session), size: size)
                defer { pane.window.close() }
                let header = mode == .smart ? ["title"] : mode == .developer ? ["title", "folder"] : ["title", "folder", "minimum"]
                try await pane.verify("\(mode) ready", header + ["scan"])
                session.status = longText
                try await pane.verify("\(mode) running", header + ["stop"])
                session.status = nil
                session.error = longText
                try await pane.verify("\(mode) error", header + ["scan"])
                session.error = nil
                session.report = CleanupReport()
                try await pane.verify("\(mode) empty", header + ["scan", "review"])
                let category: CleanupCategory = mode == .duplicates ? .identical : mode == .smart ? .cache : .derived
                session.report = CleanupReport(groups: [CleanupGroup(category, items)])
                try await pane.verify("\(mode) results", header + ["scan", "review"])
                session.query = "no-matches"
                try await pane.verify("\(mode) filtered", header + ["scan", "review"])
                session.query = ""
                session.selected = [items[1].id: items[1]]
                try await pane.verify("\(mode) selected", header + ["scan", "review"])
                session.reset()
                try await pane.verify("\(mode) reset", header + ["scan"])
            }
            let apps = ApplicationsModel()
            apps.didScan = true
            let pane = RenderedPane(ApplicationsView(apps: apps), size: size)
            defer { pane.window.close() }
            try await pane.verify("apps empty", ["appsAction", "appsSearch"])
            apps.status = longText
            try await pane.verify("apps busy", ["appsStop", "appsSearch"])
            apps.status = nil
            apps.list = [app]
            try await pane.verify("apps results", ["appsAction", "appsSearch"])
            apps.notice = longText
            apps.query = "no-matches"
            try await pane.verify("apps filtered", ["appsAction", "appsSearch"])
            print("PASS  fixed control positions for cleanup, duplicates, developer files and apps at \(size)")
        }
    }
}
#endif
