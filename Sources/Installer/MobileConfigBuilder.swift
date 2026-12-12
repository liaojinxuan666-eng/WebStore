import Foundation
import UIKit

/// Generates an Apple Web Clip .mobileconfig profile that places a full-screen
/// Home Screen icon launching WebStore directly into the target local app.
public enum MobileConfigBuilder {

    public static func buildProfile(for manifest: WebAppManifest, iconPNGData: Data?) -> Data {
        let profileUUID = UUID().uuidString
        let clipUUID = UUID().uuidString
        let appIDString = manifest.id.uuidString

        // Instant zero-latency trampoline page stored inside the Web Clip URL.
        // Tapping the Home Screen icon opens WebStore via URL Scheme, which boots
        // the local HTTP server and launches the app with full WASM JIT + UIKit/SwiftUI.
        let trampolineHTML = """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
          <title>\(escapeXML(manifest.name))</title>
          <style>
            body{margin:0;height:100vh;display:flex;flex-direction:column;align-items:center;justify-content:center;
            background:#0b0c10;color:#fff;font-family:-apple-system,BlinkMacSystemFont,sans-serif;}
            a{margin-top:16px;padding:12px 24px;border-radius:12px;background:#007AFF;color:#fff;text-decoration:none;font-weight:600;}
          </style>
          <script>
            function launch(){ window.location.href = "webstore://open?id=\(appIDString)"; }
            window.addEventListener("pageshow", launch);
            launch();
          </script>
        </head>
        <body>
          <div>正在启动 \(escapeXML(manifest.name))…</div>
          <a href="webstore://open?id=\(appIDString)">立即打开</a>
        </body>
        </html>
        """

        let trampolineBase64 = Data(trampolineHTML.utf8).base64EncodedString()
        let clipURL = "data:text/html;charset=utf-8;base64,\(trampolineBase64)"

        let finalIconData = iconPNGData ?? renderDefaultIconPNG(symbol: manifest.sfSymbol, hex: manifest.accentHex)
        let iconBlock: String
        if let png = finalIconData {
            iconBlock = """
                <key>Icon</key>
                <data>\(png.base64EncodedString())</data>
            """
        } else {
            iconBlock = ""
        }

        let safeName = escapeXML(manifest.name)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>PayloadContent</key>
            <array>
                <dict>
                    <key>FullScreen</key>
                    <true/>
        \(iconBlock)
                    <key>IgnoreManifestScope</key>
                    <true/>
                    <key>IsRemovable</key>
                    <true/>
                    <key>Label</key>
                    <string>\(safeName)</string>
                    <key>PayloadDescription</key>
                    <string>WebStore 本地应用桌面快捷方式</string>
                    <key>PayloadDisplayName</key>
                    <string>\(safeName)</string>
                    <key>PayloadIdentifier</key>
                    <string>com.webstore.clip.\(appIDString)</string>
                    <key>PayloadType</key>
                    <string>com.apple.webClip.managed</string>
                    <key>PayloadUUID</key>
                    <string>\(clipUUID)</string>
                    <key>PayloadVersion</key>
                    <integer>1</integer>
                    <key>Precomposed</key>
                    <true/>
                    <key>URL</key>
                    <string>\(escapeXML(clipURL))</string>
                </dict>
            </array>
            <key>PayloadDescription</key>
            <string>安装「\(safeName)」到主屏幕（由 WebStore 本地运行时驱动）</string>
            <key>PayloadDisplayName</key>
            <string>\(safeName) (WebStore)</string>
            <key>PayloadIdentifier</key>
            <string>com.webstore.profile.\(appIDString)</string>
            <key>PayloadOrganization</key>
            <string>WebStore</string>
            <key>PayloadRemovalDisallowed</key>
            <false/>
            <key>PayloadType</key>
            <string>Configuration</string>
            <key>PayloadUUID</key>
            <string>\(profileUUID)</string>
            <key>PayloadVersion</key>
            <integer>1</integer>
        </dict>
        </plist>
        """
        return Data(xml.utf8)
    }

    public static func renderDefaultIconPNG(symbol: String, hex: String) -> Data? {
        let size = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        let uiColor = UIColor(hex: hex) ?? .systemBlue

        let image = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 56)
            uiColor.setFill()
            path.fill()

            let config = UIImage.SymbolConfiguration(pointSize: 112, weight: .semibold)
            if let sym = UIImage(systemName: symbol, withConfiguration: config)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                let symSize = sym.size
                let origin = CGPoint(
                    x: (size.width - symSize.width) / 2,
                    y: (size.height - symSize.height) / 2
                )
                sym.draw(at: origin)
            }
        }
        return image.pngData()
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

private extension UIColor {
    convenience init?(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        self.init(
            red: CGFloat((val & 0xFF0000) >> 16) / 255.0,
            green: CGFloat((val & 0x00FF00) >> 8) / 255.0,
            blue: CGFloat(val & 0x0000FF) / 255.0,
            alpha: 1.0
        )
    }
}
