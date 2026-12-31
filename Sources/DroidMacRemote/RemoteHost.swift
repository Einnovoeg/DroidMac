import AppKit
import Combine
import CoreGraphics
import DroidMacShared
import Foundation
import Network

/// The Mac half of the iPhone/iPad companion.
///
/// It advertises `_droidmac._tcp` on the local network, pairs with a six-digit
/// code, lists the apps Mac.apk built, launches one when a device asks, streams
/// its window as JPEG frames, and injects the device's touch and keyboard input.
/// APKs sent from the device go through the same install pipeline as a local
/// drop, including the Google account snapshot.
///
/// This type lives in `DroidMacRemote` so the GUI and the headless
/// `droidmac-host` binary run exactly the same listener and install code.
@MainActor
public final class RemoteHost: ObservableObject {
    public static let serviceType = "_droidmac._tcp"

    @Published public private(set) var isRunning = false
    @Published public private(set) var pairingCode = ""
    @Published public private(set) var devices: [String] = []
    @Published public private(set) var apps: [RemoteApp] = []
    @Published public private(set) var accountEmail: String?
    @Published public private(set) var statusLine = "Sharing is off"
    @Published public private(set) var lastError: String?
    @Published public private(set) var screenRecording = CGPreflightScreenCaptureAccess()
    @Published public private(set) var accessibility = AXIsProcessTrusted()
    @Published public private(set) var sharingAppName: String?
    /// The port the listener actually bound. Used by the headless host to
    /// announce itself; the GUI does not need it.
    @Published public private(set) var port: UInt16?

    public let hostName = Host.current().localizedName ?? "DroidMac"
    private let version = Bundle.main.shortVersion

    /// Structured trace for the headless host and the end-to-end harness. The
    /// GUI leaves this nil.
    public var onLog: ((String) -> Void)?

    private var listener: NWListener?
    private var sessions: [RemoteSession] = []
    private let queue = DispatchQueue(label: "io.droidmac.remote.host")
    private var launcher: RemoteLauncher?

    // Brute-force protection for the six-digit pairing code. Without it a peer
    // on the same network could try every code in minutes. After a few misses
    // in a short window, new pairings pause for a cool-down.
    private static let pairingFailureLimit = 5
    private static let pairingFailureWindow: TimeInterval = 60
    private static let pairingLockout: TimeInterval = 30
    private var pairingFailures: [Date] = []
    private var pairingBlockedUntil: Date?

    public init() {}

    // MARK: - Sharing switch

    public func start() {
        start(code: nil, port: nil, advertise: true)
    }

