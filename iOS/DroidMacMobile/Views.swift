import SwiftUI
import UniformTypeIdentifiers
import UIKit

// MARK: - Root

struct RootView: View {
    @ObservedObject var client: RemoteClient

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            switch client.phase {
            case .connected:
                LibraryView(client: client)
            case .idle, .browsing, .connecting, .needCode:
                ConnectView(client: client)
            }
        }
        .onAppear { client.startBrowsing() }
        .onChange(of: client.phase) { _, phase in
            if phase != .connected { client.activeApp = nil }
        }
        .fullScreenCover(item: $client.activeApp) { app in
            RemoteSessionView(client: client, app: app)
        }
    }
}

// MARK: - Pairing

struct ConnectView: View {
    @ObservedObject var client: RemoteClient
    @State private var selected: RemoteClient.DiscoveredHost?
    @State private var code = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                hostsCard
                if let selected {
                    codeCard(for: selected)
                }
                if let error = client.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Text("Open DroidMac on your Mac, click the phone icon, and turn on "
                     + "Allow connections. The pairing code appears there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(22)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.5)],
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                    Image(systemName: "iphone.gen3")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color.black.opacity(0.75))
                }
                .frame(width: 42, height: 42)

                VStack(alignment: .leading, spacing: 1) {
                    Text("DroidMac")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("Your Mac's Android apps, on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var hostsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MAC ON THIS NETWORK")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    client.startBrowsing()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Discover Macs that are sharing DroidMac on this network")
            }

            if client.hosts.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for DroidMac…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                ForEach(client.hosts) { host in
                    Button {
                        selected = host
                        client.lastError = nil
                        codeFocused = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: host == selected
                                  ? "checkmark.circle.fill" : "desktopcomputer")
                                .foregroundStyle(host == selected ? Theme.accent : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(host.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.primary)
                                Text("DroidMac host")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Select this Mac to pair with")
                    .accessibilityIdentifier("host-row-\(host.name)")

                    if host != client.hosts.last { Divider().overlay(Theme.stroke) }
                }
            }
        }
        .padding(15)
        .card()
    }

    private func codeCard(for host: RemoteClient.DiscoveredHost) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PAIR WITH \(host.name.uppercased())")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)

            TextField("6-digit code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 24, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
                .focused($codeFocused)
                .accessibilityIdentifier("pairing-code")
                .onChange(of: code) { _, value in
                    let digits = value.filter(\.isNumber)
                    if digits != value { code = String(digits.prefix(6)) }
                }

            if client.phase == .connecting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Connecting…").font(.subheadline)
                }
            } else {
                Button {
                    client.connect(to: host, code: code)
                } label: {
                    Text("Connect")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 11).fill(Theme.accent))
                        .foregroundStyle(Color.black.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("connect")
                .disabled(code.count != 6)
                .opacity(code.count == 6 ? 1 : 0.4)
                .help("Pair with the selected Mac")
            }
        }
        .padding(15)
        .card()
    }
}

// MARK: - Library

