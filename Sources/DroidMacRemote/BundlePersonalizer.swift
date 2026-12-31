import Darwin
import Foundation

/// Makes a freshly installed Mac.apk app DroidMac's own:
///
///  * copies the signed-in Google account state into the bundle and points the
///    runtime at it with `LSEnvironment` / `MACAPK_GMS_DIR`, so the app opens
///    already signed in instead of relying on whatever DroidMac's store holds
///    later;
///  * records where the app came from (visible in Finder's Get Info);
///  * clears quarantine, re-seals the bundle ad-hoc and re-registers it, which
///    is the order Mac.apk itself uses after changing a bundle.
///
/// Personalization never fails an install. Anything that goes wrong becomes a
/// warning on the finished card; the app itself is already installed by then.
public struct Personalization {
    public var bundledAccount: String?
    public var warnings: [String] = []

    public init(bundledAccount: String? = nil, warnings: [String] = []) {
        self.bundledAccount = bundledAccount
        self.warnings = warnings
    }
}

public enum BundlePersonalizer {

    public static func personalize(
        bundle: URL,
        account: GoogleAccount?,
        originAPK: URL?,
        accountStore: URL = MacApkBridge.gmsDirectory
    ) -> Personalization {
        var report = Personalization()
        let fm = FileManager.default
        let plistURL = bundle.appendingPathComponent("Contents/Info.plist")

        guard let data = try? Data(contentsOf: plistURL),
              var plist = (try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil)) as? [String: Any] else {
            report.warnings.append("Could not read the new app's Info.plist.")
            return report
        }

        // Only ever touch bundles Mac.apk generated. This is the same identity
        // guard Mac.apk's own remover uses.
        let identifier = plist["CFBundleIdentifier"] as? String ?? ""
        guard identifier.hasPrefix("org.macapk.app.") else {
            report.warnings.append(
                "\(bundle.lastPathComponent) does not look like a Mac.apk app; left untouched.")
            return report
        }

        // 1. The Google account, carried inside the bundle.
        var environment = plist["LSEnvironment"] as? [String: String] ?? [:]
        if let account, fm.fileExists(atPath: accountStore.appendingPathComponent("gms_state.properties").path) {
            let destination = bundle.appendingPathComponent("Contents/Resources/gms",
                                                            isDirectory: true)
            do {
                try? fm.removeItem(at: destination)
                try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: 0o700],
                                     ofItemAtPath: destination.path)
                for name in ["gms_state.properties", "accounts.present"] {
                    let source = accountStore.appendingPathComponent(name)
                    guard fm.fileExists(atPath: source.path) else { continue }
                    let target = destination.appendingPathComponent(name)
                    try fm.copyItem(at: source, to: target)
                    try fm.setAttributes([.posixPermissions: 0o600],
                                         ofItemAtPath: target.path)
                }
                environment["MACAPK_GMS_DIR"] = destination.path
                report.bundledAccount = account.email
            } catch {
                environment.removeValue(forKey: "MACAPK_GMS_DIR")
                report.warnings.append(
                    "The Google account could not be bundled (\(error.localizedDescription)).")
            }
        } else {
            environment.removeValue(forKey: "MACAPK_GMS_DIR")
        }
        if environment.isEmpty {
            plist.removeValue(forKey: "LSEnvironment")
        } else {
            plist["LSEnvironment"] = environment
        }

        // 2. Provenance, so a bundle on disk can say where it came from.
        plist["DroidMacBundledAt"] = ISO8601DateFormatter().string(from: Date())
        plist["DroidMacVersion"] = Bundle.main.shortVersion
        if let email = report.bundledAccount { plist["DroidMacGoogleAccount"] = email }
        if let originAPK { plist["DroidMacSourceAPK"] = originAPK.path }

        do {
            let rewritten = try PropertyListSerialization.data(
                fromPropertyList: plist, format: .xml, options: 0)
            try rewritten.write(to: plistURL, options: .atomic)
        } catch {
            report.warnings.append(
                "The app's Info.plist could not be written (\(error.localizedDescription)).")
            return report
        }

        // 3. Reseal. Changing Info.plist breaks the bundle's resource seal, and
        //    a sealed bundle whose seal does not match is what macOS reports as
        //    damaged. Mac.apk signs AFTER extraction for the same reason.
        stripQuarantine(bundle)
        // Finder caches a bundle's icon by path and validates against this date;
        // moving it forward is what makes a changed bundle re-read its resources.
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundle.path)

        let signing = ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/codesign"),
            ["--force", "--deep", "--sign", "-", bundle.path],
            timeout: 180)
        if !signing.succeeded {
            report.warnings.append(
                "macOS could not re-sign the app, so it may refuse to open.")
        }

        registerWithLaunchServices(bundle)
        return report
    }

    // MARK: - Helpers

    /// Generated bundles are synthesized locally, but a quarantined DroidMac
    /// hands the attribute down to anything it creates.
    private static func stripQuarantine(_ root: URL) {
        let attribute = "com.apple.quarantine"
        func clear(_ url: URL) {
            _ = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return 0 }
                return removexattr(path, attribute, XATTR_NOFOLLOW)
            }
        }
        clear(root)
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in enumerator { clear(url) }
    }

    /// The registration point for the finished bundle: one launch of
    /// `lsregister` makes the new app appear in Spotlight/Open With right away.
    private static func registerWithLaunchServices(_ bundle: URL) {
        let tool = "/System/Library/Frameworks/CoreServices.framework/Versions/A/"
            + "Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return }
        _ = ProcessRunner.run(URL(fileURLWithPath: tool), ["-f", bundle.path], timeout: 60)
    }
}

extension Bundle {
    /// DroidMac's own version, for the provenance stamp.
    public var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
}