    /// `code` and `port` exist so the headless host can pair deterministically.
    /// The GUI always passes nil and gets a fresh code on any free port.
    public func start(code requestedCode: String? = nil,
                      port requestedPort: UInt16? = nil,
                      advertise: Bool = true,
                      serviceName: String? = nil) {
        guard !isRunning else { return }
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener: NWListener
            if let requestedPort, let nwPort = NWEndpoint.Port(rawValue: requestedPort) {
                listener = try NWListener(using: parameters, on: nwPort)
            } else {
                listener = try NWListener(using: parameters)
            }
            if advertise {
                listener.service = NWListener.Service(name: serviceName ?? hostName,
                                                      type: Self.serviceType)
            }

            pairingCode = requestedCode
                ?? String(format: "%06d", Int.random(in: 0...999_999))
            port = nil

            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.port = listener.port?.rawValue
                        self.lastError = nil
                        self.log("listening port=\(self.port.map(String.init) ?? "?") "
                                 + "code=\(self.pairingCode) bonjour=\(advertise)")
                        self.log("permissions screenRecording=\(self.screenRecording) "
                                 + "accessibility=\(self.accessibility)")
                    case .failed(let error):
                        self.lastError = "Could not start sharing: \(error.localizedDescription)"
                        self.isRunning = false
                        self.log("listener failed: \(error.localizedDescription)")
                    default:
                        break
                    }
                }
            }
            listener.start(queue: queue)
            self.listener = listener
            isRunning = true
            statusLine = "Waiting for a device"
            log("starting name=\(hostName) "
                + "requestedPort=\(requestedPort.map(String.init) ?? "any")")
            refreshApps()
            refreshAccount()
            refreshPermissions()
        } catch {
            lastError = "Could not start sharing: \(error.localizedDescription)"
            log("listener could not start: \(error.localizedDescription)")
        }
    }

    public func stop() {
        log("stopping")
        stopRunningApp()
        for session in sessions { session.close() }
        sessions.removeAll()
        devices.removeAll()
        listener?.cancel()
        listener = nil
        isRunning = false
        pairingCode = ""
        port = nil
        pairingFailures.removeAll()
        pairingBlockedUntil = nil
        statusLine = "Sharing is off"
    }

    // MARK: - Library and account

    public func refreshApps() {
        apps = RemoteCatalog.scan()
    }

    /// The account shown on the phone is the Mac's own Google account: one
    /// login, owned here, never duplicated on the device.
    public func refreshAccount() {
        guard let runtime = MacApkBridge.stagedRuntime else {
            accountEmail = nil
            return
        }
        Task {
            let accounts = (try? await Task.detached {
                try MacApkBridge.accounts(runtime: runtime)
            }.value) ?? []
            accountEmail = accounts.first?.email
        }
    }

    // MARK: - Permissions

    public func refreshPermissions() {
        screenRecording = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }

    public func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        refreshPermissions()
    }

    public func requestAccessibility() {
        InputInjector.promptForAccessibility()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshPermissions()
    }

    // MARK: - Sessions

    private func accept(_ connection: NWConnection) {
        log("connection accepted")
        let session = RemoteSession(connection: connection, queue: queue)
        session.onControl = { [weak self, weak session] message in
            guard let self, let session else { return }
            self.handle(message, from: session)
        }
        session.onUploadFinished = { [weak self, weak session] url, name in
            guard let self, let session else { return }
            self.install(url: url, name: name, session: session)
        }
        session.onClose = { [weak self, weak session] in
            guard let self, let session else { return }
            self.log("connection closed")
            self.sessions.removeAll { $0 === session }
            self.updateDevices()
        }
        sessions.append(session)
        session.start()
    }

    private func updateDevices() {
        var seen = Set<String>()
        var list: [String] = []
        for session in sessions where session.isAuthorized {
            if seen.insert(session.deviceName).inserted {
                list.append(session.deviceName)
            }
        }
        devices = list
    }

    private func handle(_ message: [String: Any], from session: RemoteSession) {
        guard let op = message["op"] as? String else { return }

        if op == RemoteOp.hello {
            let code = message["code"] as? String ?? ""
            let device = Self.sanitizedDeviceName(message["device"] as? String)
            if let rejection = pairingRejection(for: code) {
                log("pairing rejected device=\"\(device)\"")
                session.send(["op": RemoteOp.welcome, "ok": false, "reason": rejection],
                             thenClose: true)
                return
            }
            session.isAuthorized = true
            session.deviceName = device
            updateDevices()
            log("pairing accepted device=\"\(device)\"")
            session.send(["op": RemoteOp.welcome, "ok": true, "host": hostName,
                          "account": accountEmail ?? "", "version": version])
            session.send(appsMessage())
            if let sharingAppName {
                session.send(["op": RemoteOp.launched, "name": sharingAppName])
            }
            statusLine = "\(session.deviceName) connected"
            return
        }

        guard session.isAuthorized else {
            log("unauthorized \(op); closing")
            session.close()
            return
        }

        switch op {
        case RemoteOp.list:
            log("library requested (\(apps.count) apps)")
            session.send(appsMessage())

        case RemoteOp.launch:
            guard let id = message["id"] as? String,
                  let app = apps.first(where: { $0.id == id }) else {
                log("launch refused: app not found")
                session.send(["op": RemoteOp.error,
                              "message": "That app is no longer installed."])
                return
            }
            log("launch requested \(app.name)")
            launch(app)

        case RemoteOp.stop:
            log("stop requested")
            stopRunningApp()
            broadcast(["op": RemoteOp.stopped])

        case RemoteOp.touch:
            guard let rawX = number(message["x"]), let rawY = number(message["y"]),
                  rawX.isFinite, rawY.isFinite,
                  let phase = message["phase"] as? String,
                  let frame = launcher?.windowFrame else {
                log("touch ignored: no shared window")
                return
            }
            // Coordinates are normalised; clamp so a bad client cannot place a
            // click outside the window it was allowed to control.
            let x = min(max(rawX, 0), 1)
            let y = min(max(rawY, 0), 1)
            InputInjector.mouse(phase: phase, x: x, y: y, in: frame)
            let point = CGPoint(x: frame.minX + x * frame.width,
                                y: frame.minY + y * frame.height)
            log("input touch \(phase) target=\(Int(point.x)),\(Int(point.y))")
            session.send(["op": RemoteOp.input, "kind": "touch", "phase": phase])

        case RemoteOp.scroll:
            let dx = number(message["dx"]).flatMap { $0.isFinite ? $0 : nil } ?? 0
            let dy = number(message["dy"]).flatMap { $0.isFinite ? $0 : nil } ?? 0
            InputInjector.scroll(dx: dx, dy: dy)
            log("input scroll dx=\(Int(dx)) dy=\(Int(dy))")
            session.send(["op": RemoteOp.input, "kind": "scroll"])

        case RemoteOp.text:
            // Bound the work one message can queue; typed input is short.
            let text = String((message["text"] as? String ?? "").prefix(8192))
            InputInjector.type(text)
            log("input text length=\(text.count)")
            session.send(["op": RemoteOp.input, "kind": "text", "length": text.count])

        case RemoteOp.key:
            let key = message["key"] as? String ?? ""
            InputInjector.key(key)
            log("input key \(key)")
            session.send(["op": RemoteOp.input, "kind": "key", "key": key])

        default:
            log("unknown op \(op)")
        }
    }

    private func number(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }

    // MARK: - Pairing guard

    /// Returns nil when `code` matches the current pairing code, or the reason
    /// the attempt is rejected. Failed attempts are rate-limited so a device on
    /// the local network cannot brute-force the six-digit code.
    private func pairingRejection(for code: String) -> String? {
        let now = Date()
        if let blockedUntil = pairingBlockedUntil {
            if now < blockedUntil {
                return "Too many pairing attempts. Wait 30 seconds and try again."
            }
            pairingBlockedUntil = nil
            pairingFailures.removeAll()
        }
        let expected = pairingCode
        guard !expected.isEmpty, Self.constantTimeEquals(code, expected) else {
            pairingFailures.append(now)
            pairingFailures.removeAll { now.timeIntervalSince($0) > Self.pairingFailureWindow }
            if pairingFailures.count >= Self.pairingFailureLimit {
                pairingBlockedUntil = now.addingTimeInterval(Self.pairingLockout)
                pairingFailures.removeAll()
            }
            return "That pairing code is not right."
        }
        pairingFailures.removeAll()
        return nil
    }

    /// Compare every byte so response timing does not reveal how much of the
    /// code matched. The length is not secret (the code is always six digits).
    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices { difference |= a[index] ^ b[index] }
        return difference == 0
    }

    /// Device names are chosen by the client and end up in logs and UI text.
    /// Drop control characters, trim whitespace, and bound the length.
    private static func sanitizedDeviceName(_ raw: String?) -> String {
        let cleaned = (raw ?? "")
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Device" }
        return String(cleaned.prefix(64))
    }

    private func appsMessage() -> [String: Any] {
        ["op": RemoteOp.apps, "apps": apps.map(\.json), "account": accountEmail ?? ""]
    }

    // MARK: - Launch and stream

    private func launch(_ app: RemoteApp) {
        launcher?.stop()
        let launcher = RemoteLauncher(url: URL(fileURLWithPath: app.id))
        launcher.onFrame = { [weak self] jpeg in self?.broadcastFrame(jpeg) }
        launcher.onStatus = { [weak self] text in
            self?.log("stream: \(text)")
            self?.broadcastStatus(text)
        }
        launcher.onWindow = { [weak self] frame in
            self?.log("window found x=\(Int(frame.minX)) y=\(Int(frame.minY)) "
                      + "w=\(Int(frame.width)) h=\(Int(frame.height))")
            self?.sharingAppName = app.name
            self?.broadcast(["op": RemoteOp.launched, "id": app.id, "name": app.name,
                             "width": Double(frame.width), "height": Double(frame.height)])
        }
        self.launcher = launcher
        sharingAppName = app.name
        broadcastStatus("Opening \(app.name) on your Mac…")
        launcher.start()
    }

    func stopRunningApp() {
        launcher?.stop()
        launcher = nil
        sharingAppName = nil
    }

    public func broadcastStatus(_ text: String) {
        statusLine = text
        broadcast(["op": RemoteOp.status, "message": text])
    }

    private func broadcast(_ object: [String: Any]) {
        for session in sessions where session.isAuthorized {
            session.send(object)
        }
    }

    private func broadcastFrame(_ jpeg: Data) {
        for session in sessions where session.isAuthorized {
            session.sendFrame(jpeg)
        }
    }

    // MARK: - APK upload

    /// An APK chosen on the phone is installed by the Mac's pipeline, then
    /// personalized with this Mac's Google account, exactly like a local drop.
    private func install(url: URL, name: String, session: RemoteSession) {
        guard let location = MacApkBridge.locate() else {
            log("upload rejected: Mac.apk missing")
            session.send(["op": RemoteOp.error,
                          "message": "Mac.apk is not available on this Mac."])
            try? FileManager.default.removeItem(at: url)
            return
        }
        log("upload received name=\(name) staging=\(url.path)")
        broadcastStatus("Installing \(name) on your Mac…")
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try MacApkBridge.install(apk: url, into: location) { fraction, stage in
                        Task { @MainActor in
                            self.broadcastStatus(
                                "\(Int(fraction * 100))% — \(InstallStage.human(stage))")
                            let percent = Int(fraction * 100)
                            if percent % 25 == 0 {
                                self.log("install \(percent)% \(stage)")
                            }
                        }
                    }
                }.value

                let accounts = MacApkBridge.stagedRuntime.flatMap {
                    try? MacApkBridge.accounts(runtime: $0)
                } ?? []
                let personalization = await Task.detached(priority: .utility) {
                    BundlePersonalizer.personalize(bundle: result.bundlePath,
                                                   account: accounts.first,
                                                   originAPK: url)
                }.value

                try? FileManager.default.removeItem(at: url)
                refreshApps()
                log("installed package=\(result.package) bundle=\(result.bundlePath.path) "
                    + "account=\(personalization.bundledAccount ?? "none")")
                broadcast(["op": RemoteOp.apps, "apps": apps.map(\.json)])
                if let app = apps.first(where: { $0.id == result.bundlePath.path }) {
                    session.send(["op": RemoteOp.installed, "app": app.json])
                }
                broadcastStatus("Installed \(result.bundlePath.deletingPathExtension().lastPathComponent)")
            } catch {
                try? FileManager.default.removeItem(at: url)
                log("install failed: \(error.localizedDescription)")
                session.send(["op": RemoteOp.error, "message": error.localizedDescription])
                broadcastStatus("Install failed")
            }
        }
    }

    // MARK: - Logging

    private func log(_ line: String) {
        onLog?(line)
    }
}
