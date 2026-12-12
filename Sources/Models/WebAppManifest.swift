import Foundation
import SwiftUI

public enum WebAppRuntimeMode: String, Codable, CaseIterable, Identifiable {
    case hybrid = "hybrid"
    case native = "native"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hybrid: return "Hybrid (Web + 原生)"
        case .native: return "Pure Native (JS驱动SwiftUI)"
        }
    }
}

public struct WebAppManifest: Codable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var subtitle: String
    public var version: String
    public var entry: String
    public var mode: WebAppRuntimeMode
    public var accentHex: String
    public var sfSymbol: String
    public var remoteURL: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        subtitle: String = "Local WebStore App",
        version: String = "1.0.0",
        entry: String = "index.html",
        mode: WebAppRuntimeMode = .hybrid,
        accentHex: String = "#007AFF",
        sfSymbol: String = "app.fill",
        remoteURL: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.version = version
        self.entry = entry
        self.mode = mode
        self.accentHex = accentHex
        self.sfSymbol = sfSymbol
        self.remoteURL = remoteURL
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
        let r = Double((value & 0xFF0000) >> 16) / 255.0
        let g = Double((value & 0x00FF00) >> 8) / 255.0
        let b = Double(value & 0x0000FF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
