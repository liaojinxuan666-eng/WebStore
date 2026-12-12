import Foundation
import Network
import UIKit

@MainActor
public final class LocalHTTPServer: ObservableObject {
    public static let shared = LocalHTTPServer()

    @Published public private(set) var isRunning = false
    @Published public private(set) var port: UInt16 = 18492

    private var listener: NWListener?
    private let listenerQueue = DispatchQueue(label: "com.webstore.http.listener", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "com.webstore.http.workers", qos: .userInitiated, attributes: .concurrent)
    private nonisolated let appsRootDirectory: URL
    private var bgTaskID: UIBackgroundTaskIdentifier = .invalid

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.appsRootDirectory = docs.appendingPathComponent("WebApps", isDirectory: true)
    }

    public var portString: String { String(port) }

    public func startIfNeeded() {
        if isRunning, listener != nil { return }
        start(preferredPort: 18492)
    }

    public func keepAliveForProfileDownload() {
        if bgTaskID != .invalid { UIApplication.shared.endBackgroundTask(bgTaskID) }
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "WebStoreProfile") { [weak self] in
            Task { @MainActor in
                if let id = self?.bgTaskID, id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                    self?.bgTaskID = .invalid
                }
            }
        }
    }

    private func start(preferredPort: UInt16) {
        listener?.cancel()
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: preferredPort) ?? .any
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    if case .ready = state {
                        if let p = newListener.port?.rawValue { self.port = p }
                        self.isRunning = true
                    } else if case .failed = state {
                        self.isRunning = false
                        if preferredPort != 0 { self.start(preferredPort: 0) }
                    }
                }
            }
            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener = newListener
            newListener.start(queue: listenerQueue)
        } catch {
            if preferredPort != 0 { start(preferredPort: 0) }
        }
    }

    public func installProfileURL(for manifest: WebAppManifest) -> URL {
        URL(string: "http://127.0.0.1:\(portString)/install/\(manifest.id.uuidString).mobileconfig")!
    }

    private nonisolated func handleConnection(_ conn: NWConnection) {
        conn.start(queue: workerQueue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data else { conn.cancel(); return }
            let headerStr = String(data: data, encoding: .utf8) ?? ""
            self.workerQueue.async {
                let resp = self.routeBackground(headerStr)
                conn.send(content: resp, completion: .contentProcessed { _ in conn.cancel() })
            }
        }
    }

    private nonisolated func routeBackground(_ requestHeader: String) -> Data {
        let firstLine = requestHeader.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return httpResp("400 Bad Request", "text/plain", Data(), isolate: false) }
        let rawTarget = String(parts[1])
        let path = (rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget).removingPercentEncoding ?? rawTarget

        // 1. Built-in IPA WASM Runtime endpoints (COOP + COEP enabled!)
        if path == "/ipa-runtime/index.html" {
            return httpResp("200 OK", "text/html; charset=utf-8", Data(AArch64WasmRuntimeJS.hostHTML.utf8), isolate: true)
        }
        if path == "/ipa-runtime/worker.js" {
            return httpResp("200 OK", "application/javascript; charset=utf-8", Data(AArch64WasmRuntimeJS.workerJS.utf8), isolate: true)
        }

        // 2. Guest IPA image & metadata: /ipa/<uuid>/bundle.json & /ipa/<uuid>/image.bin
        if path.hasPrefix("/ipa/") {
            let comps = path.dropFirst("/ipa/".count).split(separator: "/", maxSplits: 1)
            if comps.count == 2, let uuid = UUID(uuidString: String(comps[0])) {
                let fileName = String(comps[1])
                let fileURL = appsRootDirectory.appendingPathComponent(uuid.uuidString).appendingPathComponent(fileName)
                if let data = try? Data(contentsOf: fileURL) {
                    let mime = fileName.hasSuffix(".json") ? "application/json" : "application/octet-stream"
                    return httpResp("200 OK", mime, data, isolate: true)
                }
            }
        }

        // 3. Desktop Web Clip profile: /install/<uuid>.mobileconfig
        if path.hasPrefix("/install/") && path.hasSuffix(".mobileconfig") {
            let idStr = String(path.dropFirst("/install/".count).dropLast(".mobileconfig".count))
            if let uuid = UUID(uuidString: idStr) {
                let dir = appsRootDirectory.appendingPathComponent(uuid.uuidString)
                if let mData = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
                   let manifest = try? JSONDecoder().decode(WebAppManifest.self, from: mData) {
                    let iconData = try? Data(contentsOf: dir.appendingPathComponent("icon.png"))
                    let profile = MobileConfigBuilder.buildProfile(for: manifest, iconPNGData: iconData)
                    return httpResp("200 OK", "application/x-apple-aspen-config", profile, isolate: false,
                                    extra: ["Content-Disposition: attachment; filename=\"\(uuid.uuidString).mobileconfig\""])
                }
            }
        }

        return httpResp("404 Not Found", "text/plain", Data("Not Found".utf8), isolate: true)
    }

    private nonisolated func httpResp(_ status: String, _ contentType: String, _ body: Data, isolate: Bool, extra: [String] = []) -> Data {
        var h = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store"
        ]
        if isolate {
            h.append("Cross-Origin-Opener-Policy: same-origin")
            h.append("Cross-Origin-Embedder-Policy: require-corp")
            h.append("Cross-Origin-Resource-Policy: same-origin")
        }
        h.append(contentsOf: extra)
        var d = Data((h.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        d.append(body)
        return d
    }
}
