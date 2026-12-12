import Foundation
import WebKit

/// Routes window.WebStore async JS calls to UIKit, SwiftUI, Sandboxed FS, and URLSession.
@MainActor
public final class NativeBridgeRouter: NSObject, WKScriptMessageHandler {
    public weak var webView: WKWebView?
    public let appID: UUID
    public let appDataDir: URL
    public let uikitService = UIKitNativeService()
    public let swiftuiState: SwiftUIRuntimeState
    public var onCloseApp: (() -> Void)?

    public init(appID: UUID, appDataDir: URL, swiftuiState: SwiftUIRuntimeState, onCloseApp: (() -> Void)?) {
        self.appID = appID
        self.appDataDir = appDataDir
        self.swiftuiState = swiftuiState
        self.onCloseApp = onCloseApp
        super.init()

        try? FileManager.default.createDirectory(at: appDataDir, withIntermediateDirectories: true)

        self.swiftuiState.onEvent = { [weak self] eventName, payload in
            self?.dispatchEventToJS(eventName: eventName, payload: payload)
        }
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let callID = body["id"] as? String,
              let namespace = body["namespace"] as? String,
              let method = body["method"] as? String else {
            return
        }
        let params = body["params"] as? [String: Any] ?? [:]

        Task { @MainActor in
            do {
                let result = try await self.handle(namespace: namespace, method: method, params: params)
                self.resolveJS(callID: callID, result: result)
            } catch {
                self.rejectJS(callID: callID, message: error.localizedDescription)
            }
        }
    }

    private func handle(namespace: String, method: String, params: [String: Any]) async throws -> Any {
        switch (namespace, method) {
        // MARK: UIKit
        case ("uikit", "alert"):
            return try await uikitService.showAlert(params: params, style: .alert)
        case ("uikit", "actionSheet"):
            return try await uikitService.showAlert(params: params, style: .actionSheet)
        case ("uikit", "share"):
            return try await uikitService.share(params: params)
        case ("uikit", "haptic"):
            return uikitService.haptic(style: params["style"] as? String ?? "medium")
        case ("uikit", "pickFile"):
            return try await uikitService.pickFile()
        case ("uikit", "pickPhoto"):
            return try await uikitService.pickPhoto()
        case ("uikit", "openSafari"):
            return try uikitService.openSafari(urlString: params["url"] as? String ?? "")
        case ("uikit", "biometrics"):
            return await uikitService.authenticateBiometrics(reason: params["reason"] as? String ?? "验证身份")
        case ("uikit", "clipboardSet"):
            return uikitService.clipboardSet(params["text"] as? String ?? "")
        case ("uikit", "clipboardGet"):
            return uikitService.clipboardGet()
        case ("uikit", "deviceInfo"):
            return uikitService.deviceInfo()

        // MARK: SwiftUI Declarative Engine
        case ("swiftui", "render"):
            guard let tree = params["tree"] else {
                throw NSError(domain: "WebStore.SwiftUI", code: 1, userInfo: [NSLocalizedDescriptionKey: "缺少 tree 参数"])
            }
            try swiftuiState.updateRoot(from: tree)
            return ["ok": true]
        case ("swiftui", "presentSheet"):
            guard let tree = params["tree"] else {
                throw NSError(domain: "WebStore.SwiftUI", code: 2, userInfo: [NSLocalizedDescriptionKey: "缺少 tree 参数"])
            }
            try swiftuiState.presentSheet(from: tree)
            return ["ok": true]
        case ("swiftui", "dismissSheet"):
            swiftuiState.dismissSheet()
            return ["ok": true]

        // MARK: Sandboxed FS
        case ("fs", "writeText"):
            let rel = params["path"] as? String ?? ""
            let content = params["content"] as? String ?? ""
            let url = try safeSandboxURL(for: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url, options: .atomic)
            return ["ok": true, "bytes": content.utf8.count]
        case ("fs", "readText"):
            let rel = params["path"] as? String ?? ""
            let url = try safeSandboxURL(for: rel)
            let text = try String(contentsOf: url, encoding: .utf8)
            return ["content": text]
        case ("fs", "list"):
            let rel = params["path"] as? String ?? ""
            let url = try safeSandboxURL(for: rel)
            let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return ["items": items.sorted()]
        case ("fs", "remove"):
            let rel = params["path"] as? String ?? ""
            let url = try safeSandboxURL(for: rel)
            try FileManager.default.removeItem(at: url)
            return ["ok": true]

        // MARK: CORS-Free Native Fetch
        case ("net", "fetch"):
            guard let urlStr = params["url"] as? String, let url = URL(string: urlStr) else {
                throw NSError(domain: "WebStore.Net", code: 1, userInfo: [NSLocalizedDescriptionKey: "无效的 URL"])
            }
            var req = URLRequest(url: url)
            req.httpMethod = (params["method"] as? String ?? "GET").uppercased()
            if let headers = params["headers"] as? [String: String] {
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            }
            if let bodyStr = params["body"] as? String {
                req.httpBody = Data(bodyStr.utf8)
            }
            let (data, resp) = try await URLSession.shared.data(for: req)
            let http = resp as? HTTPURLResponse
            return [
                "status": http?.statusCode ?? 200,
                "text": String(data: data, encoding: .utf8) ?? "",
                "base64": data.base64EncodedString()
            ]

        // MARK: System
        case ("system", "closeApp"):
            onCloseApp?()
            return ["ok": true]

        default:
            throw NSError(domain: "WebStore.Bridge", code: 404, userInfo: [NSLocalizedDescriptionKey: "未知原生接口: \(namespace).\(method)"])
        }
    }

    private func safeSandboxURL(for relativePath: String) throws -> URL {
        let base = appDataDir.standardizedFileURL
        let clean = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let target = clean.isEmpty ? base : base.appendingPathComponent(clean).standardizedFileURL
        guard target.path == base.path || target.path.hasPrefix(base.path + "/") else {
            throw NSError(domain: "WebStore.FS", code: 403, userInfo: [NSLocalizedDescriptionKey: "越权文件路径"])
        }
        return target
    }

    private func resolveJS(callID: String, result: Any) {
        let jsonString = encodeJSON(result) ?? "null"
        let js = "window.__webstore_resolve(\(encodeJSON(callID) ?? "\"\""), \(jsonString));"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func rejectJS(callID: String, message: String) {
        let js = "window.__webstore_reject(\(encodeJSON(callID) ?? "\"\""), \(encodeJSON(message) ?? "\"Error\""));"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    public func dispatchEventToJS(eventName: String, payload: [String: Any]) {
        let js = "window.__webstore_dispatchEvent(\(encodeJSON(eventName) ?? "\"\""), \(encodeJSON(payload) ?? "{}"));"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    private func encodeJSON(_ value: Any) -> String? {
        if let str = value as? String {
            if let data = try? JSONEncoder().encode(str) {
                return String(data: data, encoding: .utf8)
            }
        }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
