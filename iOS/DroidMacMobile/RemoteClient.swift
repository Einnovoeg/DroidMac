import Combine
import Foundation
import Network

// This file is deliberately Foundation + Network only. It is compiled into
// both the iOS app and the macOS end-to-end harness; UIKit lives in
// MobileImages.swift so the networking core can run off-device.

/// The iPhone/iPad half of the companion.
///
/// It discovers Macs advertising `_droidmac._tcp`, pairs with the code shown in
/// DroidMac's "iPhone & iPad" window, and then acts as a thin remote screen:
/// frames come back as JPEG, touch/keyboard go out as normalised input.
///
/// There is deliberately no Google sign-in here. The account belongs to the
/// Mac, where Mac.apk's runtime owns the token store; the device only displays
/// it. That is what makes the login actually unified instead of a second one.
@MainActor
final class RemoteClient: ObservableObject {

    struct DiscoveredHost: Identifiable, Hashable {
        let id: String
        let name: String
        let endpoint: NWEndpoint

        static func == (lhs: DiscoveredHost, rhs: DiscoveredHost) -> Bool {
            lhs.id == rhs.id
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(id)
        }
    }

    struct MobileApp: Identifiable {
        let id: String
        let name: String
        let package: String
        let iconData: Data?
    }

    enum Phase: Equatable {
        case idle
        case browsing
        case connecting
        case needCode
        case connected
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hosts: [DiscoveredHost] = []
    @Published private(set) var apps: [MobileApp] = []
    @Published private(set) var frameData: Data?
    @Published private(set) var frameCount = 0
    @Published private(set) var hostName = ""
    @Published private(set) var account = ""
    @Published private(set) var status = ""
    @Published private(set) var inputAcks: [String] = []
    @Published var activeApp: MobileApp?
    @Published var lastError: String?

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var uploadTransfer: UploadTransfer?
    private var endpoint: NWEndpoint?
    private var pairingCode = ""
    private var uploadScope: URL?
    private let deviceName: String

    init(deviceName: String = ProcessInfo.processInfo.hostName) {
        self.deviceName = deviceName
    }
    private var authorized = false
    private let queue = DispatchQueue(label: "io.droidmac.mobile.net")
    private let inbox = PacketInbox()

    /// Parsing happens on the network queue; the inbox keeps that off the actor.
    private final class PacketInbox: @unchecked Sendable {
        private let reader = WireReader()
        private let lock = NSLock()
        func append(_ data: Data) -> [(WireType, Data)] {
            lock.lock()
            defer { lock.unlock() }
            return reader.append(data)
        }
    }

    // MARK: - Discovery

    func startBrowsing() {
        stopBrowsing()
        let browser = NWBrowser(for: .bonjour(type: "_droidmac._tcp", domain: nil),
                                using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in self?.updateHosts(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    if self.phase == .idle { self.phase = .browsing }
                case .failed(let error):
                    self.lastError = error.localizedDescription
                default:
                    break
                }
            }
        }
        browser.start(queue: queue)
        self.browser = browser
        if phase == .idle { phase = .browsing }
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    private func updateHosts(_ results: Set<NWBrowser.Result>) {
        var found: [DiscoveredHost] = []
        for result in results {
            guard case let .service(name: name, type: _, domain: _, interface: _) = result.endpoint
            else { continue }
            found.append(DiscoveredHost(id: "\(name)|\(result.endpoint.debugDescription)",
                                        name: name,
                                        endpoint: result.endpoint))
        }
        hosts = found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Pairing

    func connect(to host: DiscoveredHost, code: String) {
        hostName = host.name
        connect(endpoint: host.endpoint, code: code)
    }

    /// Direct endpoint connection. The phone always uses Browse results, but
    /// the off-device harness pairs over loopback with this.
    func connect(endpoint: NWEndpoint, code: String) {
        disconnect(keepBrowsing: true)
        self.endpoint = endpoint
        pairingCode = code.trimmingCharacters(in: .whitespaces)
        phase = .connecting
        lastError = nil

        let connection = NWConnection(to: endpoint, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self else { return }
                switch state {
                case .ready:
                    self.send(["op": RemoteOp.hello,
                               "code": self.pairingCode,
                               "device": self.deviceName])
                case .failed(let error):
                    self.lastError = ConnectionFailureText.message(for: error)
                    self.phase = .browsing
                case .waiting(let error):
                    // Local Network permission denial and unresolved hosts keep
                    // NWConnection in `.waiting` with no timeout. Show the reason
                    // instead of spinning on "Connecting…" forever. If the
                    // network recovers, `.ready` still sends `hello` and the
                    // welcome message clears this error.
                    self.lastError = ConnectionFailureText.message(for: error)
                    if self.phase == .connecting { self.phase = .browsing }
                case .cancelled:
                    if self.phase == .connecting { self.phase = .browsing }
                default:
                    break
                }
            }
        }
        self.connection = connection
        connection.start(queue: queue)
        receive(on: connection)
    }

