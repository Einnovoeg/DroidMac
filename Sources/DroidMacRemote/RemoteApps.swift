import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One app DroidMac can lend to a paired iPhone or iPad.
public struct RemoteApp: Identifiable {
    public let id: String          // absolute bundle path
    public let name: String
    public let package: String
    public let icon: Data?         // small PNG, base64 in the wire payload

    public init(id: String, name: String, package: String, icon: Data?) {
        self.id = id
        self.name = name
        self.package = package
        self.icon = icon
    }

    public var json: [String: Any] {
        var out: [String: Any] = ["id": id, "name": name, "package": package]
        if let icon { out["icon"] = icon.base64EncodedString() }
        return out
    }
}

public enum RemoteCatalog {

    /// Only bundles Mac.apk generated are eligible. This is the same guard the
    /// personalizer and Mac.apk's own remover use, and it keeps the remote
    /// launch command incapable of opening arbitrary applications.
    public static func scan() -> [RemoteApp] {
        let fm = FileManager.default
        var folders = [URL(fileURLWithPath: "/Applications", isDirectory: true)]
        let user = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        if user.standardizedFileURL.path != folders[0].standardizedFileURL.path {
            folders.append(user)
        }

        var found: [RemoteApp] = []
        for folder in folders {
            guard let children = try? fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]) else { continue }
            for bundle in children where bundle.pathExtension == "app" {
                guard let plist = infoPlist(at: bundle),
                      let identifier = plist["CFBundleIdentifier"] as? String,
                      identifier.hasPrefix("org.macapk.app."),
                      let package = plist["MacapkPackage"] as? String,
                      !package.isEmpty else { continue }
                let name = (plist["CFBundleName"] as? String)
                    ?? bundle.deletingPathExtension().lastPathComponent
                found.append(RemoteApp(id: bundle.path,
                                       name: name,
                                       package: package,
                                       icon: iconPNG(for: bundle)))
            }
        }
        return found.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func infoPlist(at bundle: URL) -> [String: Any]? {
        let url = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil)) as? [String: Any]
    }

    /// Icons are sent inline so the phone can render the library with no extra
    /// round trips. 112 px keeps a 20-app library well under a megabyte.
    ///
    /// ImageIO rather than NSImage drawing: the headless host has no
    /// NSApplication, and thumbnail creation does not need one.
    static func iconPNG(for bundle: URL) -> Data? {
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        for name in ["AppIcon.png", "AppIcon.icns"] {
            let url = resources.appendingPathComponent(name)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 112,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary) else { continue }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data, UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { continue }
            return data as Data
        }
        return nil
    }
}
