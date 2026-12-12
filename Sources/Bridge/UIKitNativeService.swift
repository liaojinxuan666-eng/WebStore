import Foundation
import UIKit
import PhotosUI
import SafariServices
import LocalAuthentication
import UniformTypeIdentifiers

/// Executes real UIKit / iOS system framework calls on behalf of a WebStore app.
@MainActor
public final class UIKitNativeService: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
    private var documentContinuation: CheckedContinuation<[String: Any], Error>?
    private var photoContinuation: CheckedContinuation<[String: Any], Error>?

    public func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        while let presented = root.presentedViewController {
            root = presented
        }
        return root
    }

    // MARK: - UIAlertController (.alert & .actionSheet)

    public func showAlert(params: [String: Any], style: UIAlertController.Style) async throws -> [String: Any] {
        guard let presenter = topViewController() else {
            throw NSError(domain: "WebStore.UIKit", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到当前视图控制器"])
        }
        let title = params["title"] as? String
        let message = params["message"] as? String
        let buttons = params["buttons"] as? [[String: Any]] ?? [["title": "确定", "style": "default"]]

        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: title, message: message, preferredStyle: style)
            for (index, btn) in buttons.enumerated() {
                let btnTitle = btn["title"] as? String ?? "确定"
                let styleStr = btn["style"] as? String ?? "default"
                let actionStyle: UIAlertAction.Style
                switch styleStr {
                case "destructive": actionStyle = .destructive
                case "cancel": actionStyle = .cancel
                default: actionStyle = .default
                }
                alert.addAction(UIAlertAction(title: btnTitle, style: actionStyle) { _ in
                    continuation.resume(returning: ["index": index, "title": btnTitle])
                })
            }
            if let popover = alert.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            }
            presenter.present(alert, animated: true)
        }
    }

    // MARK: - UIActivityViewController

    public func share(params: [String: Any]) async throws -> [String: Any] {
        guard let presenter = topViewController() else {
            throw NSError(domain: "WebStore.UIKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "找不到当前视图控制器"])
        }
        var items: [Any] = []
        if let text = params["text"] as? String, !text.isEmpty { items.append(text) }
        if let urlStr = params["url"] as? String, let url = URL(string: urlStr) { items.append(url) }
        if items.isEmpty { items.append("Shared from WebStore") }

        return await withCheckedContinuation { continuation in
            let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
            vc.completionWithItemsHandler = { activity, completed, _, _ in
                continuation.resume(returning: [
                    "completed": completed,
                    "activity": activity?.rawValue ?? ""
                ])
            }
            if let popover = vc.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            }
            presenter.present(vc, animated: true)
        }
    }

    // MARK: - Haptics

    public func haptic(style: String) -> [String: Any] {
        switch style {
        case "light":
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "heavy":
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case "rigid":
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
        case "soft":
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        case "success":
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning":
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error":
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        case "selection":
            UISelectionFeedbackGenerator().selectionChanged()
        default:
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        return ["ok": true]
    }

    // MARK: - UIDocumentPickerViewController

    public func pickFile() async throws -> [String: Any] {
        guard let presenter = topViewController() else {
            throw NSError(domain: "WebStore.UIKit", code: 3, userInfo: [NSLocalizedDescriptionKey: "找不到当前视图控制器"])
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.documentContinuation = continuation
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.delegate = self
            picker.allowsMultipleSelection = false
            presenter.present(picker, animated: true)
        }
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let continuation = documentContinuation else { return }
        documentContinuation = nil
        guard let url = urls.first else {
            continuation.resume(returning: ["cancelled": true])
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let isUTF8 = String(data: data, encoding: .utf8)
            var result: [String: Any] = [
                "cancelled": false,
                "name": url.lastPathComponent,
                "size": data.count,
                "base64": data.base64EncodedString()
            ]
            if let text = isUTF8, data.count <= 262_144 {
                result["text"] = text
            }
            continuation.resume(returning: result)
        } catch {
            continuation.resume(throwing: error)
        }
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        documentContinuation?.resume(returning: ["cancelled": true])
        documentContinuation = nil
    }

    // MARK: - PHPickerViewController

    public func pickPhoto() async throws -> [String: Any] {
        guard let presenter = topViewController() else {
            throw NSError(domain: "WebStore.UIKit", code: 4, userInfo: [NSLocalizedDescriptionKey: "找不到当前视图控制器"])
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.photoContinuation = continuation
            var config = PHPickerConfiguration()
            config.selectionLimit = 1
            config.filter = .images
            let picker = PHPickerViewController(configuration: config)
            picker.delegate = self
            presenter.present(picker, animated: true)
        }
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let continuation = photoContinuation else { return }
        photoContinuation = nil
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
            continuation.resume(returning: ["cancelled": true])
            return
        }
        provider.loadObject(ofClass: UIImage.self) { object, error in
            if let error {
                continuation.resume(throwing: error)
                return
            }
            guard let img = object as? UIImage, let jpeg = img.jpegData(compressionQuality: 0.82) else {
                continuation.resume(returning: ["cancelled": true])
                return
            }
            continuation.resume(returning: [
                "cancelled": false,
                "width": Int(img.size.width),
                "height": Int(img.size.height),
                "dataURL": "data:image/jpeg;base64," + jpeg.base64EncodedString()
            ])
        }
    }

    // MARK: - SFSafariViewController

    public func openSafari(urlString: String) throws -> [String: Any] {
        guard let url = URL(string: urlString), let presenter = topViewController() else {
            throw NSError(domain: "WebStore.UIKit", code: 5, userInfo: [NSLocalizedDescriptionKey: "无效的 URL"])
        }
        let safari = SFSafariViewController(url: url)
        presenter.present(safari, animated: true)
        return ["ok": true]
    }

    // MARK: - Biometrics (Face ID / Touch ID)

    public func authenticateBiometrics(reason: String) async -> [String: Any] {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            return ["authenticated": false, "error": authError?.localizedDescription ?? "设备不支持身份验证"]
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return ["authenticated": ok]
        } catch {
            return ["authenticated": false, "error": error.localizedDescription]
        }
    }

    // MARK: - Clipboard & Device Info

    public func clipboardSet(_ text: String) -> [String: Any] {
        UIPasteboard.general.string = text
        return ["ok": true]
    }

    public func clipboardGet() -> [String: Any] {
        ["text": UIPasteboard.general.string ?? ""]
    }

    public func deviceInfo() -> [String: Any] {
        let dev = UIDevice.current
        dev.isBatteryMonitoringEnabled = true
        let bounds = UIScreen.main.bounds
        return [
            "name": dev.name,
            "model": dev.model,
            "systemName": dev.systemName,
            "systemVersion": dev.systemVersion,
            "batteryLevel": dev.batteryLevel,
            "screenWidth": Int(bounds.width),
            "screenHeight": Int(bounds.height),
            "scale": UIScreen.main.scale
        ]
    }
}