    func disconnect(keepBrowsing: Bool = false) {
        connection?.cancel()
        connection = nil
        uploadTransfer?.cancel()
        uploadTransfer = nil
        releaseUploadScope()
        authorized = false
        frameData = nil
        frameCount = 0
        activeApp = nil
        apps = []
        if !keepBrowsing {
            phase = .browsing
            startBrowsing()
        }
    }

    // MARK: - Sending

    private func send(_ object: [String: Any]) {
        guard let connection, let data = Wire.control(object) else { return }
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func refresh() {
        send(["op": RemoteOp.list])
    }

    func launch(_ app: MobileApp) {
        activeApp = app
        frameData = nil
        status = "Opening \(app.name) on your Mac…"
        send(["op": RemoteOp.launch, "id": app.id])
    }

    func stopCurrentApp() {
        send(["op": RemoteOp.stop])
        activeApp = nil
        frameData = nil
    }

    func touch(x: Double, y: Double, phase: String) {
        send(["op": RemoteOp.touch, "x": x, "y": y, "phase": phase])
    }

    func scroll(dx: Double, dy: Double) {
        send(["op": RemoteOp.scroll, "dx": dx, "dy": dy])
    }

    func sendText(_ text: String) {
        guard !text.isEmpty else { return }
        send(["op": RemoteOp.text, "text": text])
    }

    func sendKey(_ key: String) {
        send(["op": RemoteOp.key, "key": key])
    }

    // MARK: - Receiving

    private func releaseUploadScope() {
        uploadScope?.stopAccessingSecurityScopedResource()
        uploadScope = nil
    }

    nonisolated private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
            [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let packets = self.inbox.append(data)
                Task { @MainActor in self.handle(packets) }
            }
            if error != nil || complete {
                Task { @MainActor in
                    if self.phase == .connected {
                        self.lastError = "The connection to your Mac ended."
                        self.phase = .browsing
                    } else if self.phase == .connecting {
                        // A code rejection closes the socket. If the reason frame
                        // did not arrive, still end the attempt with an error.
                        self.lastError = "The Mac closed the connection."
                        self.phase = .browsing
                    }
                }
                return
            }
            self.receive(on: connection)
        }
    }

    private func handle(_ packets: [(WireType, Data)]) {
        for (type, payload) in packets {
            switch type {
            case .media:
                frameData = payload
                frameCount += 1
            case .control:
                guard let object = Wire.object(from: payload),
                      let op = object["op"] as? String else { continue }
                apply(object, op: op)
            }
        }
    }

    private func apply(_ object: [String: Any], op: String) {
        switch op {
        case RemoteOp.welcome:
            if object["ok"] as? Bool == true {
                authorized = true
                phase = .connected
                hostName = (object["host"] as? String) ?? hostName
                account = (object["account"] as? String) ?? ""
                status = "Connected"
                lastError = nil
            } else {
                authorized = false
                phase = .needCode
                lastError = (object["reason"] as? String) ?? "Pairing failed."
                connection?.cancel()
                connection = nil
            }

        case RemoteOp.apps:
            let entries = (object["apps"] as? [[String: Any]]) ?? []
            apps = entries.compactMap { entry in
                guard let id = entry["id"] as? String,
                      let name = entry["name"] as? String else { return nil }
                var iconData: Data?
                if let base64 = entry["icon"] as? String {
                    iconData = Data(base64Encoded: base64)
                }
                return MobileApp(id: id,
                                 name: name,
                                 package: entry["package"] as? String ?? "",
                                 iconData: iconData)
            }

        case RemoteOp.launched:
            if let name = object["name"] as? String {
                status = "Sharing \(name)"
                if let app = apps.first(where: { $0.name == name }) {
                    activeApp = app
                }
            }

        case RemoteOp.status:
            if let message = object["message"] as? String { status = message }

        case RemoteOp.installed:
            if let app = object["app"] as? [String: Any],
               let name = app["name"] as? String {
                status = "Installed \(name)"
            }

        case RemoteOp.stopped:
            activeApp = nil
            frameData = nil
            status = "Stopped"

        case RemoteOp.input:
            inputAcks.append(object["kind"] as? String ?? "input")

        case RemoteOp.error:
            lastError = object["message"] as? String ?? "The Mac reported an error."

        default:
            break
        }
    }

    // MARK: - Sending an APK to the Mac

    /// The APK is installed on the Mac, not on the device. It appears in the
    /// shared library, signed in with the same Google account, and can be opened
    /// immediately. Nothing is executed locally.
    ///
    /// The upload gets its own connection and pairs it first. The host
    /// authorises a connection before it accepts an upload header, and the
    /// header/body could otherwise arrive before the host processed `hello`.
    func upload(apk url: URL) {
        guard authorized, let endpoint else {
            lastError = "Connect to your Mac first."
            return
        }
        // Keep the security scope until the Mac has answered; the transfer reads
        // from this URL between chunks.
        if url.startAccessingSecurityScopedResource() { uploadScope = url }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            releaseUploadScope()
            lastError = "That file could not be read."
            return
        }
        guard data.count <= RemoteSessionLimits.maxUpload else {
            releaseUploadScope()
            lastError = "That APK is larger than 512 MB."
            return
        }

