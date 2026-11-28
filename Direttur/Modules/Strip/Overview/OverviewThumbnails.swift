import AppKit
import ScreenCaptureKit

/// Live pictures of windows for the overview. Needs the Screen Recording permission; without it
/// (or before macOS 14) the overview shows app icons instead.
/// Only touched from the main thread; the capture work hops back there before using it.
final class OverviewThumbnails: @unchecked Sendable {

    /// Latest picture per window key, so reopening the overview shows something immediately.
    private(set) var cache: [String: NSImage] = [:]
    private var toldAboutPermission = false
    /// A refresh is still capturing. The overview refreshes every second or two, so a slow one must not pile up.
    private var refreshing = false
    /// Set once System Settings has been opened for this, so it never opens by itself again.
    private static let openedSettingsKey = "overviewOpenedScreenRecordingSettings"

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
            explainMissingPermission()
            return
        }
        guard #available(macOS 14.0, *), !refreshing else { return }
        refreshing = true

        var wanted: [CGWindowID: String] = [:]
        for target in targets { wanted[target.id] = target.key }

        nonisolated(unsafe) let deliver = deliver
        Task { [weak self] in
            let content: SCShareableContent
            do {
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            } catch {
                Log.strip.error("Overview previews: window list failed: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { self?.refreshing = false }
                return
            }

            struct Job: @unchecked Sendable { let window: SCWindow; let key: String }
            let jobs: [Job] = content.windows.compactMap { window in
                guard let key = wanted[window.windowID], window.frame.width > 1, window.frame.height > 1 else { return nil }
                return Job(window: window, key: key)
            }
            if jobs.count < wanted.count {
                Log.strip.info("Overview previews: \(wanted.count - jobs.count, privacy: .public) of \(wanted.count, privacy: .public) windows not found by ScreenCaptureKit")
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
                            let pixelWidth = min(window.frame.width * 2, 1600)
                            configuration.width = max(1, Int(pixelWidth))
                            configuration.height = max(1, Int(pixelWidth * window.frame.height / window.frame.width))
                            configuration.showsCursor = false

                            let image: CGImage
                            do {
                                image = try await SCScreenshotManager.captureImage(
                                    contentFilter: filter, configuration: configuration)
                            } catch {
                                Log.strip.error("Overview previews: capture of window \(window.windowID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                                return
                            }
                            let picture = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                            await MainActor.run {
                                self?.cache[job.key] = picture
                                deliver(job.key, picture)
                            }
                        }
                    }
                }
            }
            await MainActor.run { self?.refreshing = false }
        }
    }

    /// Without Screen Recording the cards show app icons. macOS asks only the first time an app requests
    /// it (and the grant is tied to the bundle id, so the Conductor → Direttur rename lost it), so after
    /// that say so once per launch, and open the right pane of System Settings the first time ever.
    private func explainMissingPermission() {
        guard !toldAboutPermission else { return }
        toldAboutPermission = true
        Log.strip.info("Overview previews: no Screen Recording permission, showing app icons")
        CGRequestScreenCaptureAccess()
        Toast.shared.show("Window previews need Screen Recording: allow Direttur, then relaunch it",
                          symbol: "rectangle.dashed.badge.record")
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.openedSettingsKey),
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        defaults.set(true, forKey: Self.openedSettingsKey)
        NSWorkspace.shared.open(url)
    }
}
