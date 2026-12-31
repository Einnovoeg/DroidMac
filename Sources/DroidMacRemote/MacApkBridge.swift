import AppKit
import Foundation

// MARK: - Values

public struct GoogleAccount: Identifiable, Hashable {
    public let email: String
    /// Whatever `--gms accounts` lists after the address. Diagnostic only.
    public let services: String
    public var id: String { email }

    public init(email: String, services: String) {
        self.email = email
        self.services = services
    }
}

/// The Mac.apk installation that supplies the runtime.
public struct MacApkLocation: Hashable {
    public let app: URL

    public init(app: URL) {
        self.app = app
    }

    public var contents: URL { app.appendingPathComponent("Contents", isDirectory: true) }
    public var helper: URL { contents.appendingPathComponent("bin/macapk-installhelper") }

    public var hasRuntimePayload: Bool {
        FileManager.default.fileExists(
            atPath: contents.appendingPathComponent("Resources/macapk-runtime").path)
    }
}

public struct RuntimeStatus {
    public let installed: Bool
    public let stale: Bool
    public let sourceAvailable: Bool
    public let summary: String

    public init(installed: Bool, stale: Bool, sourceAvailable: Bool, summary: String) {
        self.installed = installed
        self.stale = stale
        self.sourceAvailable = sourceAvailable
        self.summary = summary
    }
}

public struct InstallResult {
    public let bundlePath: URL
    public let package: String
    public let versionCode: Int64
    public let wasUpdate: Bool

    public init(bundlePath: URL, package: String, versionCode: Int64, wasUpdate: Bool) {
        self.bundlePath = bundlePath
        self.package = package
        self.versionCode = versionCode
        self.wasUpdate = wasUpdate
    }
}

public enum SignInOutcome {
    case signedIn(String)
    case cancelled
    case failed(String)
}

public enum BridgeError: LocalizedError {
    case macApkMissing
    case runtimeMissing
    case cancelled
    case installFailed(String)
    case command(String)

    public var errorDescription: String? {
        switch self {
        case .macApkMissing:
            return "Mac.apk was not found. DroidMac needs its runtime to run Android apps."
        case .runtimeMissing:
            return "The Mac.apk runtime is not installed. Choose Mac.apk and try again."
        case .cancelled:
            return "Installation was cancelled."
        case .installFailed(let message):
            return message
        case .command(let message):
            return message
        }
    }
}

/// Holds a live child process so Cancel can stop it, including the case where
/// Cancel is pressed before the process has even spawned.
public final class ChildHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    public init() {}

    public func adopt(_ process: Process) {
        lock.lock()
        let alreadyCancelled = cancelled
        self.process = process
        lock.unlock()
        if alreadyCancelled { process.terminate() }
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let process = self.process
        lock.unlock()
        process?.terminate()
    }

    public func reset() {
        lock.lock()
        cancelled = false
        process = nil
        lock.unlock()
    }

    public var wasCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

// MARK: - Bridge

public enum MacApkBridge {

