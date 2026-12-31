import AppKit
import DroidMacRemote
import SwiftUI

/// The Mac side's control panel for the phone companion: sharing switch,
/// pairing code, permissions, and what can be lent out.
struct RemoteWindowView: View {
    @ObservedObject var host: RemoteHost

    private let accent = Color(red: 0.29, green: 0.77, blue: 0.66)
    private let cardFill = Color.white.opacity(0.055)
    private let cardStroke = Color.white.opacity(0.085)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                sharingCard
                permissionsCard
                libraryCard
                if !host.devices.isEmpty { devicesCard }
                footer
            }
            .padding(20)
        }
        .background(background)
        .frame(minWidth: 500, minHeight: 640)
        .preferredColorScheme(.dark)
        .onAppear {
            host.refreshApps()
            host.refreshAccount()
            host.refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            host.refreshPermissions()
        }
        // `onDisappear` does not run when SwiftUI closes this `Window` scene.
        .background(WindowCloseObserver { host.stop() })
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [accent, accent.opacity(0.5)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "iphone.gen3")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.75))
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("iPhone & iPad")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text("Run the apps you built here on a paired device.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Circle()
                    .fill(host.isRunning ? accent : Color.white.opacity(0.25))
                    .frame(width: 7, height: 7)
                Text(host.isRunning ? "Live" : "Off")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(host.isRunning ? accent : .secondary)
            }
        }
    }

    // MARK: - Sharing

    private var sharingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: Binding(
                get: { host.isRunning },
                set: { enabled in
                    if enabled { host.start() } else { host.stop() }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow connections")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Devices on this local network")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .help("Start or stop sharing apps on this local network")

            if host.isRunning {
                Divider().overlay(Color.white.opacity(0.08))
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("PAIRING CODE")
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(.secondary)
                        Text(host.pairingCode)
                            .font(.system(size: 30, weight: .bold, design: .monospaced))
                            .tracking(5)
                            .foregroundStyle(accent)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(host.hostName)
                            .font(.system(size: 12, weight: .semibold))
                        Text(host.statusLine)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                }
                Text("Enter this code once on the device. It changes each time sharing is turned on.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if let error = host.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(card)
    }

    // MARK: - Permissions

    private var permissionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PERMISSIONS")
                .sectionLabel()

            permissionRow(
                title: "Screen Recording",
                detail: "Needed to share an app's window.",
                granted: host.screenRecording,
                actionTitle: host.screenRecording ? nil : "Grant",
                actionHelp: "Request Screen Recording permission for sharing app windows",
                action: host.requestScreenRecording)

            permissionRow(
                title: "Accessibility",
                detail: "Needed to send taps and typing to the app.",
                granted: host.accessibility,
                actionTitle: host.accessibility ? nil : "Open Settings",
                actionHelp: "Open System Settings to allow sending taps and typing",
                action: host.requestAccessibility)

            Text("macOS asks once; both can be changed later in System Settings.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(card)
    }

    private func permissionRow(title: String, detail: String, granted: Bool,
                               actionTitle: String?, actionHelp: String,
                               action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 13))
                .foregroundStyle(granted ? accent : .orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(actionHelp)
            }
        }
    }

    // MARK: - Library

    private var libraryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("APPS ON THIS MAC")
                    .sectionLabel()
                Spacer()
                if let account = host.accountEmail {
                    Text(account)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button("Refresh") { host.refreshApps() }
                    .buttonStyle(.link)
                    .font(.system(size: 10.5))
                    .help("Refresh the list of apps available to share")
            }

            if host.apps.isEmpty {
                Text("No apps yet. Build one in DroidMac, or send an APK from your device.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(host.apps.prefix(8)) { app in
                    HStack(spacing: 10) {
                        appIcon(app)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(app.package)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if host.sharingAppName == app.name {
                            Text("SHARING")
                                .font(.system(size: 8.5, weight: .bold))
                                .tracking(0.6)
                                .foregroundStyle(accent)
                        }
                    }
                }
                if host.apps.count > 8 {
                    Text("+ \(host.apps.count - 8) more")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .background(card)
    }

    private func appIcon(_ app: RemoteApp) -> some View {
        Group {
            if let data = app.icon, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 30, height: 30)
    }

    private var devicesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CONNECTED")
                .sectionLabel()
            ForEach(host.devices, id: \.self) { device in
                HStack(spacing: 8) {
                    Image(systemName: "ipad.and.iphone")
                        .font(.system(size: 11))
                        .foregroundStyle(accent)
                    Text(device).font(.system(size: 12))
                    Spacer()
                }
            }
        }
        .padding(14)
        .background(card)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Only apps Mac.apk built can be shared or launched.")
            Text("Traffic stays on your local network; nothing is uploaded.")
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }

    // MARK: - Styling

    private var card: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(cardFill)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(cardStroke, lineWidth: 1))
    }

    private var background: some View {
        ZStack {
            Color(red: 0.05, green: 0.06, blue: 0.08)
            RadialGradient(colors: [accent.opacity(0.12), .clear],
                           center: .topTrailing, startRadius: 20, endRadius: 460)
        }
        .ignoresSafeArea()
    }
}

/// Observe the panel's actual NSWindow so closing it always stops sharing.
private struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> CloseObservingView {
        CloseObservingView(onClose: onClose)
    }

    func updateNSView(_ view: CloseObservingView, context: Context) {}
}

private final class CloseObservingView: NSView {
    private let onClose: () -> Void
    private var closeObserver: NSObjectProtocol?

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        guard let window else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.onClose()
        }
    }

    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }
}

private extension Text {
    func sectionLabel() -> some View {
        font(.system(size: 9.5, weight: .bold))
            .tracking(0.9)
            .foregroundStyle(.secondary)
    }
}
