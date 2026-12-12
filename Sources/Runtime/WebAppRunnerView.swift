import SwiftUI
import WebKit

/// Full-screen runtime hosting either:
/// - `.hybrid`: Visible WKWebView + native UIKit/SwiftUI sheets & APIs
/// - `.native`: Hidden headless WKWebView (JS/WASM JIT logic) + 100% real SwiftUI root UI
public struct WebAppRunnerView: View {
    public let manifest: WebAppManifest
    @ObservedObject public var storeManager: AppStoreManager
    @ObservedObject public var server: LocalHTTPServer
    public let onClose: () -> Void

    @StateObject private var swiftuiState = SwiftUIRuntimeState()
    @State private var showControls = false

    public init(
        manifest: WebAppManifest,
        storeManager: AppStoreManager,
        server: LocalHTTPServer,
        onClose: @escaping () -> Void
    ) {
        self.manifest = manifest
        self.storeManager = storeManager
        self.server = server
        self.onClose = onClose
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            let entryURL = server.appEntryURL(for: manifest)
            let dataDir = storeManager.dataDirectory(for: manifest.id)

            // WebKit JIT + Native Bridge runtime (visible in hybrid, headless in pure native)
            WebStoreWebViewRepresentable(
                appID: manifest.id,
                url: entryURL,
                appDataDir: dataDir,
                swiftuiState: swiftuiState,
                onCloseApp: onClose
            )
            .ignoresSafeArea()
            .opacity(manifest.mode == .native ? 0.001 : 1.0)
            .allowsHitTesting(manifest.mode != .native)

            // Pure Native mode renders 100% real SwiftUI root view tree
            if manifest.mode == .native {
                if let rootNode = swiftuiState.rootNode {
                    DynamicSwiftUIRenderer(node: rootNode, state: swiftuiState)
                } else {
                    ProgressView("正在启动原生运行时…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(.systemGroupedBackground))
                }
            }

            // Minimal translucent exit pill in top-right corner
            HStack(spacing: 8) {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
            }
            .padding(.top, 8)
            .padding(.trailing, 14)
        }
        .sheet(isPresented: $swiftuiState.isSheetPresented) {
            if let sheetNode = swiftuiState.sheetNode {
                DynamicSwiftUIRenderer(node: sheetNode, state: swiftuiState)
            }
        }
        .onAppear {
            server.startIfNeeded()
        }
    }
}

private struct WebStoreWebViewRepresentable: UIViewRepresentable {
    let appID: UUID
    let url: URL
    let appDataDir: URL
    let swiftuiState: SwiftUIRuntimeState
    let onCloseApp: () -> Void

    func makeCoordinator() -> NativeBridgeRouter {
        NativeBridgeRouter(
            appID: appID,
            appDataDir: appDataDir,
            swiftuiState: swiftuiState,
            onCloseApp: onCloseApp
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        // Per-app isolated WKWebsiteDataStore on iOS 17+
        if #available(iOS 17.0, *) {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: appID)
        }

        let userContent = WKUserContentController()
        let sdkScript = WKUserScript(
            source: WebStoreSDKScript.source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        userContent.addUserScript(sdkScript)
        userContent.add(context.coordinator, name: "webstore")
        config.userContentController = userContent

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }

        context.coordinator.webView = webView
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: NativeBridgeRouter) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "webstore")
    }
}
