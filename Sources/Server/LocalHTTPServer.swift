import Foundation
import Network

/// Lightweight pure-Swift HTTP/1.1 server powered by Network.framework.
/// - Serves local app static files under /apps/<uuid>/* with COOP + COEP headers
///   to unlock SharedArrayBuffer, WASM SIMD/Threads, and full WebKit JIT.
/// - Serves Apple Web Clip profiles under /install/<uuid>.mobileconfig.
@MainActor
public final class LocalHTTPServer: ObservableObject {
    public static let shared = LocalHTTPServer()

    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var port: UInt16 = 18492

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.webstore.httpserver", qos: .userInitiated)
    private weak var storeManager: AppStoreManager?

    private init() {}

    public func configure(storeManager: AppStoreManager) {
        self.storeManager = storeManager
    }

    public func startIfNeeded() {
        if isRunning, listener != nil { return }
        start(preferredPort: 18492)
    }

    private func start(preferredPort: UInt16) {
        stop()
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwPort = NWEndpoint.Port(rawValue: preferredPort) ?? .any
            let newListener = try NWListener(using: params, on: nwPort)

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if let actualPort = newListener.port?.rawValue {
                            self.port = actualPort
                        }
                        self.isRunning = true
                    case .failed:
                        self.isRunning = false
                        if preferredPort != 0 {
                            self.start(preferredPort: 0)
                        }
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }

            self.listener = newListener
            newListener.start(queue: queue)
        } catch {
            if preferredPort != 0 {
                start(preferredPort: 0)
            }
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    public func appEntryURL(for manifest: WebAppManifest) -> URL {
        if let remote = manifest.remoteURL, !remote.isEmpty, let url = URL(string: remote) {
            return url
        }
        let cleanEntry = manifest.entry.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "http://127.0.0.1:\(port)/apps/\(manifest.id.uuidString)/\(cleanEntry)")!
    }

    public func installProfileURL(for manifest: WebAppManifest) -> URL {
        URL(string: "http://127.0.0.1:\(port)/install/\(manifest.id.uuidString).mobileconfig")!
    }

    // MARK: - Connection Handling

    private nonisolated func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private nonisolated func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data { accumulated.append(data) }

            let headerDelimiter = Data("\r\n\r\n".utf8)
            if let range = accumulated.range(of: headerDelimiter) {
                let headerData = accumulated[..<range.lowerBound]
                let requestString = String(data: headerData, encoding: .utf8) ?? ""
                Task { @MainActor in
                    let response = self.route(requestHeader: requestString)
                    self.send(response, on: connection)
                }
            } else if isComplete || error != nil || accumulated.count > 1_048_576 {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: accumulated)
            }
        }
    }

    private nonisolated func send(_ responseData: Data, on connection: NWConnection) {
        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Routing

    private func route(requestHeader: String) -> Data {
        let lines = requestHeader.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8), isolateHeaders: false)
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            return httpResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8), isolateHeaders: false)
        }

        let rawTarget = String(parts[1])
        let pathOnly = rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget
        let decodedPath = pathOnly.removingPercentEncoding ?? pathOnly

        if decodedPath == "/api/ping" {
            let payload = #"{"status":"ok","server":"WebStore","jit":"webkit-enabled","coop_coep":true}"#
            return httpResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(payload.utf8), isolateHeaders: true)
        }

        // Route 1: /install/<uuid>.mobileconfig
        if decodedPath.hasPrefix("/install/") && decodedPath.hasSuffix(".mobileconfig") {
            let fileName = String(decodedPath.dropFirst("/install/".count))
            let idStr = String(fileName.dropLast(".mobileconfig".count))
            if let uuid = UUID(uuidString: idStr),
               let manager = storeManager,
               let manifest = manager.apps.first(where: { $0.id == uuid }) {
                let iconData = manager.iconData(for: manifest.id)
                let profile = MobileConfigBuilder.buildProfile(for: manifest, iconPNGData: iconData)
                let extra = [
                    "Content-Disposition: attachment; filename=\"\(manifest.id.uuidString).mobileconfig\"",
                    "Cache-Control: no-store"
                ]
                return httpResponse(
                    status: "200 OK",
                    contentType: "application/x-apple-aspen-config",
                    body: profile,
                    isolateHeaders: false,
                    extraHeaders: extra
                )
            }
            return httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data("Profile Not Found".utf8), isolateHeaders: false)
        }

        // Route 2: /apps/<uuid>/<relativePath>
        if decodedPath.hasPrefix("/apps/") {
            let rest = String(decodedPath.dropFirst("/apps/".count))
            let segments = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard let idSegment = segments.first,
                  let uuid = UUID(uuidString: String(idSegment)),
                  let manager = storeManager else {
                return httpResponse(status: "404 Not Found", contentType: "text/plain", body: Data("App Not Found".utf8), isolateHeaders: true)
            }

            let wwwDir = manager.wwwDirectory(for: uuid).standardizedFileURL
            var relPath = segments.count > 1 ? String(segments[1]) : ""
            if relPath.isEmpty || relPath.hasSuffix("/") {
                relPath += "index.html"
            }

            let targetFile = wwwDir.appendingPathComponent(relPath).standardizedFileURL
            guard targetFile.path == wwwDir.path || targetFile.path.hasPrefix(wwwDir.path + "/") else {
                return httpResponse(status: "403 Forbidden", contentType: "text/plain", body: Data("Forbidden".utf8), isolateHeaders: true)
            }

            var isDir: ObjCBool = false
            var resolvedFile = targetFile
            if FileManager.default.fileExists(atPath: resolvedFile.path, isDirectory: &isDir), isDir.boolValue {
                resolvedFile = resolvedFile.appendingPathComponent("index.html")
            }

            if let data = try? Data(contentsOf: resolvedFile) {
                let mime = mimeType(for: resolvedFile.pathExtension.lowercased())
                return httpResponse(status: "200 OK", contentType: mime, body: data, isolateHeaders: true)
            }
        }

        return httpResponse(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("404 Not Found".utf8), isolateHeaders: true)
    }

    private func httpResponse(
        status: String,
        contentType: String,
        body: Data,
        isolateHeaders: Bool,
        extraHeaders: [String] = []
    ) -> Data {
        var headers = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store"
        ]
        if isolateHeaders {
            headers.append("Cross-Origin-Opener-Policy: same-origin")
            headers.append("Cross-Origin-Embedder-Policy: require-corp")
            headers.append("Cross-Origin-Resource-Policy: same-origin")
        }
        headers.append(contentsOf: extraHeaders)

        var data = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        data.append(body)
        return data
    }

    private func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "wasm": return "application/wasm"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "gif": return "image/gif"
        case "ico": return "image/x-icon"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "mp4": return "video/mp4"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "txt", "md": return "text/plain; charset=utf-8"
        default: return "application/octet-stream"
        }
    }
}
