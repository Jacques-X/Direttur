import AppKit
import ScreenCaptureKit

/// Live pictures of windows for the overview. Needs the Screen Recording permission; without it
/// (or before macOS 14) the overview shows app icons instead.
/// Only touched from the main thread; the capture work hops back there before using it.
final class OverviewThumbnails: @unchecked Sendable {

    /// Latest picture per window key, so reopening the overview shows something immediately.
    private(set) var cache: [String: NSImage] = [:]
    private var askedForPermission = false

    /// Strip window keys look like "cgwid:1234"; the number is the CGWindowID.
    static func windowNumber(forKey key: String) -> CGWindowID? {
        guard key.hasPrefix("cgwid:") else { return nil }
        return CGWindowID(key.dropFirst("cgwid:".count))
    }

    /// Captures the given windows and calls `deliver` on the main thread for each picture.
    func refresh(_ targets: [(key: String, id: CGWindowID)], deliver: @escaping (String, NSImage) -> Void) {
        // Keep pictures only of windows still in a strip. Closed windows never come back (their ids
        // aren't reused), so without this the cache grew by a few MB for every window ever shown.
        let live = Set(targets.map(\.key))
        cache = cache.filter { live.contains($0.key) }
        guard !targets.isEmpty else { return }
        guard CGPreflightScreenCaptureAccess() else {
            if !askedForPermission {
                askedForPermission = true
                CGRequestScreenCaptureAccess()
            }
            return
        }
        guard #available(macOS 14.0, *) else { return }

        var wanted: [CGWindowID: String] = [:]
        for target in targets { wanted[target.id] = target.key }

        nonisolated(unsafe) let deliver = deliver
        Task { [weak self] in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: false)
            else { return }

            struct Job: @unchecked Sendable { let window: SCWindow; let key: String }
            let jobs: [Job] = content.windows.compactMap { window in
                guard let key = wanted[window.windowID], window.frame.width > 1, window.frame.height > 1 else { return nil }
                return Job(window: window, key: key)
            }

            // A few pictures are taken at once instead of one after another, so a busy overview fills in sooner.
            let batchSize = 4
            for start in stride(from: 0, to: jobs.count, by: batchSize) {
                let batch = jobs[start..<min(start + batchSize, jobs.count)]
                await withTaskGroup(of: Void.self) { group in
                    for job in batch {
                        group.addTask {
                            let window = job.window
                            let filter = SCContentFilter(desktopIndependentWindow: window)
                            let configuration = SCStreamConfiguration()
                            let pixelWidth = min(window.frame.width * 2, 1000)
                            configuration.width = max(1, Int(pixelWidth))
                            configuration.height = max(1, Int(pixelWidth * window.frame.height / window.frame.width))
                            configuration.showsCursor = false

                            guard let image = try? await SCScreenshotManager.captureImage(
                                contentFilter: filter, configuration: configuration)
                            else { return }
                            let picture = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                            await MainActor.run {
                                self?.cache[job.key] = picture
                                deliver(job.key, picture)
                            }
                        }
                    }
                }
            }
        }
    }
}
