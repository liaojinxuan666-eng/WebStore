import Foundation
import UIKit

public enum MobileConfigBuilder {
    public static func buildProfile(for manifest: WebAppManifest, iconPNGData: Data?) -> Data {
        let profileUUID = UUID().uuidString
        let clipUUID = UUID().uuidString
        let appIDString = manifest.id.uuidString
        let safeName = escapeXML(manifest.name)

        let trampolineHTML = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <script>function go(){location.href="webstore://open?id=\(appIDString)";}window.addEventListener("pageshow",go);go();</script>
        </head><body style="background:#000;color:#fff;font-family:-apple-system;display:flex;height:100vh;align-items:center;justify-content:center">
        <a href="webstore://open?id=\(appIDString)" style="color:#0a84ff;font-size:18px;text-decoration:none">启动 \(safeName)</a></body></html>
        """
        let clipURL = "data:text/html;charset=utf-8;base64,\(Data(trampolineHTML.utf8).base64EncodedString())"
        let png = iconPNGData ?? renderDefaultIconPNG(symbol: manifest.sfSymbol, hex: manifest.accentHex)
        let iconBlock = png.map { "<key>Icon</key><data>\($0.base64EncodedString())</data>" } ?? ""

        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>PayloadContent</key><array><dict>
                <key>FullScreen</key><true/>
                \(iconBlock)
                <key>IgnoreManifestScope</key><true/>
                <key>IsRemovable</key><true/>
                <key>Label</key><string>\(safeName)</string>
                <key>PayloadDisplayName</key><string>\(safeName)</string>
                <key>PayloadIdentifier</key><string>com.webstore.clip.\(appIDString)</string>
                <key>PayloadType</key><string>com.apple.webClip.managed</string>
                <key>PayloadUUID</key><string>\(clipUUID)</string>
                <key>PayloadVersion</key><integer>1</integer>
                <key>Precomposed</key><true/>
                <key>URL</key><string>\(escapeXML(clipURL))</string>
            </dict></array>
            <key>PayloadDisplayName</key><string>\(safeName) (WebStore)</string>
            <key>PayloadIdentifier</key><string>com.webstore.profile.\(appIDString)</string>
            <key>PayloadOrganization</key><string>WebStore</string>
            <key>PayloadRemovalDisallowed</key><false/>
            <key>PayloadType</key><string>Configuration</string>
            <key>PayloadUUID</key><string>\(profileUUID)</string>
            <key>PayloadVersion</key><integer>1</integer>
        </dict></plist>
        """
        return Data(xml.utf8)
    }

    public static func renderDefaultIconPNG(symbol: String, hex: String) -> Data? {
        let size = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { _ in
            UIColor.systemBlue.setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 56).fill()
            let cfg = UIImage.SymbolConfiguration(pointSize: 112, weight: .semibold)
            if let s = UIImage(systemName: symbol, withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                s.draw(at: CGPoint(x: (256 - s.size.width) / 2, y: (256 - s.size.height) / 2))
            }
        }
        return img.pngData()
    }

    private static func escapeXML(_ t: String) -> String {
        t.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
