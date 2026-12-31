import SwiftUI

@main
struct DroidMacMobileApp: App {
    @StateObject private var client = RemoteClient()

    var body: some Scene {
        WindowGroup {
            RootView(client: client)
                .preferredColorScheme(.dark)
        }
    }
}
