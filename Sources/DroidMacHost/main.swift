import CoreGraphics
import DroidMacRemote
import Foundation

// `droidmac-host` is the headless entry point for the companion. It runs the
// same RemoteHost the GUI uses -- same listener, sessions, launcher, streamer,
// injector and installer -- without creating any windows of its own.
//
//   droidmac-host --code 123456 --port 47831 --input-probe
//
// It prints `HOST READY ...` once the listener is bound, then one `HOST ...`
// line per event. SIGTERM stops sharing and the app it launched, then exits.

private func argument(_ flag: String, in args: [String]) -> String? {
    guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
    return args[index + 1]
}

private func emit(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

@main
struct DroidMacHostCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") {
            emit("usage: droidmac-host [--code 123456] [--port 47831] "
                 + "[--service-name name] [--no-bonjour] "
                 + "[--input-probe] [--duration seconds]")
            exit(0)
        }

        let requestedCode = argument("--code", in: args)
        let requestedPort = argument("--port", in: args).flatMap(UInt16.init)
        let advertise = !args.contains("--no-bonjour")
        let serviceName = argument("--service-name", in: args)
        let duration = argument("--duration", in: args).flatMap(Double.init)
        let probeEnabled = args.contains("--input-probe")

        var host: RemoteHost?

        Task { @MainActor in
            let instance = RemoteHost()
            host = instance
            instance.onLog = { line in emit("HOST \(line)") }
            instance.start(code: requestedCode, port: requestedPort,
                           advertise: advertise, serviceName: serviceName)

            if probeEnabled {
                let tap = EventTapProbe { line in emit("TAP \(line)") }
                tap.start()
                activeProbe = tap
            }

            // The listener binds asynchronously; announce only when it is real.
            for _ in 0..<200 {
                if let bound = instance.port {
                    emit("HOST READY name=\(instance.hostName) "
                         + "code=\(instance.pairingCode) port=\(bound) "
                         + "screenRecording=\(instance.screenRecording) "
                         + "accessibility=\(instance.accessibility)")
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }

            if let duration {
                try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
                instance.stop()
                emit("HOST EXIT duration")
                exit(0)
            }
        }

        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        for sig in [SIGTERM, SIGINT] {
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                Task { @MainActor in
                    host?.stop()
                    emit("HOST EXIT signal")
                    exit(0)
                }
            }
            source.resume()
            signalSources.append(source)
        }

        dispatchMain()
    }
}

private var signalSources: [DispatchSourceSignal] = []
private var activeProbe: EventTapProbe?

/// Listen-only tap used by the end-to-end run to prove that the events the
/// injector posts actually reach the window server, not merely that the host
/// accepted the message. It never modifies or blocks an event.
private final class EventTapProbe {
    private let log: (String) -> Void
    private var tap: CFMachPort?
    private var thread: Thread?

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    func start() {
        let mask: CGEventMask = (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.scrollWheel.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let probe = Unmanaged<EventTapProbe>.fromOpaque(refcon).takeUnretainedValue()
            probe.record(type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let created = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            log("probe unavailable (no Accessibility/Input Monitoring)")
            return
        }
        tap = created

        let thread = Thread { [weak self] in
            guard let self, let tap = self.tap else { return }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.log("probe ready")
            CFRunLoopRun()
        }
        thread.name = "droidmac-event-probe"
        thread.stackSize = 512 * 1024
        thread.start()
        self.thread = thread
    }

    fileprivate func record(_ type: CGEventType, event: CGEvent) {
        switch type {
        case .leftMouseDown, .leftMouseUp:
            let location = event.location
            log("event \(type == .leftMouseDown ? "leftMouseDown" : "leftMouseUp") "
                + "x=\(Int(location.x)) y=\(Int(location.y))")
        case .keyDown:
            log("event keyDown key=\(event.getIntegerValueField(.keyboardEventKeycode))")
        case .scrollWheel:
            log("event scrollWheel")
        default:
            break
        }
    }
}
