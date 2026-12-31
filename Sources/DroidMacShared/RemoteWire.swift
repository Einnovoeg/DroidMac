import Foundation

/// One connection carries two kinds of frame: JSON control messages and JPEG
/// frames of the shared window. Both use the same length prefix so a reader can
/// always find the next boundary without knowing what is inside.
///
///     [UInt32 big-endian length][UInt8 type][payload]
///
/// `length` counts the type byte plus the payload. Max payload is capped so a
/// corrupt prefix cannot make either side allocate gigabytes.
public enum WireType: UInt8, Sendable {
    case control = 1
    case media = 2
}

public enum RemoteOp {
    // client -> host
    public static let hello = "hello"
    public static let list = "list"
    public static let launch = "launch"
    public static let stop = "stop"
    public static let touch = "touch"
    public static let scroll = "scroll"
    public static let text = "text"
    public static let key = "key"
    public static let upload = "upload"
    /// Host acknowledgement that an input message reached the injector. The
    /// phone UI ignores it; the end-to-end harness asserts on it.
    public static let input = "input"

    // host -> client
    public static let welcome = "welcome"
    public static let apps = "apps"
    public static let launched = "launched"
    public static let stopped = "stopped"
    public static let installed = "installed"
    public static let status = "status"
    public static let error = "error"
}

public enum Wire {
    public static let maxPayload = 8 * 1024 * 1024

    public static func packet(type: WireType, payload: Data) -> Data {
        var out = Data(capacity: payload.count + 5)
        var length = UInt32(payload.count + 1).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(type.rawValue)
        out.append(payload)
        return out
    }

    public static func control(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object),
              let payload = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return packet(type: .control, payload: payload)
    }

    public static func object(from payload: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
    }
}

/// Incremental parser. Feed it whatever the socket delivered; it returns every
/// complete frame it now has and keeps the remainder buffered.
/// Serial use only: one reader per connection, fed by that connection's queue.
public final class WireReader: @unchecked Sendable {
    private var buffer = Data()

    public init() {}

    public func append(_ data: Data) -> [(WireType, Data)] {
        buffer.append(data)
        var packets: [(WireType, Data)] = []
        var consumed = 0
        let base = buffer.startIndex

        while buffer.count - consumed >= 5 {
            let i = base + consumed
            let length = (Int(buffer[i]) << 24) | (Int(buffer[i + 1]) << 16)
                | (Int(buffer[i + 2]) << 8) | Int(buffer[i + 3])
            guard length >= 1, length <= Wire.maxPayload else {
                // A stream that cannot be trusted is dropped, not partially used.
                buffer.removeAll()
                return packets
            }
            guard buffer.count - consumed - 4 >= length else { break }

            guard let type = WireType(rawValue: buffer[i + 4]) else {
                consumed += 4 + length
                continue
            }
            let start = i + 5
            let end = i + 4 + length
            packets.append((type, Data(buffer[start..<end])))
            consumed += 4 + length
        }

        if consumed > 0 { buffer.removeFirst(consumed) }
        return packets
    }
}

/// The JSON shape of one installed app, shared by both sides.
public struct RemoteAppPayload {
    public let id: String
    public let name: String
    public let package: String

    public init(id: String, name: String, package: String) {
        self.id = id
        self.name = name
        self.package = package
    }

    public init?(object: [String: Any]) {
        guard let id = object["id"] as? String,
              let name = object["name"] as? String else { return nil }
        self.id = id
        self.name = name
        self.package = object["package"] as? String ?? ""
    }
}
