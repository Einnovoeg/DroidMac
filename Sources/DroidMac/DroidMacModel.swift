import AppKit
import DroidMacRemote
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DroidMacModel: ObservableObject {

    enum Readiness: Equatable {
        case checking
        case preparing(String)
        case ready
        case needsMacApk
        case failed(String)
    }

    struct BuiltApp: Identifiable {
        let id = UUID()
        let name: String
        let bundlePath: URL
        let package: String
        let version: String
        let account: String?
        let icon: NSImage?
        let warnings: [String]
    }

    enum InstallState {
        case idle
        case working(fraction: Double, stage: String)
        case finished(BuiltApp)
        case failed(String)
    }

    struct BundleMetadata: Sendable {
        let name: String
        let package: String
        let version: String
        let iconPath: String?
    }

    @Published private(set) var readiness: Readiness = .checking
    @Published private(set) var account: GoogleAccount?
    @Published private(set) var installState: InstallState = .idle
    @Published private(set) var isSigningIn = false
    @Published private(set) var isSigningOut = false
    @Published private(set) var macApk: MacApkLocation?
    @Published private(set) var lastAttempt: URL?
    @Published var isDropTargeted = false
    @Published var alertMessage: String?

    private var bootstrapped = false
    private var offeredSignIn = false
    private var pendingDrops: [URL] = []
    private var queue: [URL] = []
    private let signInHandle = ChildHandle()
    private let installHandle = ChildHandle()
    private let runtimeHandle = ChildHandle()

    private static let supportedExtensions: Set<String> =
        ["apk", "apkm", "xapk", "apks", "apkx"]

    // MARK: - Derived

    var canAcceptAPKs: Bool {
        if case .ready = readiness { return true }
        return false
    }

    var canSignIn: Bool { MacApkBridge.stagedRuntime != nil }

    var isInstalling: Bool {
        if case .working = installState { return true }
        return false
    }

    // MARK: - Lifecycle

    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        await refresh(offerSignIn: true)
        drainDockOpens()
    }

    /// Finds Mac.apk, installs its shared runtime when needed, then reads the
    /// Google account. The runtime is what every generated app executes, so
    /// nothing can be built before this succeeds.
    func refresh(offerSignIn: Bool) async {
        readiness = .checking
        guard let location = try? await offMain({ MacApkBridge.locate() }) else {
            readiness = .needsMacApk
            return
        }
        macApk = location
        do {
            let status = try await offMain { try MacApkBridge.runtimeStatus(location) }
            if MacApkBridge.stagedRuntime == nil || !status.installed || status.stale {
                readiness = .preparing("Installing the Mac.apk runtime…")
                runtimeHandle.reset()
                let handle = runtimeHandle
                try await offMain { try MacApkBridge.installRuntime(location, handle: handle) }
            }
            guard let runtime = MacApkBridge.stagedRuntime else {
                throw BridgeError.runtimeMissing
            }
            readiness = .ready
            let accounts = (try? await offMain { try MacApkBridge.accounts(runtime: runtime) }) ?? []
            account = accounts.first
            if account == nil, offerSignIn, !offeredSignIn {
                offeredSignIn = true
                // A launch smoke test must not open Google's window; the normal
                // app path is unchanged.
                if ProcessInfo.processInfo.environment["DROIDMAC_SKIP_AUTO_SIGNIN"] != "1" {
                    signIn()
                }
            }
            drainPendingDrops()
        } catch {
            readiness = runtimeHandle.wasCancelled
                ? .failed("Runtime setup was cancelled.")
                : .failed(error.localizedDescription)
        }
    }

    func cancelRuntimeSetup() {
        runtimeHandle.cancel()
    }

    func chooseMacApk() {
        let panel = NSOpenPanel()
        panel.message = "Choose Mac.apk. DroidMac uses its runtime; it never opens the app."
        panel.prompt = "Use Mac.apk"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let location = MacApkLocation(app: url)
        guard FileManager.default.isExecutableFile(atPath: location.helper.path) else {
            alertMessage = "That app does not contain Mac.apk's runtime installer."
            return
        }
        MacApkBridge.remember(location)
        Task { await refresh(offerSignIn: true) }
    }

    // MARK: - Accepting APKs

    func chooseAPK() {
        let panel = NSOpenPanel()
        panel.message = "Choose an Android app to turn into a Mac app."
        panel.prompt = "Build"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Self.supportedExtensions.compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK else { return }
        enqueue(panel.urls)
    }

    func enqueue(_ urls: [URL]) {
        let apks = urls.filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
        guard !apks.isEmpty else {
            alertMessage = "That file is not an Android app package."
            return
        }
        switch readiness {
        case .checking, .preparing:
            pendingDrops.append(contentsOf: apks)
        case .ready:
            queue.append(contentsOf: apks)
            installNextIfIdle()
        case .needsMacApk:
            alertMessage = "Mac.apk is required before DroidMac can build anything."
        case .failed(let message):
            alertMessage = message
        }
    }

    func retryLastInstall() {
        guard let apk = lastAttempt else { return }
        guard let location = macApk else {
            alertMessage = BridgeError.macApkMissing.localizedDescription
            return
        }
        macApk = location
        queue.append(apk)
        installNextIfIdle()
    }

    func openApplications() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
    }

    /// Opens the project's support page. The only external link the UI offers.
    func openSupport() {
        guard let url = URL(string: "https://buymeacoffee.com/einnovoeg") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Google account

    func signIn() {
        guard !isSigningIn else { return }
        guard let runtime = MacApkBridge.stagedRuntime else {
            alertMessage = BridgeError.runtimeMissing.localizedDescription
            return
        }
        signInHandle.reset()
        isSigningIn = true
        let handle = signInHandle

        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                MacApkBridge.signIn(runtime: runtime, handle: handle)
            }.value

            switch outcome {
            case .signedIn(let email):
                let accounts = (try? await Task.detached {
                    try MacApkBridge.accounts(runtime: runtime)
                }.value) ?? []
                account = accounts.first ?? GoogleAccount(email: email, services: "")
            case .cancelled:
                break
            case .failed(let message):
                alertMessage = message
            }
            isSigningIn = false
        }
    }

    func cancelSignIn() {
        signInHandle.cancel()
    }

    func signOut() {
        guard let runtime = MacApkBridge.stagedRuntime, !isSigningOut else { return }
        isSigningOut = true
        Task {
            do {
                try await Task.detached { try MacApkBridge.signOut(runtime: runtime) }.value
                account = nil
            } catch {
                alertMessage = error.localizedDescription
            }
            isSigningOut = false
        }
    }

    // MARK: - Building

    private func drainPendingDrops() {
        guard case .ready = readiness, !pendingDrops.isEmpty else { return }
        let drops = pendingDrops
        pendingDrops.removeAll()
        enqueue(drops)
    }

    private func installNextIfIdle() {
        guard !isInstalling, !queue.isEmpty else { return }
        guard let location = macApk else { return }

        let apk = queue.removeFirst()
        lastAttempt = apk
        installHandle.reset()
        let installHandle = self.installHandle
        installState = .working(fraction: 0, stage: "Reading \(apk.lastPathComponent)")

        let reportProgress: @Sendable (Double, String) -> Void = { [weak self] fraction, stage in
            Task { @MainActor in
                self?.update(fraction: fraction, stage: stage)
            }
        }

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try MacApkBridge.install(apk: apk, into: location,
                                             handle: installHandle,
                                             onProgress: reportProgress)
                }.value

                let account = self.account
                let personalization = await Task.detached(priority: .userInitiated) {
                    BundlePersonalizer.personalize(
                        bundle: result.bundlePath, account: account, originAPK: apk)
                }.value

                let metadata = await Task.detached(priority: .userInitiated) {
                    Self.readMetadata(at: result.bundlePath)
                }.value

                let icon = metadata.iconPath.flatMap { NSImage(contentsOfFile: $0) }
                installState = .finished(BuiltApp(
                    name: metadata.name,
                    bundlePath: result.bundlePath,
                    package: metadata.package,
                    version: metadata.version,
                    account: personalization.bundledAccount,
                    icon: icon,
                    warnings: personalization.warnings))
            } catch {
                installState = installHandle.wasCancelled
                    ? .idle
                    : .failed(error.localizedDescription)
            }
            installNextIfIdle()
        }
    }

    func cancelInstall() {
        installHandle.cancel()
    }

    private func update(fraction: Double, stage: String) {
        guard isInstalling else { return }
        installState = .working(fraction: fraction, stage: InstallStage.human(stage))
    }

    func openBuilt() {
        guard case .finished(let app) = installState else { return }
        NSWorkspace.shared.open(app.bundlePath)
    }

    func revealBuilt() {
        guard case .finished(let app) = installState else { return }
        NSWorkspace.shared.activateFileViewerSelecting([app.bundlePath])
    }

    // MARK: - Dock / Finder opens

    private func drainDockOpens() {
        guard let delegate = NSApp.delegate as? AppDelegate,
              !delegate.pendingURLs.isEmpty else { return }
        let urls = delegate.pendingURLs
        delegate.pendingURLs.removeAll()
        enqueue(urls)
    }

    // MARK: - Helpers

    private func offMain<T>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated, operation: work).value
    }

    nonisolated static func readMetadata(at bundle: URL) -> BundleMetadata {
        let name = bundle.deletingPathExtension().lastPathComponent
        let plistURL = bundle.appendingPathComponent("Contents/Info.plist")
        var label = name
        var package = ""
        var version = ""
        if let data = try? Data(contentsOf: plistURL),
           let plist = (try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)) as? [String: Any] {
            // CFBundleName carries the Android label; CFBundleDisplayName is
            // the bundle's file name (which may carry a collision suffix).
            if let value = plist["CFBundleName"] as? String, !value.isEmpty { label = value }
            package = plist["MacapkPackage"] as? String ?? ""
            version = plist["MacapkVersionName"] as? String ?? ""
        }
        let icon = bundle.appendingPathComponent("Contents/Resources/AppIcon.icns")
        return BundleMetadata(
            name: label, package: package, version: version,
            iconPath: FileManager.default.fileExists(atPath: icon.path) ? icon.path : nil)
    }

}
