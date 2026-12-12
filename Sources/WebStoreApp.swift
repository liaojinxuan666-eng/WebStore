import SwiftUI

@main
public struct WebStoreApp: App {
    @StateObject private var storeManager = AppStoreManager()
    @StateObject private var server = LocalHTTPServer.shared
    @State private var activeSession: IPARuntimeSession?

    public init() {}

    public var body: some Scene {
        WindowGroup {
            HomeView(
                storeManager: storeManager,
                server: server,
                activeSession: $activeSession
            )
            .onAppear {
                server.startIfNeeded()
            }
            .onOpenURL { url in
                handleURL(url)
            }
            .fullScreenCover(isPresented: Binding(
                get: { activeSession != nil },
                set: { if !$0 { activeSession?.teardown(); activeSession = nil } }
            )) {
                if let session = activeSession {
                    IPARunnerView(session: session) {
                        session.teardown()
                        activeSession = nil
                    }
                }
            }
        }
    }

    private func handleURL(_ url: URL) {
        server.startIfNeeded()
        if url.scheme?.lowercased() == "webstore" {
            storeManager.loadApps()
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let idStr = comps?.queryItems?.first(where: { $0.name == "id" })?.value,
               let uuid = UUID(uuidString: idStr),
               let app = storeManager.apps.first(where: { $0.id == uuid }),
               let bundle = storeManager.loadGuestBundle(for: uuid) {
                activeSession = IPARuntimeSession(appID: uuid, manifest: app, bundle: bundle, server: server)
            }
            return
        }
        if url.isFileURL {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let app = try? storeManager.installIPA(from: url),
               let bundle = storeManager.loadGuestBundle(for: app.id) {
                activeSession = IPARuntimeSession(appID: app.id, manifest: app, bundle: bundle, server: server)
            }
        }
    }
}
