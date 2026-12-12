import Foundation

public struct GuestObjCMethod: Codable {
    public let selector: String
    public let types: String
    public let impOffset: UInt32 // offset inside WASM linear memory
}

public struct GuestObjCClass: Codable {
    public let name: String
    public let superClassName: String
    public let classOffset: UInt32
    public let methods: [GuestObjCMethod]
}

public struct GuestImageBundle: Codable {
    public let imageBaseOffset: UInt32      // Where __TEXT starts inside WASM linear memory (0x0010_0000)
    public let entryOffset: UInt32          // main() offset inside WASM linear memory
    public let textStartOffset: UInt32
    public let textEndOffset: UInt32
    public let stubMap: [String: String]    // hex offset -> symbol name (e.g. "_objc_msgSend")
    public let bindMap: [String: String]    // hex offset -> imported symbol name (e.g. "_OBJC_CLASS_$_UIViewController")
    public let cfStrings: [String: String]  // hex offset of __cfstring -> UTF-8 string content
    public let selRefs: [String: String]    // hex offset of __objc_selrefs slot -> selector name
    public let objcClasses: [GuestObjCClass]
    public let imageSize: Int
}

public enum MachOParser {
    public enum ParseError: LocalizedError {
        case notMachO
        case missingARM64Slice
        case invalidStructure

        public var errorDescription: String? {
            switch self {
            case .notMachO: return "不是有效的 Mach-O 可执行文件"
            case .missingARM64Slice: return "Fat Binary 中未找到 ARM64 架构切片"
            case .invalidStructure: return "Mach-O Load Commands 结构异常"
            }
        }
    }

    public static let linearImageBase: UInt32 = 0x0010_0000

    private struct SectionInfo {
        let segName: String
        let sectName: String
        let addr: UInt64
        let size: UInt64
        let offset: UInt32
        let reserved1: UInt32
        let reserved2: UInt32
    }

    private struct SegmentInfo {
        let name: String
        let vmaddr: UInt64
        let vmsize: UInt64
        let fileoff: UInt64
        let filesize: UInt64
        let sections: [SectionInfo]
    }

