import AppKit
import Darwin
import DroidMacRemote
import SwiftUI

@main
enum DroidMacMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--selftest" {
            exit(SelfTest.run(Array(arguments.dropFirst())))
        }
        DroidMacApp.main()
    }
}

struct DroidMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = DroidMacModel()
    @StateObject private var remote = RemoteHost()

    var body: some Scene {
        WindowGroup("DroidMac") {
            DroidMacView(model: model)
                .onReceive(NotificationCenter.default.publisher(for: .droidMacOpenFiles)) { note in
                    if let urls = note.object as? [URL] { model.enqueue(urls) }
                }
                .task { await model.bootstrap() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultSize(width: 760, height: 700)
        .commands { DroidMacCommands(model: model) }

        Window("iPhone & iPad", id: "remote") {
            RemoteWindowView(host: remote)
        }
        .defaultSize(width: 540, height: 700)
    }
}

struct DroidMacCommands: Commands {
    @ObservedObject var model: DroidMacModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {}
        CommandGroup(after: .newItem) {
            Button("Open APK…") { model.chooseAPK() }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu("Account") {
            if model.account == nil {
                Button("Sign In with Google…") { model.signIn() }
                    .disabled(model.isSigningIn)
            } else {
                Button("Sign Out of Google") { model.signOut() }
                    .disabled(model.isSigningOut)
            }
            Divider()
            Button("Locate Mac.apk…") { model.chooseMacApk() }
        }
        CommandMenu("Share") {
            Button("iPhone & iPad…") {
                NotificationCenter.default.post(name: .droidMacShowRemote, object: nil)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// APKs opened before the window exists. `bootstrap()` drains this.
    var pendingURLs: [URL] = []

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // No window means no way back to the UI; quit instead of lingering.
        true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs.append(contentsOf: urls)
        NotificationCenter.default.post(name: .droidMacOpenFiles, object: urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first?.makeKeyAndOrderFront(nil) }
        return true
    }
}

extension Notification.Name {
    static let droidMacOpenFiles = Notification.Name("DroidMacOpenFiles")
    static let droidMacShowRemote = Notification.Name("DroidMacShowRemote")
}

// MARK: - Headless self-test

/// `DroidMac --selftest <app.apk>` runs the exact pipeline the window runs --
/// locate Mac.apk, stage the runtime, read the account, build the bundle,
/// personalize it -- and prints every step. It is how the app is verified
/// without clicking through the UI.
enum SelfTest {
    static func run(_ arguments: [String]) -> Int32 {
        guard let raw = arguments.first else {
            print("usage: DroidMac --selftest <path-to.apk>")
            return 2
        }
        let apk = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: apk.path) else {
            print("no such file: \(apk.path)")
            return 2
        }
        guard let location = MacApkBridge.locate() else {
            print("Mac.apk not found")
            return 1
        }
        print("mac.apk: \(location.app.path)")

        do {
            let status = try MacApkBridge.runtimeStatus(location)
            print("runtime: installed=\(status.installed) stale=\(status.stale) "
                  + "source=\(status.sourceAvailable)")
            if MacApkBridge.stagedRuntime == nil || !status.installed || status.stale {
                print("staging runtime…")
                try MacApkBridge.installRuntime(location)
            }
            guard let runtime = MacApkBridge.stagedRuntime else {
                print("no staged runtime after install")
                return 1
            }
            print("runtime binary: \(runtime.path)")

            let accounts = try MacApkBridge.accounts(runtime: runtime)
            print("accounts: \(accounts.map(\.email).joined(separator: ", "))")

            print("building \(apk.lastPathComponent)…")
            let result = try MacApkBridge.install(apk: apk, into: location) { fraction, stage in
                FileHandle.standardError.write(
                    Data(String(format: "  %3.0f%% %@\n", fraction * 100, stage).utf8))
            }
            print("bundle: \(result.bundlePath.path)")
            print("package: \(result.package) versionCode=\(result.versionCode)")

            let personalization = BundlePersonalizer.personalize(
                bundle: result.bundlePath, account: accounts.first, originAPK: apk)
            print("bundled account: \(personalization.bundledAccount ?? "none")")
            for warning in personalization.warnings { print("warning: \(warning)") }

            let icon = result.bundlePath.appendingPathComponent("Contents/Resources/AppIcon.icns")
            print("icon: \(FileManager.default.fileExists(atPath: icon.path) ? icon.path : "MISSING")")

            let plist = result.bundlePath.appendingPathComponent("Contents/Info.plist")
            if let data = try? Data(contentsOf: plist),
               let dict = (try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil)) as? [String: Any] {
                print("LSEnvironment: \(dict["LSEnvironment"] ?? [:])")
                print("google account key: \(dict["DroidMacGoogleAccount"] ?? "none")")
            }
            return 0
        } catch {
            print("failed: \(error.localizedDescription)")
            return 1
        }
    }
}
