import Foundation
import SwiftUI

public enum WebAppRuntimeMode: String, Codable, CaseIterable, Identifiable {
    case ipa = "ipa"
    case hybrid = "hybrid"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ipa: return "ARM64 IPA (WASM JIT + 真 UIKit)"
        case .hybrid: return "Web/WASM 本地应用"
        }
    }
}

public struct WebAppManifest: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var subtitle: String
    public var bundleID: String
    public var version: String
    public var mode: WebAppRuntimeMode
    public var accentHex: String
    public var sfSymbol: String
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String = "WebStore App",
        bundleID: String = "com.webstore.guest",
        version: String = "1.0.0",
        mode: WebAppRuntimeMode = .ipa,
        accentHex: String = "#007AFF",
        sfSymbol: String = "app.badge.checkmark.fill",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.bundleID = bundleID
        self.version = version
        self.mode = mode
        self.accentHex = accentHex
        self.sfSymbol = sfSymbol
        self.createdAt = createdAt
    }

    public var accentColor: Color {
        Color(hex: accentHex) ?? .blue
    }
}

public extension Color {
    init?(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        self.init(
            red: Double((value & 0xFF0000) >> 16) / 255.0,
            green: Double((value & 0x00FF00) >> 8) / 255.0,
            blue: Double(value & 0x0000FF) / 255.0
        )
    }
}
