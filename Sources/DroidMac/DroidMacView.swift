import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DroidMacView: View {
    @ObservedObject var model: DroidMacModel
    @State private var showSignOutConfirm = false
    @Environment(\.openWindow) private var openWindow

    private let accent = Color(red: 0.29, green: 0.77, blue: 0.66)
    private let cardFill = Color.white.opacity(0.055)
    private let cardStroke = Color.white.opacity(0.085)

    var body: some View {
        ZStack {
            background
            VStack(alignment: .leading, spacing: 15) {
                header
                accountCard
                content
                Spacer(minLength: 0)
                footer
            }
            .padding(.horizontal, 26)
            .padding(.top, 20)
            .padding(.bottom, 16)
        }
        .frame(minWidth: 720, minHeight: 660)
        .preferredColorScheme(.dark)
        .onDrop(of: [.fileURL], isTargeted: $model.isDropTargeted, perform: handleDrop)
        .onReceive(NotificationCenter.default.publisher(for: .droidMacShowRemote)) { _ in
            openWindow(id: "remote")
        }
        .alert("DroidMac", isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .confirmationDialog("Sign out of Google?", isPresented: $showSignOutConfirm) {
            Button("Sign Out", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apps you already built keep their own copy of the account. "
                 + "New apps will be built without one.")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient(colors: [accent, accent.opacity(0.5)],
                                         startPoint: .topLeading,
                                         endPoint: .bottomTrailing))
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.75))
            }
            .frame(width: 46, height: 46)
            .shadow(color: accent.opacity(0.28), radius: 14, y: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text("DroidMac")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                Text("Drop an APK. Get a standalone Mac app.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                openWindow(id: "remote")
            } label: {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .background(Circle().fill(Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("Share apps with iPhone and iPad")
            runtimeBadge
        }
    }

    @ViewBuilder private var runtimeBadge: some View {
        switch model.readiness {
        case .ready:
            badge("Runtime ready", color: accent, symbol: "checkmark.circle.fill")
        case .checking, .preparing:
            badge("Starting…", color: .orange, symbol: "circle.dashed")
        case .needsMacApk:
            badge("Mac.apk missing", color: .red, symbol: "exclamationmark.triangle.fill")
        case .failed(_):
            badge("Needs attention", color: .red, symbol: "exclamationmark.triangle.fill")
        }
    }

    private func badge(_ text: String, color: Color, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
            Text(text).font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(color.opacity(0.12)))
        .overlay(Capsule().stroke(color.opacity(0.25), lineWidth: 1))
    }

    // MARK: - Account

    private var accountCard: some View {
        HStack(spacing: 13) {
            ZStack {
                Circle().fill(Color.white.opacity(0.07))
                Image(systemName: "g.circle.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text("GOOGLE ACCOUNT")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.9)
                    .foregroundStyle(.secondary)
                if let account = model.account {
                    Text(account.email)
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
                    Text("Bundled into every app you build.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Not signed in")
                        .font(.system(size: 14.5, weight: .semibold))
                    Text("Sign in so Play Services and licensed apps work.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            accountAction
        }
        .padding(14)
        .background(card)
    }

    @ViewBuilder private var accountAction: some View {
        if model.isSigningIn {
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text("Waiting for Google…")
                    .font(.system(size: 12, weight: .medium))
                Button("Cancel") { model.cancelSignIn() }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                    .help("Cancel Google sign-in")
            }
        } else if model.account != nil {
            Button("Sign Out") { showSignOutConfirm = true }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .font(.system(size: 12, weight: .medium))
                .disabled(model.isSigningOut)
                .help("Sign out so future apps are built without this account")
        } else {
            Button { model.signIn() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle.badge.checkmark")
                    Text("Sign in with Google")
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Capsule().fill(accent))
            }
            .buttonStyle(.plain)
            .disabled(!model.canSignIn)
            .opacity(model.canSignIn ? 1 : 0.4)
            .help("Sign in with Google for apps that need Play Services")
        }
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        switch model.readiness {
        case .checking:
            busyCard("Checking the Mac.apk runtime…", cancellable: false)
        case .preparing(let message):
            busyCard(message, cancellable: true)
        case .ready:
            VStack(spacing: 12) {
                dropZone
                statusArea
            }
        case .needsMacApk:
            missingCard
        case .failed(let message):
            failureCard(message)
        }
    }

    private func busyCard(_ message: String, cancellable: Bool) -> some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text(message)
                .font(.system(size: 13, weight: .medium))
            Text("The runtime is shared by every app you build.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            if cancellable {
                Button("Cancel") { model.cancelRuntimeSetup() }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                    .help("Cancel runtime setup")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .background(card)
    }

    private var dropZone: some View {
        VStack(spacing: 9) {
            Image(systemName: model.isDropTargeted ? "arrow.down.circle.fill" : "arrow.down.app")
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(model.isDropTargeted ? accent : Color.white.opacity(0.5))
            Text(model.isDropTargeted ? "Drop to build" : "Drop an APK here")
                .font(.system(size: 15, weight: .semibold, design: .rounded))
            Text("or choose a file — .apk, .apkm, .xapk")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Button("Choose APK…") { model.chooseAPK() }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.regular)
                .padding(.top, 3)
                .help("Choose one or more Android packages to build")
        }
        .frame(maxWidth: .infinity, minHeight: 196, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(model.isDropTargeted ? accent.opacity(0.09) : Color.white.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(model.isDropTargeted ? accent : Color.white.opacity(0.13),
                              style: StrokeStyle(lineWidth: model.isDropTargeted ? 2 : 1.4,
                                                 dash: [7, 6]))
        )
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: model.isDropTargeted)
    }

    @ViewBuilder private var statusArea: some View {
        switch model.installState {
        case .idle:
            EmptyView()
        case .working(let fraction, let stage):
            workingCard(fraction: fraction, stage: stage)
        case .finished(let app):
            finishedCard(app)
        case .failed(let message):
            failedCard(message)
        }
    }

    private func workingCard(fraction: Double, stage: String) -> some View {
        HStack(spacing: 14) {
            ProgressView(value: min(max(fraction, 0.02), 1), total: 1)
                .progressViewStyle(.linear)
                .tint(accent)
                .frame(width: 140)
            VStack(alignment: .leading, spacing: 2) {
                Text(stage)
                    .font(.system(size: 12.5, weight: .medium))
                Text("Building with the Mac.apk runtime")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(Int(fraction * 100))%")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Button("Cancel") { model.cancelInstall() }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
                .help("Cancel the current APK installation")
        }
        .padding(14)
        .background(card)
    }

    private func finishedCard(_ app: DroidMacModel.BuiltApp) -> some View {
        HStack(spacing: 14) {
            appIcon(app)
            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(app.bundlePath.path)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    if let account = app.account {
                        tag("Google: \(account)", color: accent)
                    } else {
                        tag("No Google account", color: .orange)
                    }
                    if !app.warnings.isEmpty {
                        tag("\(app.warnings.count) warning\(app.warnings.count == 1 ? "" : "s")",
                            color: .orange)
                            .help(app.warnings.joined(separator: "\n"))
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 5) {
                Button("Open") { model.openBuilt() }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .controlSize(.small)
                    .help("Open the built app")
                Button("Show in Finder") { model.revealBuilt() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .help("Reveal the built app in Finder")
            }
        }
        .padding(14)
        .background(card)
    }

    private func appIcon(_ app: DroidMacModel.BuiltApp) -> some View {
        Group {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 46, height: 46)
    }

    private func failedCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("That APK could not be built")
                    .font(.system(size: 12.5, weight: .semibold))
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Button("Try Again") { model.retryLastInstall() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.lastAttempt == nil)
                .help("Retry the most recent APK installation")
        }
        .padding(14)
        .background(card)
    }

    private var missingCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "shippingbox")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Mac.apk is required")
                .font(.system(size: 14, weight: .semibold))
            Text("DroidMac runs every app on Mac.apk's runtime. "
                 + "Point DroidMac at your copy of Mac.apk — it stays closed.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            HStack(spacing: 10) {
                Button("Locate Mac.apk…") { model.chooseMacApk() }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .help("Choose the Mac.apk runtime application")
                Button("Check Again") { Task { await model.refresh(offerSignIn: true) } }
                    .buttonStyle(.bordered)
                    .help("Check whether Mac.apk is available")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(card)
    }

    private func failureCard(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 24))
                .foregroundStyle(.orange)
            Text("The runtime could not start")
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button("Try Again") { Task { await model.refresh(offerSignIn: true) } }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .help("Retry runtime setup")
                Button("Locate Mac.apk…") { model.chooseMacApk() }
                    .buttonStyle(.bordered)
                    .help("Choose the Mac.apk runtime application")
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .background(card)
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.13)))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Built by Mac.apk's runtime and installed in your Applications folder.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Support ♥") { model.openSupport() }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
                .help("Open the Buy Me a Coffee support page in your browser")
            Button("Applications") { model.openApplications() }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
                .help("Open the Applications folder")
        }
    }

    // MARK: - Styling

    private var card: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(cardFill)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(cardStroke, lineWidth: 1)
            )
    }

    private var background: some View {
        ZStack {
            Color(red: 0.05, green: 0.06, blue: 0.08)
            RadialGradient(colors: [accent.opacity(0.15), .clear],
                           center: .topLeading, startRadius: 30, endRadius: 560)
            RadialGradient(colors: [Color(red: 0.36, green: 0.30, blue: 0.78).opacity(0.13), .clear],
                           center: .bottomTrailing, startRadius: 20, endRadius: 480)
        }
        .ignoresSafeArea()
    }

    // MARK: - Dropping

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let url = Self.fileURL(from: item) else { return }
                Task { @MainActor in model.enqueue([url]) }
            }
        }
        return true
    }

    nonisolated private static func fileURL(from item: NSSecureCoding?) -> URL? {
        switch item {
        case let url as URL: return url
        case let url as NSURL: return url as URL
        case let data as Data: return NSURL(absoluteURLWithDataRepresentation: data, relativeTo: nil) as URL?
        case let string as String: return URL(string: string)
        case let string as NSString: return URL(string: string as String)
        default: return nil
        }
    }
}