    /// Parses a decrypted ARM64 Mach-O executable and produces:
    /// 1) A rebased flat linear memory image (`Data`) ready to copy into WASM SharedArrayBuffer at `linearImageBase`
    /// 2) Full `GuestImageBundle` metadata (stubs, chained fixup binds, ObjC classes/methods, CFStrings, entry point)
    public static func parse(binaryData rawData: Data) throws -> (image: Data, bundle: GuestImageBundle) {
        let data = try extractARM64Slice(from: rawData)
        guard data.count >= 32, readUInt32(data, at: 0) == 0xFEEDFACF else {
            throw ParseError.notMachO
        }

        let ncmds = Int(readUInt32(data, at: 16))
        var cursor = 32

        var segments: [SegmentInfo] = []
        var symoff: UInt32 = 0, nsyms: UInt32 = 0, stroff: UInt32 = 0, strsize: UInt32 = 0
        var indirectsymoff: UInt32 = 0, nindirectsyms: UInt32 = 0
        var entryOff: UInt64 = 0
        var chainedFixupsOff: UInt32 = 0, chainedFixupsSize: UInt32 = 0

        for _ in 0..<ncmds {
            guard cursor + 8 <= data.count else { break }
            let cmd = readUInt32(data, at: cursor)
            let cmdsize = Int(readUInt32(data, at: cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= data.count else { break }

            switch cmd {
            case 0x19: // LC_SEGMENT_64
                let segName = readFixedString(data, at: cursor + 8, length: 16)
                let vmaddr = readUInt64(data, at: cursor + 24)
                let vmsize = readUInt64(data, at: cursor + 32)
                let fileoff = readUInt64(data, at: cursor + 40)
                let filesize = readUInt64(data, at: cursor + 48)
                let nsects = Int(readUInt32(data, at: cursor + 64))
                var sections: [SectionInfo] = []
                var sc = cursor + 72
                for _ in 0..<nsects {
                    guard sc + 80 <= cursor + cmdsize else { break }
                    let sectName = readFixedString(data, at: sc, length: 16)
                    let sSegName = readFixedString(data, at: sc + 16, length: 16)
                    let addr = readUInt64(data, at: sc + 32)
                    let size = readUInt64(data, at: sc + 40)
                    let offset = readUInt32(data, at: sc + 48)
                    let r1 = readUInt32(data, at: sc + 68)
                    let r2 = readUInt32(data, at: sc + 72)
                    sections.append(SectionInfo(segName: sSegName, sectName: sectName, addr: addr, size: size, offset: offset, reserved1: r1, reserved2: r2))
                    sc += 80
                }
                segments.append(SegmentInfo(name: segName, vmaddr: vmaddr, vmsize: vmsize, fileoff: fileoff, filesize: filesize, sections: sections))

            case 0x02: // LC_SYMTAB
                symoff = readUInt32(data, at: cursor + 8)
                nsyms = readUInt32(data, at: cursor + 12)
                stroff = readUInt32(data, at: cursor + 16)
                strsize = readUInt32(data, at: cursor + 20)

            case 0x0B: // LC_DYSYMTAB
                indirectsymoff = readUInt32(data, at: cursor + 56)
                nindirectsyms = readUInt32(data, at: cursor + 60)

            case 0x80000028: // LC_MAIN
                entryOff = readUInt64(data, at: cursor + 8)

            case 0x80000034: // LC_DYLD_CHAINED_FIXUPS
                chainedFixupsOff = readUInt32(data, at: cursor + 8)
                chainedFixupsSize = readUInt32(data, at: cursor + 12)

            default:
                break
            }
            cursor += cmdsize
        }

        guard let textSeg = segments.first(where: { $0.name == "__TEXT" }) else {
            throw ParseError.invalidStructure
        }
        let vmBase = textSeg.vmaddr

        // Calculate total mapped image size (excluding __PAGEZERO and __LINKEDIT)
        let mappedSegs = segments.filter { $0.name != "__PAGEZERO" && $0.name != "__LINKEDIT" }
        var maxEnd: UInt64 = 0
        for seg in mappedSegs {
            if seg.vmaddr >= vmBase {
                maxEnd = max(maxEnd, (seg.vmaddr - vmBase) + seg.vmsize)
            }
        }
        let imageSize = Int(min(maxEnd, 14 * 1024 * 1024))
        var flatImage = Data(count: imageSize)

        for seg in mappedSegs where seg.vmaddr >= vmBase {
            let dstStart = Int(seg.vmaddr - vmBase)
            let copyLen = min(Int(seg.filesize), max(0, imageSize - dstStart))
            let srcStart = Int(seg.fileoff)
            if copyLen > 0 && srcStart + copyLen <= data.count {
                flatImage.replaceSubrange(dstStart..<(dstStart + copyLen), with: data[srcStart..<(srcStart + copyLen)])
            }
        }

        func vaToLinear(_ va: UInt64) -> UInt32 {
            guard va >= vmBase else { return 0 }
            return linearImageBase &+ UInt32(truncatingIfNeeded: va - vmBase)
        }

        func readSymbolName(index: Int) -> String? {
            guard index >= 0 && index < Int(nsyms) else { return nil }
            let nlistPos = Int(symoff) + index * 16
            guard nlistPos + 16 <= data.count else { return nil }
            let strx = Int(readUInt32(data, at: nlistPos))
            let strPos = Int(stroff) + strx
            guard strPos < Int(stroff) + Int(strsize), strPos < data.count else { return nil }
            return readCString(data, at: strPos)
        }

        // 1. Decode LC_DYLD_CHAINED_FIXUPS (rebased internal pointers + bound imports)
        var bindMap: [String: String] = [:]
        if chainedFixupsOff > 0 && Int(chainedFixupsOff) + Int(chainedFixupsSize) <= data.count {
            applyChainedFixups(
                rawMachO: data,
                fixupsOffset: Int(chainedFixupsOff),
                segments: segments,
                vmBase: vmBase,
                flatImage: &flatImage,
                bindMap: &bindMap
            )
        }

        // 2. Parse __TEXT,__stubs via indirect symbol table
        var stubMap: [String: String] = [:]
        var textStartLinear: UInt32 = linearImageBase
        var textEndLinear: UInt32 = linearImageBase

        for seg in mappedSegs {
            for sect in seg.sections {
                if sect.sectName == "__text" {
                    textStartLinear = vaToLinear(sect.addr)
                    textEndLinear = textStartLinear &+ UInt32(sect.size)
                }
                if sect.sectName == "__stubs" {
                    let stride = Int(sect.reserved2 > 0 ? sect.reserved2 : 12)
                    let count = Int(sect.size) / max(1, stride)
                    let baseIndirect = Int(sect.reserved1)
                    for i in 0..<count {
                        let indIdx = baseIndirect + i
                        guard indIdx < Int(nindirectsyms) else { break }
                        let symIdx = Int(readUInt32(data, at: Int(indirectsymoff) + indIdx * 4))
                        if let name = readSymbolName(index: symIdx) {
                            let stubLinear = vaToLinear(sect.addr + UInt64(i * stride))
                            stubMap[String(format: "0x%x", stubLinear)] = name
                        }
                    }
                }
            }
        }

        // 3. Parse __objc_selrefs & __cfstring from rebased flatImage
        var selRefs: [String: String] = [:]
        var cfStrings: [String: String] = [:]
        var objcClasses: [GuestObjCClass] = []

        func readFlatCString(linearAddr: UInt32) -> String {
            guard linearAddr >= linearImageBase else { return "" }
            let off = Int(linearAddr - linearImageBase)
            guard off >= 0 && off < flatImage.count else { return "" }
            return readCString(flatImage, at: off)
        }

        func readFlatUInt64(linearAddr: UInt32) -> UInt64 {
            guard linearAddr >= linearImageBase else { return 0 }
            let off = Int(linearAddr - linearImageBase)
            guard off >= 0 && off + 8 <= flatImage.count else { return 0 }
            return readUInt64(flatImage, at: off)
        }

        func readFlatInt32(linearAddr: UInt32) -> Int32 {
            guard linearAddr >= linearImageBase else { return 0 }
            let off = Int(linearAddr - linearImageBase)
            guard off >= 0 && off + 4 <= flatImage.count else { return 0 }
            return Int32(bitPattern: readUInt32(flatImage, at: off))
        }

        for seg in mappedSegs {
            for sect in seg.sections {
                if sect.sectName == "__objc_selrefs" {
                    let count = Int(sect.size) / 8
                    for i in 0..<count {
                        let slotLinear = vaToLinear(sect.addr + UInt64(i * 8))
                        let ptr = UInt32(truncatingIfNeeded: readFlatUInt64(linearAddr: slotLinear))
                        let selName = readFlatCString(linearAddr: ptr)
                        if !selName.isEmpty {
                            selRefs[String(format: "0x%x", slotLinear)] = selName
                        }
                    }
                } else if sect.sectName == "__cfstring" {
                    // struct __NSConstantString { isa(8), flags(8), strPtr(8), length(8) } = 32 bytes
                    let count = Int(sect.size) / 32
                    for i in 0..<count {
                        let objLinear = vaToLinear(sect.addr + UInt64(i * 32))
                        let strPtr = UInt32(truncatingIfNeeded: readFlatUInt64(linearAddr: objLinear &+ 16))
                        let content = readFlatCString(linearAddr: strPtr)
                        cfStrings[String(format: "0x%x", objLinear)] = content
                    }
                } else if sect.sectName == "__objc_classlist" {
                    let count = Int(sect.size) / 8
                    for i in 0..<count {
                        let slotLinear = vaToLinear(sect.addr + UInt64(i * 8))
                        let clsLinear = UInt32(truncatingIfNeeded: readFlatUInt64(linearAddr: slotLinear))
                        if let parsedCls = parseObjCClass(
                            clsLinear: clsLinear,
                            bindMap: bindMap,
                            readUInt64: readFlatUInt64,
                            readInt32: readFlatInt32,
                            readCString: readFlatCString
                        ) {
                            objcClasses.append(parsedCls)
                        }
                    }
                }
            }
        }

        let entryLinear = entryOff > 0 ? (linearImageBase &+ UInt32(truncatingIfNeeded: entryOff)) : textStartLinear

        let bundle = GuestImageBundle(
            imageBaseOffset: linearImageBase,
            entryOffset: entryLinear,
            textStartOffset: textStartLinear,
            textEndOffset: textEndLinear,
            stubMap: stubMap,
            bindMap: bindMap,
            cfStrings: cfStrings,
            selRefs: selRefs,
            objcClasses: objcClasses,
            imageSize: flatImage.count
        )
        return (flatImage, bundle)
    }

    // MARK: - ObjC Class & Method List Parser (Classic + Modern Relative Method Lists)

    private static func parseObjCClass(
        clsLinear: UInt32,
        bindMap: [String: String],
        readUInt64: (UInt32) -> UInt64,
        readInt32: (UInt32) -> Int32,
        readCString: (UInt32) -> String
    ) -> GuestObjCClass? {
        guard clsLinear >= linearImageBase else { return nil }
        // struct objc_class { isa(0), superclass(8), cache(16,24), bits(32) }
        let superSlotKey = String(format: "0x%x", clsLinear &+ 8)
        var superName = "NSObject"
        if let sym = bindMap[superSlotKey], sym.hasPrefix("_OBJC_CLASS_$_") {
            superName = String(sym.dropFirst("_OBJC_CLASS_$_".count))
        }

        let bits = readUInt64(clsLinear &+ 32)
        let roLinear = UInt32(truncatingIfNeeded: bits & 0x0000_7fff_ffff_fff8)
        guard roLinear >= linearImageBase else { return nil }

        // struct class_ro_t { flags(0), instanceStart(4), instanceSize(8), reserved(12), ivarLayout(16), name(24), baseMethods(32) }
        let namePtr = UInt32(truncatingIfNeeded: readUInt64(roLinear &+ 24))
        let className = readCString(namePtr)
        guard !className.isEmpty else { return nil }

        let methodsPtr = UInt32(truncatingIfNeeded: readUInt64(roLinear &+ 32))
        var methods: [GuestObjCMethod] = []

        if methodsPtr >= linearImageBase {
            let entsizeAndFlags = UInt32(bitPattern: readInt32(methodsPtr))
            let count = Int(UInt32(bitPattern: readInt32(methodsPtr &+ 4)))
            let isRelative = (entsizeAndFlags & 0x8000_0000) != 0
            let entSize = UInt32(entsizeAndFlags & 0x0000_FFFF)

            if count > 0 && count < 512 {
                for m in 0..<count {
                    let entryAddr = methodsPtr &+ 8 &+ UInt32(m) &* entSize
                    if isRelative {
                        // Relative method_t: int32 nameOffset, int32 typesOffset, int32 impOffset
                        let nameOff = readInt32(entryAddr)
                        let typesOff = readInt32(entryAddr &+ 4)
                        let impOff = readInt32(entryAddr &+ 8)

                        let nameFieldAddr = UInt32(bitPattern: Int32(bitPattern: entryAddr) &+ nameOff)
                        let selPtr = UInt32(truncatingIfNeeded: readUInt64(nameFieldAddr))
                        var selName = readCString(selPtr)
                        if selName.isEmpty { selName = readCString(nameFieldAddr) }

                        let typesAddr = UInt32(bitPattern: Int32(bitPattern: entryAddr &+ 4) &+ typesOff)
                        let typesStr = readCString(typesAddr)
                        let impAddr = UInt32(bitPattern: Int32(bitPattern: entryAddr &+ 8) &+ impOff)

                        if !selName.isEmpty {
                            methods.append(GuestObjCMethod(selector: selName, types: typesStr, impOffset: impAddr))
                        }
                    } else {
                        // Classic 24-byte method_t: name(8), types(8), imp(8)
                        let selPtr = UInt32(truncatingIfNeeded: readUInt64(entryAddr))
                        let typesPtr = UInt32(truncatingIfNeeded: readUInt64(entryAddr &+ 8))
                        let impPtr = UInt32(truncatingIfNeeded: readUInt64(entryAddr &+ 16))
                        let selName = readCString(selPtr)
                        let typesStr = readCString(typesPtr)
                        if !selName.isEmpty {
                            methods.append(GuestObjCMethod(selector: selName, types: typesStr, impOffset: impPtr))
                        }
                    }
                }
            }
        }

        return GuestObjCClass(name: className, superClassName: superName, classOffset: clsLinear, methods: methods)
    }

    // MARK: - LC_DYLD_CHAINED_FIXUPS Decoder

    private static func applyChainedFixups(
        rawMachO: Data,
        fixupsOffset: Int,
        segments: [SegmentInfo],
        vmBase: UInt64,
        flatImage: inout Data,
        bindMap: inout [String: String]
    ) {
        guard fixupsOffset + 28 <= rawMachO.count else { return }
        let startsOffset = Int(readUInt32(rawMachO, at: fixupsOffset + 4))
        let importsOffset = Int(readUInt32(rawMachO, at: fixupsOffset + 8))
        let symbolsOffset = Int(readUInt32(rawMachO, at: fixupsOffset + 12))
        let importsCount = Int(readUInt32(rawMachO, at: fixupsOffset + 16))
        let importsFormat = readUInt32(rawMachO, at: fixupsOffset + 20)

        // Decode imports table (DYLD_CHAINED_IMPORT = 1)
        var importNames: [String] = []
        if importsFormat == 1 {
            for i in 0..<importsCount {
                let pos = fixupsOffset + importsOffset + i * 4
                guard pos + 4 <= rawMachO.count else { break }
                let raw = readUInt32(rawMachO, at: pos)
                let nameOffset = Int((raw >> 9) & 0x7FFFFF)
                let symPos = fixupsOffset + symbolsOffset + nameOffset
                importNames.append(readCString(rawMachO, at: symPos))
            }
        }

        let startsBase = fixupsOffset + startsOffset
        guard startsBase + 4 <= rawMachO.count else { return }
        let segCount = Int(readUInt32(rawMachO, at: startsBase))

        for segIdx in 0..<segCount {
            let segInfoOff = Int(readUInt32(rawMachO, at: startsBase + 4 + segIdx * 4))
            if segInfoOff == 0 { continue }
            let segInfoPos = startsBase + segInfoOff
            guard segInfoPos + 24 <= rawMachO.count else { continue }

            let pageSize = Int(readUInt16(rawMachO, at: segInfoPos + 4))
            let pointerFormat = readUInt16(rawMachO, at: segInfoPos + 6)
            let segmentOffset = readUInt64(rawMachO, at: segInfoPos + 8)
            let pageCount = Int(readUInt16(rawMachO, at: segInfoPos + 20))

            for pageIdx in 0..<pageCount {
                let pageStart = readUInt16(rawMachO, at: segInfoPos + 22 + pageIdx * 2)
                if pageStart == 0xFFFF { continue } // DYLD_CHAINED_PTR_START_NONE

                var cursor = Int(segmentOffset) + pageIdx * pageSize + Int(pageStart)
                while cursor >= 0 && cursor + 8 <= flatImage.count {
                    let rawPtr = readUInt64(flatImage, at: cursor)
                    let linearAddr = linearImageBase &+ UInt32(cursor)

                    // DYLD_CHAINED_PTR_64 (2) or DYLD_CHAINED_PTR_64_OFFSET (6)
                    let isBind: Bool
                    let nextStride: Int
                    if pointerFormat == 2 || pointerFormat == 6 {
                        isBind = ((rawPtr >> 63) & 1) == 1
                        nextStride = Int((rawPtr >> 51) & 0xFFF) * 4
                        if isBind {
                            let ordinal = Int(rawPtr & 0x00FF_FFFF)
                            let tag: UInt64 = 0x7E00_0000 | UInt64(ordinal)
                            if ordinal < importNames.count {
                                bindMap[String(format: "0x%x", linearAddr)] = importNames[ordinal]
                                bindMap[String(format: "0x%x", tag)] = importNames[ordinal]
                            }
                            writeUInt64(&flatImage, at: cursor, value: tag)
                        } else {
                            let target = rawPtr & 0x000F_FFFF_FFFF
                            let rebased: UInt64
                            if pointerFormat == 6 {
                                rebased = UInt64(linearImageBase) + target
                            } else {
                                rebased = target >= vmBase ? (UInt64(linearImageBase) + (target - vmBase)) : (UInt64(linearImageBase) + target)
                            }
                            writeUInt64(&flatImage, at: cursor, value: rebased)
                        }
                    } else {
                        // DYLD_CHAINED_PTR_ARM64E (1 / 7 / 9 / 11)
                        isBind = ((rawPtr >> 62) & 1) == 1
                        nextStride = Int((rawPtr >> 51) & 0x7FF) * 8
                        if isBind {
                            let ordinal = Int(rawPtr & 0xFFFF)
                            let tag: UInt64 = 0x7E00_0000 | UInt64(ordinal)
                            if ordinal < importNames.count {
                                bindMap[String(format: "0x%x", linearAddr)] = importNames[ordinal]
                                bindMap[String(format: "0x%x", tag)] = importNames[ordinal]
                            }
                            writeUInt64(&flatImage, at: cursor, value: tag)
                        } else {
                            let target = rawPtr & 0x0000_07FF_FFFF_FFFF
                            let rebased = target >= vmBase ? (UInt64(linearImageBase) + (target - vmBase)) : (UInt64(linearImageBase) + target)
                            writeUInt64(&flatImage, at: cursor, value: rebased)
                        }
                    }

                    if nextStride == 0 { break }
                    cursor += nextStride
                }
            }
        }
    }

    // MARK: - Fat Binary Slice Extractor & Binary Helpers

    private static func extractARM64Slice(from data: Data) throws -> Data {
        guard data.count >= 8 else { throw ParseError.notMachO }
        let magic = readUInt32(data, at: 0)
        if magic == 0xFEEDFACF { return data }
        guard magic == 0xBEBAFECA || magic == 0xCAFEBABE else { throw ParseError.notMachO }

        let nfat = Int(readUInt32BE(data, at: 4))
        for i in 0..<nfat {
            let pos = 8 + i * 20
            guard pos + 20 <= data.count else { break }
            let cpuType = readUInt32BE(data, at: pos)
            let offset = Int(readUInt32BE(data, at: pos + 8))
            let size = Int(readUInt32BE(data, at: pos + 12))
            if cpuType == 0x0100000C, offset + size <= data.count {
                return Data(data[offset..<(offset + size)])
            }
        }
        throw ParseError.missingARM64Slice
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

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func readUInt64(_ data: Data, at offset: Int) -> UInt64 {
        UInt64(readUInt32(data, at: offset)) | (UInt64(readUInt32(data, at: offset + 4)) << 32)
    }

    private static func writeUInt64(_ data: inout Data, at offset: Int, value: UInt64) {
        for i in 0..<8 {
            data[offset + i] = UInt8((value >> (i * 8)) & 0xFF)
        }
    }

    private static func readFixedString(_ data: Data, at offset: Int, length: Int) -> String {
        guard offset + length <= data.count else { return "" }
        let slice = data[offset..<(offset + length)]
        let trimmed = slice.prefix { $0 != 0 }
        return String(data: trimmed, encoding: .utf8) ?? ""
    }

    private static func readCString(_ data: Data, at offset: Int) -> String {
        guard offset >= 0 && offset < data.count else { return "" }
        var end = offset
        let limit = min(data.count, offset + 256)
        while end < limit && data[end] != 0 { end += 1 }
        return String(data: data[offset..<end], encoding: .utf8) ?? ""
    }
}
