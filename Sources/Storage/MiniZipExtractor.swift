import Foundation
import Compression

/// Zero-dependency ZIP extractor using Apple's built-in Compression framework.
/// Supports Method 0 (Stored) and Method 8 (Raw Deflate) and guards against Zip Slip.
public enum MiniZipExtractor {
    public enum ZipError: LocalizedError {
        case invalidArchive
        case unsupportedCompression(UInt16)
        case decompressionFailed
        case unsafePath(String)

        public var errorDescription: String? {
            switch self {
            case .invalidArchive: return "无效的 ZIP 压缩包格式"
            case .unsupportedCompression(let m): return "不支持的 ZIP 压缩算法: \(m)"
            case .decompressionFailed: return "ZIP 条目解压失败"
            case .unsafePath(let p): return "检测到不安全的解压路径: \(p)"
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

        // Locate End of Central Directory (EOCD) signature: 0x06054b50
        guard let eocdOffset = findEOCD(in: zipData) else {
            throw ZipError.invalidArchive
        }

        let totalEntries = Int(readUInt16(zipData, at: eocdOffset + 10))
        let cdOffset = Int(readUInt32(zipData, at: eocdOffset + 16))
        var cursor = cdOffset

        let canonicalDest = destinationDir.standardizedFileURL.path

        for _ in 0..<totalEntries {
            guard cursor + 46 <= zipData.count,
                  readUInt32(zipData, at: cursor) == 0x02014b50 else {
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

            let entryName = String(data: zipData[nameStart..<nameEnd], encoding: .utf8)
                ?? String(data: zipData[nameStart..<nameEnd], encoding: .isoLatin1)
                ?? ""

            cursor = nameEnd + extraLen + commentLen

            // Skip macOS metadata folders
            if entryName.isEmpty || entryName.hasPrefix("__MACOSX/") || entryName.hasSuffix(".DS_Store") {
                continue
            }

            let targetURL = destinationDir.appendingPathComponent(entryName).standardizedFileURL
            guard targetURL.path == canonicalDest || targetURL.path.hasPrefix(canonicalDest + "/") else {
                throw ZipError.unsafePath(entryName)
            }

            if entryName.hasSuffix("/") {
                try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
                continue
            }

            // Read Local File Header to locate payload start
            guard localHeaderOffset + 30 <= zipData.count,
                  readUInt32(zipData, at: localHeaderOffset) == 0x04034b50 else {
                throw ZipError.invalidArchive
            }

            let localNameLen = Int(readUInt16(zipData, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16(zipData, at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compressedSize
            guard payloadEnd <= zipData.count else { throw ZipError.invalidArchive }

            let compressedSlice = zipData[payloadStart..<payloadEnd]
            let outputData: Data

            switch compressionMethod {
            case 0:
                outputData = Data(compressedSlice)
            case 8:
                outputData = try inflateRaw(Data(compressedSlice), expectedSize: uncompressedSize)
            default:
                throw ZipError.unsupportedCompression(compressionMethod)
            }

            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try outputData.write(to: targetURL, options: .atomic)
        }
    }

    private static func inflateRaw(_ input: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        let capacity = max(expectedSize, 64)
        var output = Data(count: capacity)

        let decodedCount = input.withUnsafeBytes { srcPtr -> Int in
            guard let srcBase = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return output.withUnsafeMutableBytes { dstPtr -> Int in
                guard let dstBase = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    capacity,
                    srcBase,
                    input.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }

        guard decodedCount > 0 else { throw ZipError.decompressionFailed }
        output.count = decodedCount
        return output
    }

    private static func findEOCD(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minOffset = max(0, data.count - 65557)
        var i = data.count - 22
        while i >= minOffset {
            if readUInt32(data, at: i) == 0x06054b50 {
                return i
            }
            i -= 1
        }
        return nil
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
