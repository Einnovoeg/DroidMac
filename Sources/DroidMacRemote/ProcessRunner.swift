import Foundation

/// Runs one child process with stdout and stderr MERGED into a single pipe.
///
/// Merging is deliberate: Mac.apk's install helper writes progress to stderr and
/// its result JSON to stdout, and reading them on two pipes with one reader
/// deadlocks the moment the unread pipe fills. One reader, one stream, and each
/// consumer picks out the lines it understands.
enum ProcessRunner {

    /// Splits the merged stream into lines without ever decoding a half UTF-8
    /// character: the raw bytes are buffered until a newline arrives.
    final class Stream: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = Data()
        private var collected = Data()
        private var handler: ((String) -> Void)?

        func setHandler(_ handler: @escaping (String) -> Void) {
            lock.lock(); self.handler = handler; lock.unlock()
        }

        func feed(_ chunk: Data) {
            var lines: [String] = []
            lock.lock()
            pending.append(chunk)
            collected.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.subdata(in: pending.startIndex..<newline)
                pending.removeSubrange(pending.startIndex...newline)
                lines.append(String(decoding: line, as: UTF8.self))
            }
            let handler = self.handler
            lock.unlock()
            lines.forEach { handler?($0) }
        }

        func finish() -> String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: collected, as: UTF8.self)
        }
    }

    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        func set() { lock.lock(); raised = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return raised }
    }

    struct Output {
        let status: Int32
        let text: String
        let timedOut: Bool
        let launchError: String?

        var succeeded: Bool { launchError == nil && !timedOut && status == 0 }
    }

    static func run(
        _ executable: URL,
        _ arguments: [String],
        environment extra: [String: String] = [:],
        timeout: TimeInterval? = nil,
        onStart: ((Process) -> Void)? = nil,
        onLine: ((String) -> Void)? = nil
    ) -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        if !extra.isEmpty {
            var environment = ProcessInfo.processInfo.environment
            for (key, value) in extra { environment[key] = value }
            process.environment = environment
        }

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return Output(status: -1, text: "", timedOut: false,
                          launchError: error.localizedDescription)
        }
        onStart?(process)

        let timedOut = Flag()
        if let timeout {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    timedOut.set()
                    process.terminate()
                }
            }
        }

        let stream = Stream()
        stream.setHandler { onLine?($0) }

        let handle = pipe.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            stream.feed(chunk)
        }
        process.waitUntilExit()

        return Output(status: process.terminationStatus,
                      text: stream.finish(),
                      timedOut: timedOut.value,
                      launchError: nil)
    }
}
