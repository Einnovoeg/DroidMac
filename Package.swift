// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DroidMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DroidMac", targets: ["DroidMac"]),
        .executable(name: "droidmac-host", targets: ["DroidMacHost"]),
    ],
    targets: [
        // Compiled into BOTH the Mac app and the iOS/iPadOS app. Keep it
        // Foundation-only: no AppKit, no Network, no UI.
        .target(
            name: "DroidMacShared",
            path: "Sources/DroidMacShared"
        ),
        // Everything the GUI never draws: Mac.apk's pipeline, the pairing
        // listener, sessions, capture, input and the remote installer. Both
        // DroidMac.app and the headless `droidmac-host` tool link this, so the
        // end-to-end test runs the same code the app ships.
        .target(
            name: "DroidMacRemote",
            dependencies: ["DroidMacShared"],
            path: "Sources/DroidMacRemote"
        ),
        .executableTarget(
            name: "DroidMac",
            dependencies: ["DroidMacRemote", "DroidMacShared"],
            path: "Sources/DroidMac"
        ),
        .executableTarget(
            name: "DroidMacHost",
            dependencies: ["DroidMacRemote", "DroidMacShared"],
            path: "Sources/DroidMacHost"
        ),
    ]
)