    public static let defaultAppPaths: [URL] = [
        URL(fileURLWithPath: "/Applications/Mac.apk.app", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Mac.apk.app", isDirectory: true),
    ]

    public static let savedPathKey = "MacApkPath"

    /// `~/Library/Application Support/Mac.apk/runtime` -- the shared, staged
    /// runtime every generated app executes. Installed apps never run the copy
    /// inside Mac.apk.app.
    public static var stagedRuntimeRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mac.apk/runtime",
                                    isDirectory: true)
    }

    public static var stagedRuntime: URL? {
        let binary = stagedRuntimeRoot.appendingPathComponent("Resources/macapk-runtime")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
        return binary
    }

    /// Where the runtime keeps the signed-in Google account(s) and their tokens.
    public static var gmsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Mac.apk/gms",
                                    isDirectory: true)
    }

    public static var gmsStateFile: URL {
        gmsDirectory.appendingPathComponent("gms_state.properties")
    }

    // MARK: Locating Mac.apk

    public static func locate() -> MacApkLocation? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["MACAPK_CANONICAL_APP"],
           !override.isEmpty {
            candidates.append(URL(fileURLWithPath: override, isDirectory: true))
        }
        if let saved = UserDefaults.standard.string(forKey: savedPathKey), !saved.isEmpty {
            candidates.append(URL(fileURLWithPath: saved, isDirectory: true))
        }
        candidates.append(contentsOf: defaultAppPaths)
        if let found = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "org.macapk.launcher") {
            candidates.append(found)
        }

        let fm = FileManager.default
        for candidate in candidates {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                  isDirectory.boolValue,
                  fm.isExecutableFile(atPath: MacApkLocation(app: candidate).helper.path)
            else { continue }
            return MacApkLocation(app: candidate)
        }
        return nil
    }

    public static func remember(_ location: MacApkLocation) {
        UserDefaults.standard.set(location.app.path, forKey: savedPathKey)
    }

    // MARK: Runtime

    public static func runtimeStatus(_ location: MacApkLocation) throws -> RuntimeStatus {
        let output = ProcessRunner.run(
            location.helper, ["runtime-status", "--json"],
            environment: ["MACAPK_CANONICAL_APP": location.app.path],
            timeout: 90)
        guard let json = lastJSON(in: output.text) else {
            throw BridgeError.command(
                "Mac.apk's runtime check did not answer.\n\(tail(output.text))")
        }
        return RuntimeStatus(
            installed: json["installed"] as? String == "true",
            stale: json["stale"] as? String == "true",
            sourceAvailable: json["sourceAvailable"] as? String == "true",
            summary: json["summary"] as? String ?? "")
    }

    public static func installRuntime(_ location: MacApkLocation,
                                      handle: ChildHandle? = nil) throws {
        let output = ProcessRunner.run(
            location.helper, ["runtime-install", "--json"],
            environment: ["MACAPK_CANONICAL_APP": location.app.path],
            timeout: 900,
            onStart: { handle?.adopt($0) })
        guard let json = lastJSON(in: output.text) else {
            throw BridgeError.command(
                "Mac.apk could not install its runtime.\n\(tail(output.text))")
        }
        guard json["status"] as? String == "success" else {
            let message = json["message"] as? String ?? ""
            throw BridgeError.command(
                message.isEmpty
                    ? "Mac.apk could not install its runtime.\n\(tail(output.text))"
                    : message)
        }
    }

    // MARK: Google account

    public static func accounts(runtime: URL) throws -> [GoogleAccount] {
        let output = ProcessRunner.run(runtime, ["--gms", "accounts"], timeout: 90)
        guard output.launchError == nil, !output.timedOut, output.status == 0 else {
            throw BridgeError.command(accountFailure(output))
        }
        var found: [GoogleAccount] = []
        for line in output.text.split(separator: "\n") where line.hasPrefix("ACCOUNT\t") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            found.append(GoogleAccount(
                email: String(fields[1]),
                services: fields.count > 2 ? String(fields[2]) : ""))
        }
        return found
    }

    /// Presents Google's own sign-in page in a window owned by the runtime.
    /// The password is typed into Google's page; DroidMac never sees it.
    public static func signIn(runtime: URL, handle: ChildHandle) -> SignInOutcome {
        var email: String?
        var errorLine: String?

        let output = ProcessRunner.run(
            runtime, ["--gms", "signin-window"],
            timeout: 900,
            onStart: { handle.adopt($0) },
            onLine: { line in
                if line.hasPrefix("SIGNED_IN\t") {
                    email = String(line.dropFirst("SIGNED_IN\t".count))
                } else if line.hasPrefix("ERROR\t") {
                    errorLine = String(line.dropFirst("ERROR\t".count))
                }
            })

        if let launchError = output.launchError {
            return .failed(launchError)
        }
        if handle.wasCancelled || output.status == 2 {
            return .cancelled
        }
        if output.status == 0 {
            return .signedIn(email ?? "")
        }
        return .failed(errorLine ?? tail(output.text))
    }

    public static func signOut(runtime: URL) throws {
        let output = ProcessRunner.run(runtime, ["--gms", "signout"], timeout: 90)
        guard output.succeeded else {
            throw BridgeError.command(accountFailure(output))
        }
    }

    // MARK: Installing an APK

    /// Runs Mac.apk's own install pipeline: it validates the APK, extracts it,
    /// derives the app's real name and icon, generates the per-app bundle with
    /// the pre-signed stub, registers it with LaunchServices and installs it in
    /// /Applications (or ~/Applications for a non-admin user).
    ///
    /// `onProgress` is called with (fraction, stage) as stages COMPLETE.
    public static func install(
        apk: URL,
        into location: MacApkLocation,
        handle: ChildHandle? = nil,
        onProgress: @escaping (Double, String) -> Void
    ) throws -> InstallResult {
        let output = ProcessRunner.run(
            location.helper,
            ["install", "--apk", apk.path, "--source", "gui",
             "--requestor-label", "DroidMac", "--json"],
            environment: ["MACAPK_CANONICAL_APP": location.app.path],
            timeout: nil,
            onStart: { handle?.adopt($0) },
            onLine: { line in
                guard line.hasPrefix("[helper] progress ") else { return }
                let fields = line.split(separator: " ", omittingEmptySubsequences: true)
                guard fields.count >= 3, let fraction = Double(fields[2]) else { return }
                onProgress(fraction, fields.count > 3 ? String(fields[3]) : "")
            })

        if let launchError = output.launchError {
            throw BridgeError.installFailed(launchError)
        }
        if output.timedOut {
            throw BridgeError.installFailed("Mac.apk stopped responding while installing.")
        }
        guard let json = lastJSON(in: output.text) else {
            throw BridgeError.installFailed(
                "Mac.apk did not report an install result.\n\(tail(output.text))")
        }
        let status = json["status"] as? String ?? ""
        if status == "success", let path = json["bundlePath"] as? String, !path.isEmpty {
            return InstallResult(
                bundlePath: URL(fileURLWithPath: path),
                package: json["package"] as? String ?? "",
                versionCode: Int64(json["versionCode"] as? String ?? "0") ?? 0,
                wasUpdate: json["wasUpdate"] as? String == "true")
        }
        if status == "cancelled" { throw BridgeError.cancelled }
        let message = json["message"] as? String ?? ""
        throw BridgeError.installFailed(
            message.isEmpty ? tail(output.text) : message)
    }

    // MARK: Helpers

    /// The helper prints one flat JSON object per completed command. Take the
    /// last well-formed one; everything before it is log text.
    static func lastJSON(in text: String) -> [String: Any]? {
        for line in text.split(separator: "\n").reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}"),
                  let data = trimmed.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            return object
        }
        return nil
    }

    static func tail(_ text: String, limit: Int = 600) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return "…" + String(trimmed.suffix(limit))
    }

    private static func accountFailure(_ output: ProcessRunner.Output) -> String {
        if let launchError = output.launchError { return launchError }
        if output.timedOut { return "Mac.apk's account service timed out." }
        if let errorLine = output.text.split(separator: "\n")
            .first(where: { $0.hasPrefix("ERROR\t") }) {
            return String(errorLine.dropFirst("ERROR\t".count))
        }
        return "Mac.apk could not read the Google account.\n\(tail(output.text))"
    }
}
