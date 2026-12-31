import DroidMacShared
import Foundation
import Network

/// One connected iPhone/iPad. Reads framed control/media messages, and can
/// switch into a raw byte sink for an APK upload.
///
/// Every message is handed to `onControl` on the main queue; this class owns no
/// UI state and is safe to call `send` on from any thread.
final class RemoteSession: @unchecked Sendable {

    let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private var upload: UploadSink?
    private var closed = false

    /// Set by the host once the pairing code matched.
    var isAuthorized = false
    var deviceName = "Device"

    var onControl: (([String: Any]) -> Void)?
    var onUploadFinished: ((URL, String) -> Void)?
    var onClose: (() -> Void)?

    /// A generous ceiling for one APK (split bundles included), not a promise
    /// that the session will stay open that long.
    static let maxUploadBytes = 512 * 1024 * 1024

    private final class UploadSink {
        let handle: FileHandle
        var remaining: Int
        let url: URL
        let name: String
        init(handle: FileHandle, remaining: Int, url: URL, name: String) {
            self.handle = handle
            self.remaining = remaining
            self.url = url
            self.name = name
        }
    }

    init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    // MARK: - Receiving

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.consume(data) }
            if error != nil || isComplete {
                self.close()
                return
            }
            self.receive()
        }
    }

    /// One byte buffer for the whole connection, so the raw upload bytes that
    /// arrive in the same read as the `upload` control frame are written to the
    /// file rather than parsed as frames (or dropped).
    private func consume(_ data: Data) {
        buffer.append(data)
        while true {
            if let sink = upload {
                let take = min(sink.remaining, buffer.count)
                if take > 0 {
                    do {
                        try sink.handle.write(contentsOf: Data(buffer.prefix(take)))
                    } catch {
                        // Disk full or a closed handle: discard the partial file
                        // and end the connection so its bytes are never parsed
                        // as frames.
                        try? sink.handle.close()
                        try? FileManager.default.removeItem(at: sink.url)
                        upload = nil
                        send(["op": RemoteOp.error,
                              "message": "Could not store the upload."],
                             thenClose: true)
                        return
                    }
                    sink.remaining -= take
                    buffer.removeFirst(take)
                }
                if sink.remaining == 0 {
                    try? sink.handle.close()
                    upload = nil
                    let url = sink.url
                    let name = sink.name
                    DispatchQueue.main.async { [weak self] in
                        self?.onUploadFinished?(url, name)
                    }
                    continue
                }
                return
            }

            guard let (type, payload) = takeFrame() else { return }
            handle(type, payload)
        }
    }

    /// Extracts exactly one frame from the front of `buffer`, or nil when the
    /// frame is not complete yet.
    private func takeFrame() -> (WireType, Data)? {
        while true {
            guard buffer.count >= 5 else { return nil }
            let base = buffer.startIndex
            let length = (Int(buffer[base]) << 24) | (Int(buffer[base + 1]) << 16)
                | (Int(buffer[base + 2]) << 8) | Int(buffer[base + 3])
            guard length >= 1, length <= Wire.maxPayload else {
                // A stream that cannot be trusted is dropped, not partially used.
                buffer.removeAll()
                return nil
            }
            guard buffer.count >= 4 + length else { return nil }

            let rawType = buffer[base + 4]
            let payload = Data(buffer[(base + 5)..<(base + 4 + length)])
            buffer.removeFirst(4 + length)
            if let type = WireType(rawValue: rawType) {
                return (type, payload)
            }
            // Unknown frame type: it was length-prefixed, so skipping it is safe.
        }
    }

    private func handle(_ type: WireType, _ payload: Data) {
        guard type == .control, let object = Wire.object(from: payload),
              let op = object["op"] as? String else { return }

        if op == RemoteOp.upload {
            guard isAuthorized else { return }
            guard let name = object["name"] as? String,
                  let length = object["length"] as? Int,
                  length > 0, length <= Self.maxUploadBytes else {
                send(["op": RemoteOp.error, "message": "That upload was refused."])
                return
            }
            beginUpload(name: name, length: length)
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.onControl?(object)
        }
    }

    private func beginUpload(name: String, length: Int) {
        let safe = Self.safeUploadName(name)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("droidmac-\(UUID().uuidString)-\(safe)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            send(["op": RemoteOp.error, "message": "Could not stage the upload."],
                 thenClose: true)
            return
        }
        upload = UploadSink(handle: handle, remaining: length, url: url, name: safe)
    }

    /// The client chooses the uploaded file's name. Reduce it to one safe path
    /// component before it becomes part of the temporary file's name; the path
    /// separator and control characters never reach the file system.
    static func safeUploadName(_ raw: String) -> String {
        let base = (raw as NSString).lastPathComponent
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "._-+ "))
        let filtered = String(base.unicodeScalars.filter { allowed.contains($0) })
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let fallback = filtered.isEmpty ? "upload.apk" : filtered
        return String(fallback.prefix(96))
    }

    // MARK: - Sending

    func send(_ object: [String: Any]) {
        send(object, thenClose: false)
    }

    /// A rejection is sent and then closed. Cancelling immediately would drop
    /// the queued frame, so the phone would see a bare disconnect instead of
    /// the reason.
    func send(_ object: [String: Any], thenClose: Bool) {
        guard let data = Wire.control(object) else {
            if thenClose { close() }
            return
        }
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            if thenClose { self?.close() }
        })
    }

    /// Frames are droppable: a slow phone must never make the Mac queue an
    /// unbounded backlog of images.
    private let sendLock = NSLock()
    private var sendingFrame = false

    func sendFrame(_ jpeg: Data) {
        sendLock.lock()
        if sendingFrame {
            sendLock.unlock()
            return
        }
        sendingFrame = true
        sendLock.unlock()

        let data = Wire.packet(type: .media, payload: jpeg)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.sendLock.lock()
            self.sendingFrame = false
            self.sendLock.unlock()
        })
    }

    // MARK: - Lifecycle

    func close() {
        finish()
        connection.cancel()
    }

    private func finish() {
        if closed { return }
        closed = true
        if let upload {
            try? upload.handle.close()
            // A half-written APK must never be handed to the installer later.
            try? FileManager.default.removeItem(at: upload.url)
        }
        upload = nil
        DispatchQueue.main.async { [weak self] in
            self?.onClose?()
        }
    }
}
