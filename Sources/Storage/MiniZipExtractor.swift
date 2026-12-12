import Foundation
import Compression

public enum MiniZipExtractor {
    public enum ZipError: LocalizedError {
        case invalidArchive
        case unsupportedCompression(UInt16)
        case decompressionFailed
        case unsafePath(String)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: return "无效的 IPA / ZIP 压缩包"
            case .unsupportedCompression(let m): return "不支持的压缩算法: \(m)"
            case .decompressionFailed: return "解压失败"
            case .unsafePath(let p): return "非法路径: \(p)"
            }
        }
    }

    public static func extract(zipURL: URL, to destinationDir: URL) throws {
        let data = try Data(contentsOf: zipURL)
        try extract(zipData: data, to: destinationDir)
    }

    public static func extract(zipData: Data, to destinationDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        guard let eocdOffset = findEOCD(in: zipData) else { throw ZipError.invalidArchive }

        let totalEntries = Int(readUInt16(zipData, at: eocdOffset + 10))
        let cdOffset = Int(readUInt32(zipData, at: eocdOffset + 16))
        var cursor = cdOffset
        let canonicalDest = destinationDir.standardizedFileURL.path

        for _ in 0..<totalEntries {
            guard cursor + 46 <= zipData.count, readUInt32(zipData, at: cursor) == 0x02014b50 else {
                throw ZipError.invalidArchive
            }
            let compressionMethod = readUInt16(zipData, at: cursor + 10)
            let compressedSize = Int(readUInt32(zipData, at: cursor + 20))
            let uncompressedSize = Int(readUInt32(zipData, at: cursor + 24))
            let nameLen = Int(readUInt16(zipData, at: cursor + 28))
            let extraLen = Int(readUInt16(zipData, at: cursor + 30))
            let commentLen = Int(readUInt16(zipData, at: cursor + 32))
            let localHeaderOffset = Int(readUInt32(zipData, at: cursor + 42))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= zipData.count else { throw ZipError.invalidArchive }
            let entryName = String(data: zipData[nameStart..<nameEnd], encoding: .utf8) ?? ""
            cursor = nameEnd + extraLen + commentLen

            if entryName.isEmpty || entryName.hasPrefix("__MACOSX/") { continue }
            let targetURL = destinationDir.appendingPathComponent(entryName).standardizedFileURL
            guard targetURL.path == canonicalDest || targetURL.path.hasPrefix(canonicalDest + "/") else {
                throw ZipError.unsafePath(entryName)
            }
            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            guard localHeaderOffset + 30 <= zipData.count,
                  readUInt32(zipData, at: localHeaderOffset) == 0x04034b50 else { throw ZipError.invalidArchive }
            let localNameLen = Int(readUInt16(zipData, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(zipData, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadEnd <= zipData.count else { throw ZipError.invalidArchive }

            let slice = zipData[payloadStart..<payloadEnd]
            let output: Data
            switch compressionMethod {
            case 0: output = Data(slice)
            case 8: output = try inflateRaw(Data(slice), expectedSize: uncompressedSize)
            default: throw ZipError.unsupportedCompression(compressionMethod)
            }
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try output.write(to: targetURL, options: .atomic)
        }
    }

    private static func inflateRaw(_ input: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        let cap = max(expectedSize, 64)
        var out = Data(count: cap)
        let decoded = input.withUnsafeBytes { s -> Int in
            guard let sb = s.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return out.withUnsafeMutableBytes { d -> Int in
                guard let db = d.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(db, cap, sb, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded > 0 else { throw ZipError.decompressionFailed }
        out.count = decoded
        return out
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minOff = max(0, data.count - 65557)
        var i = data.count - 22
        while i >= minOff {
            if readUInt32(data, at: i) == 0x06054b50 { return i }
            i -= 1
        }
        return nil
    }

    private static func readUInt16(_ d: Data, at o: Int) -> UInt16 {
        UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
    }

    private static func readUInt32(_ d: Data, at o: Int) -> UInt32 {
        UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }
}