        let name = url.lastPathComponent
        status = "Sending \(name) to your Mac…"
        let transfer = UploadTransfer(endpoint: endpoint,
                                      queue: queue,
                                      data: data,
                                      name: name,
                                      code: pairingCode,
                                      device: deviceName)
        transfer.onStatus = { [weak self] message in
            Task { @MainActor in self?.status = message }
        }
        transfer.onFinished = { [weak self] installedName in
            Task { @MainActor in
                guard let self else { return }
                self.status = "Installed \(installedName)"
                self.uploadTransfer = nil
                self.releaseUploadScope()
                self.refresh()
            }
        }
        transfer.onError = { [weak self] message in
            Task { @MainActor in
                guard let self else { return }
                self.lastError = message
                self.uploadTransfer = nil
                self.releaseUploadScope()
            }
        }
        uploadTransfer = transfer
        transfer.start()
    }
}
/// One APK transfer on its own TCP connection:
/// hello -> welcome -> header -> chunks -> installed/error.
///
/// It runs entirely on the network queue, which is what lets it wait for the
/// host's `welcome` before any file bytes are sent.
private final class UploadTransfer: @unchecked Sendable {
    private let queue: DispatchQueue
    private let data: Data
    private let name: String
    private let code: String
    private let device: String
    private let connection: NWConnection
    private var reader = WireReader()
    private var sentHeader = false
    private var finished = false

    var onStatus: ((String) -> Void)?
    var onFinished: ((String) -> Void)?
    var onError: ((String) -> Void)?

    init(endpoint: NWEndpoint, queue: DispatchQueue, data: Data,
         name: String, code: String, device: String) {
        self.queue = queue
        self.data = data
        self.name = name
        self.code = code
        self.device = device
        self.connection = NWConnection(to: endpoint, using: .tcp)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendHello()
            case .failed(let error):
                self.fail("Upload failed: \(ConnectionFailureText.message(for: error))")
            case .waiting(let error):
                self.fail("Upload failed: \(ConnectionFailureText.message(for: error))")
            default:
                break
            }
        }
        connection.start(queue: queue)
        pump()
    }

    func cancel() {
        finished = true
        connection.cancel()
    }

    private func sendHello() {
        guard let hello = Wire.control(["op": RemoteOp.hello,
                                        "code": code,
                                        "device": device]) else {
            fail("Could not encode the upload handshake.")
            return
        }
        connection.send(content: hello, completion: .contentProcessed { _ in })
    }

    private func pump() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
            [weak self] chunk, _, complete, error in
            guard let self else { return }
            if let chunk, !chunk.isEmpty { self.consume(chunk) }
            if error != nil || complete {
                if !self.finished { self.fail("The Mac closed the upload connection.") }
                return
            }
            self.pump()
        }
    }

    private func consume(_ chunk: Data) {
        for (type, payload) in reader.append(chunk) {
            guard type == .control,
                  let object = Wire.object(from: payload),
                  let op = object["op"] as? String else { continue }
            switch op {
            case RemoteOp.welcome:
                guard object["ok"] as? Bool == true else {
                    fail(object["reason"] as? String ?? "Pairing failed.")
                    return
                }
                sendHeader()
            case RemoteOp.installed:
                let app = object["app"] as? [String: Any]
                finish(app?["name"] as? String ?? name)
            case RemoteOp.error:
                fail(object["message"] as? String ?? "The Mac could not install it.")
            case RemoteOp.status:
                if let message = object["message"] as? String { onStatus?(message) }
            default:
                break
            }
        }
    }

    private func sendHeader() {
        guard !sentHeader else { return }
        sentHeader = true
        onStatus?("Installing on your Mac…")
        let header: [String: Any] = ["op": RemoteOp.upload,
                                     "name": name,
                                     "length": data.count]
        guard let encoded = Wire.control(header) else {
            fail("Could not encode the upload header.")
            return
        }
        connection.send(content: encoded, completion: .contentProcessed { [weak self] _ in
            self?.sendChunk(offset: 0)
        })
    }

    private func sendChunk(offset: Int) {
        guard !finished, offset < data.count else { return }
        let end = min(offset + 256 * 1024, data.count)
        let chunk = data.subdata(in: offset..<end)
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                self.fail("The upload was interrupted.")
                return
            }
            self.sendChunk(offset: end)
        })
    }

    private func finish(_ installedName: String) {
        guard !finished else { return }
        finished = true
        connection.cancel()
        onFinished?(installedName)
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        finished = true
        connection.cancel()
        onError?(message)
    }
}

enum RemoteSessionLimits {
    static let maxUpload = 512 * 1024 * 1024
}

/// Turns a Network framework error into a sentence a person can act on. Lives
/// at file scope because both the main client and its upload transfer need it.
enum ConnectionFailureText {
    static func message(for error: NWError) -> String {
        switch error {
        case .posix(let code) where code == .EPERM || code == .EACCES:
            return "Local Network access is off. Allow DroidMac in System Settings, then try again."
        case .dns:
            return "Could not find that Mac on this network. Check that both devices are on the same Wi-Fi."
        default:
            return "Could not connect to your Mac: \(error.localizedDescription)"
        }
    }
}
