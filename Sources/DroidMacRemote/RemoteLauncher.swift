import AppKit
import CoreGraphics
import Foundation

/// Opens one generated app and finds the window the runtime creates for it.
///
/// The first launch of an installed app can take a while (the runtime extracts
/// and converts the package), so the window is polled for rather than assumed.
@MainActor
final class RemoteLauncher {
    private let url: URL
    private var running: NSRunningApplication?
    private var streamer: AppStreamer?
    private var pollTask: Task<Void, Never>?
    private var attempts = 0

    private(set) var windowFrame: CGRect?

    var onFrame: ((Data) -> Void)?
    var onStatus: ((String) -> Void)?
    var onWindow: ((CGRect) -> Void)?

    init(url: URL) {
        self.url = url
    }

    func start() {
        onStatus?("Opening the app…")
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) {
            [weak self] app, error in
            Task { @MainActor in
                guard let self else { return }
                guard let app else {
                    self.onStatus?("Could not open the app: "
                                   + (error?.localizedDescription ?? "unknown error"))
                    return
                }
                self.running = app
                self.pollForWindow(pid: app.processIdentifier)
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        streamer?.stop()
        streamer = nil
        running?.terminate()
        running = nil
        windowFrame = nil
    }

    private func pollForWindow(pid: pid_t) {
        attempts = 0
        onStatus?("Waiting for the app window…")
        // A task loop, not a Timer: the headless host has no NSApplication
        // run loop, and this still works inside the GUI.
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                if let found = Self.window(pid: pid) {
                    self.pollTask = nil
                    self.beginStream(windowID: found.id, frame: found.frame)
                    return
                }
                self.attempts += 1
                if self.attempts > 240 {          // two minutes; first launch is slow
                    self.onStatus?("The app did not open a window.")
                    self.pollTask = nil
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func beginStream(windowID: CGWindowID, frame: CGRect) {
        windowFrame = frame
        onWindow?(frame)
        onStatus?("Sharing the app window")

        let streamer = AppStreamer()
        streamer.onFrame = { [weak self] data in self?.onFrame?(data) }
        self.streamer = streamer
        Task {
            await streamer.start(windowID: windowID, width: frame.width, height: frame.height)
            if !streamer.isCapturing {
                onStatus?("Screen Recording permission is needed to share this window.")
            }
        }
    }

    /// The app's main window: layer 0, visible, big enough to be the real
    /// content window rather than a shadow or a helper panel.
    nonisolated private static func window(pid: pid_t) -> (id: CGWindowID, frame: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for entry in list {
            guard let owner = entry[kCGWindowOwnerPID as String] as? pid_t, owner == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 200, frame.height >= 200,
                  let number = entry[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            return (number, frame)
        }
        return nil
    }
}
