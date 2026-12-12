import SwiftUI

@main
public struct WebStoreApp: App {
    @StateObject private var storeManager = AppStoreManager()
    @StateObject private var server = LocalHTTPServer.shared
    @State private var activeApp: WebAppManifest?

    public init() {}

    public var body: some Scene {
        WindowGroup {
            HomeView(
                storeManager: storeManager,
                server: server,
                activeApp: $activeApp
            )
            .onAppear {
                server.configure(storeManager: storeManager)
                server.startIfNeeded()
            }
            .onOpenURL { url in
                handleIncomingURL(url)
            }
            .fullScreenCover(item: $activeApp) { app in
                WebAppRunnerView(
                    manifest: app,
                    storeManager: storeManager,
                    server: server,
                    onClose: { activeApp = nil }
                )
            }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "webstore" else { return }
        server.configure(storeManager: storeManager)
        server.startIfNeeded()
        storeManager.loadApps()

        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let idStr = components?.queryItems?.first(where: { $0.name == "id" })?.value,
           let uuid = UUID(uuidString: idStr),
           let target = storeManager.apps.first(where: { $0.id == uuid }) {
            activeApp = target
        }
    }
}
