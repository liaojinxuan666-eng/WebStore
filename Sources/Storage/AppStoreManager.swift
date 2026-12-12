import Foundation
import SwiftUI

@MainActor
public final class AppStoreManager: ObservableObject {
    @Published public private(set) var apps: [WebAppManifest] = []

    private let fm = FileManager.default
    public let rootDirectory: URL

    public init() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.rootDirectory = docs.appendingPathComponent("WebApps", isDirectory: true)
        try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        loadApps()
    }

    public func appDirectory(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func loadApps() {
        guard let dirs = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) else {
            apps = []
            return
        }
        var loaded: [WebAppManifest] = []
        for dir in dirs {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
               let m = try? JSONDecoder().decode(WebAppManifest.self, from: data) {
                loaded.append(m)
            }
        }
        apps = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    public func loadGuestBundle(for id: UUID) -> GuestImageBundle? {
        let url = appDirectory(for: id).appendingPathComponent("bundle.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GuestImageBundle.self, from: data)
    }

    public func deleteApp(_ manifest: WebAppManifest) {
        try? fm.removeItem(at: appDirectory(for: manifest.id))
        loadApps()
    }

    /// Unpacks a real decrypted .ipa, parses its ARM64 Mach-O + Chained Fixups + ObjC classes,
    /// and prepares it for zero-resign WebKit WASM JIT + Host UIKit execution.
    @discardableResult
    public func installIPA(from ipaURL: URL) throws -> WebAppManifest {
        let appID = UUID()
        let appDir = appDirectory(for: appID)
        let unpackedDir = appDir.appendingPathComponent("unpacked", isDirectory: true)
        try MiniZipExtractor.extract(zipURL: ipaURL, to: unpackedDir)

        let payloadDir = unpackedDir.appendingPathComponent("Payload", isDirectory: true)
        guard let payloadItems = try? fm.contentsOfDirectory(at: payloadDir, includingPropertiesForKeys: nil),
              let dotAppURL = payloadItems.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw NSError(domain: "WebStore.IPA", code: 1, userInfo: [NSLocalizedDescriptionKey: "IPA 中未找到 Payload/*.app 目录"])
        }

        let infoURL = dotAppURL.appendingPathComponent("Info.plist")
        let infoDict = (try? PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil) as? [String: Any]) ?? [:]
        let execName = (infoDict["CFBundleExecutable"] as? String) ?? dotAppURL.deletingPathExtension().lastPathComponent
        let displayName = (infoDict["CFBundleDisplayName"] as? String) ?? (infoDict["CFBundleName"] as? String) ?? execName
        let bundleID = (infoDict["CFBundleIdentifier"] as? String) ?? "com.webstore.guest"
        let version = (infoDict["CFBundleShortVersionString"] as? String) ?? "1.0"

        let execURL = dotAppURL.appendingPathComponent(execName)
        let binaryData = try Data(contentsOf: execURL)
        let (flatImage, bundle) = try MachOParser.parse(binaryData: binaryData)

        try flatImage.write(to: appDir.appendingPathComponent("image.bin"), options: .atomic)
        let bundleData = try JSONEncoder().encode(bundle)
        try bundleData.write(to: appDir.appendingPathComponent("bundle.json"), options: .atomic)

        let manifest = WebAppManifest(
            id: appID,
            name: displayName,
            subtitle: "\(bundleID) · \(bundle.objcClasses.count) ObjC 类",
            bundleID: bundleID,
            version: version,
            mode: .ipa,
            accentHex: "#0A84FF",
            sfSymbol: "cube.transparent.fill"
        )
        let mData = try JSONEncoder().encode(manifest)
        try mData.write(to: appDir.appendingPathComponent("manifest.json"), options: .atomic)

        loadApps()
        return manifest
    }
}
