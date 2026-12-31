# Dependencies

DroidMac bundles no third-party source libraries. Everything it needs is either
supplied by macOS and Xcode or installed separately by the user.

## Runtime requirement

| Dependency | Author and source | License | Purpose |
| --- | --- | --- | --- |
| Mac.apk | kksimp — <https://github.com/kksimp/Mac.apk> | GNU AGPL-3.0 (a commercial license is also offered by the author) | Provides the Android runtime, the app stub, the install helper and Google sign-in. Installed separately; not included or redistributed here. |
| macOS 26.4 or later on Apple Silicon | Apple | Apple terms | Required by the Mac.apk runtime. |

DroidMac drives `macapk-installhelper` and `macapk-runtime` as separate
programs. Review the `LICENSE` and `THIRD_PARTY_NOTICES.txt` inside
`Mac.apk.app` for the full terms and third-party credits (for example OpenJDK,
ANGLE and other components bundled by Mac.apk).

## Build-time tools

| Dependency | Author and source | License | Purpose |
| --- | --- | --- | --- |
| Swift toolchain and Xcode command line tools (Swift 5.9+) | Apple | Apple developer tools terms | Builds the macOS app, the headless host and the iOS app. |
| XcodeGen | Yonas Kolb — <https://github.com/yonaskolb/XcodeGen> | MIT | Generates `iOS/DroidMacMobile.xcodeproj` from `iOS/project.yml`. Needed only for the iPhone/iPad app. |

## Apple frameworks (provided by the OS and SDK)

AppKit, ApplicationServices, Combine, CoreGraphics, CoreImage, CoreMedia,
Foundation, ImageIO, Network, ScreenCaptureKit, SwiftUI and
UniformTypeIdentifiers.

## Libraries in this project

There are no vendored or project-local library files to install. Build products
belong in `.build/`, `build/` and `iOS/build/`, which are ignored by Git.
