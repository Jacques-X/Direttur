import AppKit
import PDFKit
import SwiftUI

/// The small window that merges PDFs and images into one PDF: the files in the order they were dragged,
/// drag to reorder, then Merge. The result is saved as "Merged.pdf" next to the first file.
@MainActor
enum MergeWindow {
    private static var windows: [NSWindow] = []

    static func open(_ urls: [URL], onMerged: @escaping @MainActor (URL) -> Void = { _ in }) {
        guard FileAction.canMerge(urls) else { return }
        let model = MergeModel(urls: urls)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Merge into PDF"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(rootView: MergeView(model: model, merge: { [weak window] order in
            model.isMerging = true
            Task.detached(priority: .userInitiated) {
                do {
                    let result = try FileConverter.mergePDF(order)
                    await MainActor.run {
                        let pages = result.pages == 1 ? "1 page" : "\(result.pages) pages"
                        Toast.shared.show("Saved \(result.url.lastPathComponent) (\(pages))", symbol: "checkmark.circle.fill")
                        onMerged(result.url)
                        window?.close()
                    }
                } catch {
                    await MainActor.run {
                        model.isMerging = false
                        Toast.shared.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill")
                    }
                }
            }
        }, cancel: { [weak window] in
            window?.close()
        }))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            window.setFrameOrigin(CGPoint(x: area.midX - 230, y: area.midY - 190))
        }
        windows.append(window)
        let id = ObjectIdentifier(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            Task { @MainActor in MergeWindow.windows.removeAll { ObjectIdentifier($0) == id } }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class MergeModel: ObservableObject {
    @Published var urls: [URL]
    @Published var isMerging = false
    /// Page counts of the PDFs (images are one page each).
    let pageCounts: [URL: Int]

    init(urls: [URL]) {
        self.urls = urls
        var counts: [URL: Int] = [:]
        for url in urls where FileFamily.of(url) == .pdf {
            counts[url] = PDFDocument(url: url)?.pageCount ?? 0
        }
        pageCounts = counts
    }

    var totalPages: Int {
        urls.reduce(0) { $0 + (pageCounts[$1] ?? 1) }
    }
}

struct MergeView: View {
    @ObservedObject var model: MergeModel
    let merge: @MainActor ([URL]) -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Merge into one PDF").font(.headline)
                Text("Drag files to change the order. \(model.totalPages) pages in all.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            List {
                ForEach(Array(model.urls.enumerated()), id: \.element) { index, url in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 22, alignment: .trailing)
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(pagesText(url))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .onMove { from, to in model.urls.move(fromOffsets: from, toOffset: to) }
            }
            .frame(minHeight: 180)
            HStack {
                if model.isMerging { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { cancel() }.keyboardShortcut(.cancelAction)
                Button("Merge") { merge(model.urls) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isMerging)
            }
        }
        .padding(20)
        .padding(.top, 12)
        .frame(width: 460, height: 380)
    }

    private func pagesText(_ url: URL) -> String {
        guard let count = model.pageCounts[url] else { return "Image" }
        return count == 1 ? "1 page" : "\(count) pages"
    }
}
