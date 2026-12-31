# DroidMac

DroidMac turns an Android APK into a standalone macOS app. It is a small native
SwiftUI front end for the [Mac.apk](https://github.com/kksimp/Mac.apk) runtime:
open DroidMac, sign in to Google once, drop an APK, and get a normal `.app` in
your Applications folder with that app's own name, icon, data and Google
account.

It also contains an iPhone and iPad companion app. The phone pairs with your Mac
over the local network and shows the app running on the Mac. The device never
runs Android code itself.

## What works

- Finds Mac.apk, stages its shared runtime and keeps it up to date.
- Google sign-in through Mac.apk's own window. The account snapshot is bundled
  into each built app so the app opens already signed in.
- Drag and drop (or choose) `.apk`, `.apkm`, `.xapk`, `.apks` and `.apkx` files.
  Builds run through Mac.apk's official install pipeline with live progress,
  cancel and retry.
- Built apps get their real Android label, icon, package data and provenance.
- The iPhone/iPad companion pairs with a six-digit code, lists the apps built on
  the Mac, streams the app window to the device as JPEG, and sends touch,
  scroll, keyboard and text input back to the Mac. An APK imported on the phone
  is uploaded to the Mac, installed there, and appears in the shared library.

## What does not work yet (help wanted)

DroidMac is version 1.0. These items are open, and contributions are very
welcome:

- **A real signed-in Google build has not been verified end to end.** The
  sign-in window and account bundling code exist, but the test machine had no
  Google account. If you have one, please test it and report the result.
- **No physical iPhone or iPad has been tested.** The companion's networking
  core passed an automated run on the Mac, but the SwiftUI phone app has not
  run in a simulator (no simulator runtime was available here) or on hardware.
  Installing it on a device needs your own signing team and bundle identifier.
- **Camera and microphone forwarding from the device to Mac apps is not
  implemented.** Screen, touch, keyboard and scroll work; media capture does
  not.
- **No internet relay.** Both devices must be on the same local network, and the
  Mac must stay awake with DroidMac open and sharing turned on.
- **No library, update or uninstall screen in DroidMac.** Built apps are managed
  in Finder, in Mac.apk, or with `macapk-installhelper uninstall`. An in-app
  library is a good first contribution.
- **Built apps are ad-hoc signed, not notarized.** macOS may warn the first time
  you open one. A Developer ID signature and notarization are future work.
- **Mac.apk is required to build new apps.** DroidMac does not embed its
  runtime. Already-built apps keep working from the staged runtime.
- A few Mac.apk compatibility limits apply to the Android apps themselves; see
  the Mac.apk compatibility list.

Found a bug, or fixed one of these? Please open an issue with reproduction
steps, or send a pull request. Reports from real Google accounts, real iPhones
and iPads, and unusual APKs are especially useful.

## Requirements

- Apple Silicon Mac. The Mac.apk runtime requires macOS 26.4 or later; DroidMac
  itself builds and runs on macOS 14 or later.
- [Mac.apk](https://github.com/kksimp/Mac.apk) installed (normally as
  `/Applications/Mac.apk.app`). DroidMac uses its runtime and installer; the
  Mac.apk app is never opened.
- To build from source: Xcode command line tools with Swift 5.9 or later.
  XcodeGen is needed only for the iPhone/iPad project.

## Install

### Download a release

1. Download `DroidMac-1.0.zip` from the Releases page and unzip it.
2. Move `DroidMac.app` to `/Applications` or `~/Applications`.
3. Because the build is ad-hoc signed, right-click the app and choose **Open**
   the first time (or run `xattr -dr com.apple.quarantine DroidMac.app`).
4. Make sure Mac.apk is installed, then open DroidMac.

### Build from source

```bash
swift build -c release          # builds DroidMac and droidmac-host
./build.sh                      # creates build/DroidMac.app
./build.sh --install            # also installs it to /Applications
```

To install for the current user without admin rights, copy
`build/DroidMac.app` to `~/Applications`.

## Use

1. Open DroidMac. On first launch it finds Mac.apk, installs the shared runtime
   if needed, and opens Google sign-in when no account is stored. You can cancel
   and sign in later.
2. Drop an APK on the window, or click **Choose APK…**. A progress card shows
   each stage; you can cancel and try again.
3. When the build finishes, click **Open** or **Show in Finder**. New apps are
   installed in `/Applications` (or `~/Applications` when `/Applications` is not
   writable).

### iPhone and iPad companion

The companion source lives in `iOS/`. Native APK execution on stock iOS and
iPadOS is not possible, so the phone is a paired remote screen for apps running
on your Mac.

```bash
cd iOS
xcodegen generate
open DroidMacMobile.xcodeproj
```

Select your signing team and a unique bundle identifier, then run on an iPhone
or iPad (iOS/iPadOS 17 or later). On the Mac, click the phone button in DroidMac
or choose **Share → iPhone & iPad…**, turn on **Allow connections**, and enter
the six-digit code shown in the app. macOS asks for Screen Recording and
Accessibility; both are required.

The Mac side can also run without a window for debugging:

```bash
.build/release/droidmac-host --help
```

## Security and privacy

- DroidMac has no analytics, telemetry, ads or update checks. It makes no
  network connections except the companion's local-network listener when you
  turn sharing on.
- Google credentials belong to Mac.apk's runtime and Google's own sign-in page.
  DroidMac never sees your password. Account snapshots are copied into a built
  app with owner-only permissions (0600), and the app is re-signed.
- The companion only advertises on the local network. Every connection must
  pair with the six-digit code shown on the Mac, wrong attempts are rate
  limited, and only apps Mac.apk built can be listed or launched.
- Uploaded APKs are staged under a generated temporary name and deleted after
  installation or failure. Uploads are capped at 512 MB.
- DroidMac only touches app bundles whose identifier starts with
  `org.macapk.app.`.

Please report security problems privately through GitHub's security advisory
feature rather than in a public issue.

## Dependencies

See [DEPENDENCIES.md](DEPENDENCIES.md). DroidMac bundles no third-party
libraries; it uses Apple's system frameworks and drives Mac.apk's command-line
tools.

## License and credit

DroidMac is open source under the [MIT License](LICENSE).

DroidMac is a front end for **Mac.apk**, created by **kksimp**
(<https://github.com/kksimp/Mac.apk>). Mac.apk is licensed under the GNU Affero
General Public License v3.0 (AGPL-3.0), with a separate commercial option
offered by its author. Mac.apk is **not** included in this repository and is
not redistributed by DroidMac; you install it separately. DroidMac runs Mac.apk's
installed helper and runtime as separate programs and does not link or copy
Mac.apk's code. All rights in Mac.apk and its bundled third-party components
remain with their respective authors; see the `LICENSE` and
`THIRD_PARTY_NOTICES.txt` inside your Mac.apk installation. DroidMac is an
independent project and is not affiliated with or endorsed by the Mac.apk
author.

The DroidMac app icons are original project assets released under the same MIT
License.

## Support

If DroidMac is useful to you, you can support its maintenance at
[buymeacoffee.com/einnovoeg](https://buymeacoffee.com/einnovoeg).