struct LibraryView: View {
    @ObservedObject var client: RemoteClient
    @State private var importing = false
    @State private var confirmDisconnect = false

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 14)]
    private static let apkTypes: [UTType] =
        ["apk", "apkm", "xapk", "apks", "apkx"].compactMap { UTType(filenameExtension: $0) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    accountCard
                    statusRow
                    if client.apps.isEmpty {
                        emptyCard
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(client.apps) { app in
                                appCell(app)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(client.hostName.isEmpty ? "DroidMac" : client.hostName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        client.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .help("Refresh apps from the paired Mac")
                    Button {
                        importing = true
                    } label: {
                        Image(systemName: "plus.app")
                    }
                    .help("Choose an APK and upload it to the paired Mac")
                    Button {
                        confirmDisconnect = true
                    } label: {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                    }
                    .help("Disconnect from this Mac")
                }
            }
        }
        .tint(Theme.accent)
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: Self.apkTypes,
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                client.upload(apk: url)
            }
        }
        .confirmationDialog("Disconnect from \(client.hostName)?",
                            isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { client.disconnect() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("DroidMac", isPresented: Binding(
            get: { client.lastError != nil },
            set: { if !$0 { client.lastError = nil } }
        )) {
            Button("OK", role: .cancel) { client.lastError = nil }
        } message: {
            Text(client.lastError ?? "")
        }
    }

    private var accountCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.white.opacity(0.07))
                Image(systemName: "g.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text("GOOGLE ACCOUNT")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Text(client.account.isEmpty ? "Not signed in on your Mac" : client.account)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("One login, managed on the Mac and bundled into every app.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
        }
        .padding(14)
        .card()
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 6, height: 6)
            Text(client.status.isEmpty ? "Connected" : client.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text("\(client.apps.count) apps")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var emptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 26))
                .foregroundStyle(.secondary)
            Text("No apps yet")
                .font(.headline)
            Text("Build one in DroidMac on your Mac, or import an APK here — "
                 + "it installs on the Mac and appears in this library.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Import APK") { importing = true }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .padding(.top, 2)
                .help("Choose an APK and upload it to the paired Mac")
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .card()
    }

    private func appCell(_ app: RemoteClient.MobileApp) -> some View {
        Button {
            client.launch(app)
        } label: {
            VStack(spacing: 8) {
                Group {
                    if let icon = app.icon {
                        Image(uiImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))

                Text(app.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.primary)
                Text(app.package)
                    .font(.system(size: 8.5, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .padding(.horizontal, 6)
            .card()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("app-\(app.package)")
        .help("Open this app in the remote session")
    }
}

// MARK: - Session

struct RemoteSessionView: View {
    @ObservedObject var client: RemoteClient
    let app: RemoteClient.MobileApp

    @Environment(\.dismiss) private var dismiss
    @State private var showKeyboard = false
    @State private var typed = ""
    @State private var dragging = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { area in
                ZStack {
                    Color.black
                    if let image = client.frame {
                        let rect = Self.aspectFit(image.size, in: area.size)
                        Image(uiImage: image)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: rect.width, height: rect.height)
                            .position(x: area.size.width / 2, y: area.size.height / 2)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Live Mac app")
                            .accessibilityIdentifier("mirror")
                            .gesture(pointer(in: rect))
                    } else {
                        VStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                            Text(client.status.isEmpty ? "Waiting for the Mac…" : client.status)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.7))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 30)
                        }
                    }
                }
            }
            if showKeyboard { keyboardBar }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .onDisappear { client.stopCurrentApp() }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 30)
            }
            .help("Close the remote session")
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(client.status.isEmpty ? "Live from your Mac" : client.status)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                showKeyboard.toggle()
                if showKeyboard { typing = true }
            } label: {
                Image(systemName: showKeyboard ? "keyboard.fill" : "keyboard")
                    .frame(width: 34, height: 30)
            }
            .help("Show or hide the keyboard controls")
            Button {
                client.stopCurrentApp()
                dismiss()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 30)
            }
            .accessibilityIdentifier("stop-session")
            .help("Stop sharing the current app")
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.05))
    }

    private var keyboardBar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    keyButton("escape", "escape")
                    keyButton("tab", "arrow.right.to.line")
                    keyButton("backspace", "delete.left")
                    keyButton("return", "return")
                    keyButton("up", "arrow.up")
                    keyButton("down", "arrow.down")
                    keyButton("left", "arrow.left")
                    keyButton("right", "arrow.right")
                }
                .padding(.horizontal, 2)
            }
            HStack(spacing: 8) {
                TextField("Type to the app", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .focused($typing)
                    .onSubmit {
                        client.sendText(typed)
                        typed = ""
                    }
                Button("Send") {
                    client.sendText(typed)
                    typed = ""
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(typed.isEmpty)
                .help("Send typed text to the shared app")
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.07))
    }

    private func keyButton(_ key: String, _ symbol: String) -> some View {
        Button {
            client.sendKey(key)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 40, height: 28)
        }
        .buttonStyle(.bordered)
        .tint(.white.opacity(0.5))
        .help("Send the \(key) key to the shared app")
    }

    private func pointer(in rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard rect.width > 0, rect.height > 0 else { return }
                let x = (value.location.x - rect.minX) / rect.width
                let y = (value.location.y - rect.minY) / rect.height
                guard x >= 0, x <= 1, y >= 0, y <= 1 else { return }
                client.touch(x: x, y: y, phase: dragging ? "moved" : "began")
                dragging = true
            }
            .onEnded { value in
                guard rect.width > 0, rect.height > 0 else { return }
                let x = min(max((value.location.x - rect.minX) / rect.width, 0), 1)
                let y = min(max((value.location.y - rect.minY) / rect.height, 0), 1)
                dragging = false
                client.touch(x: x, y: y, phase: "ended")
            }
    }

    static func aspectFit(_ size: CGSize, in bounds: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else {
            return .zero
        }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: (bounds.width - width) / 2,
                      y: (bounds.height - height) / 2,
                      width: width,
                      height: height)
    }
}

// MARK: - Theme

enum Theme {
    static let accent = Color(red: 0.29, green: 0.77, blue: 0.66)
    static let background = LinearGradient(
        colors: [Color(red: 0.05, green: 0.06, blue: 0.08),
                 Color(red: 0.07, green: 0.09, blue: 0.12)],
        startPoint: .top, endPoint: .bottom)
    static let card = Color.white.opacity(0.06)
    static let stroke = Color.white.opacity(0.09)
}

private struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1))
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}
