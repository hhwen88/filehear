import Compression
import Foundation

// MARK: - 最小 ZIP 读取器

/// 只读 ZIP 解析器（EPUB / DOCX 都只是 ZIP 容器）。
///
/// 刻意不引入 ZIPFoundation 等第三方依赖：
/// 1) 保持「零第三方二进制」，隐私与离线声明更容易被审计；
/// 2) 只需要「按名读取 + deflate 解压」两个能力，系统 Compression 框架足够；
/// 3) 减少 SPM 解析在国内 CI 上拉包失败的风险。
struct ZipEntry {
    let name: String
    let method: Int
    let compressedSize: Int
    let uncompressedSize: Int
    let localHeaderOffset: Int
}

struct ZipArchive {
    private let bytes: [UInt8]
    private(set) var entries: [String: ZipEntry]

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    init(data: Data) throws {
        let raw = [UInt8](data)
        self.bytes = raw
        self.entries = [:]

        guard raw.count > 22 else {
            throw ParseError.corruptedArchive("zip header missing")
        }
        let eocd = try ZipArchive.findEndOfCentralDirectory(raw)
        let declaredCount = Int(ZipArchive.u16(raw, eocd + 10))
        let cdOffset = Int(ZipArchive.u32(raw, eocd + 16))
        guard cdOffset > 0, cdOffset < raw.count else {
            throw ParseError.corruptedArchive("central directory offset invalid")
        }
        if cdOffset == 0xFFFF_FFFF || declaredCount == 0xFFFF {
            throw ParseError.zipUnsupported("ZIP64")
        }

        var cursor = cdOffset
        var parsed: [String: ZipEntry] = [:]
        var remaining = declaredCount
        while remaining > 0 {
            guard cursor + 46 <= raw.count else { break }
            guard ZipArchive.u32(raw, cursor) == 0x0201_4B50 else { break }

            let method = Int(ZipArchive.u16(raw, cursor + 10))
            let compressedSize = Int(ZipArchive.u32(raw, cursor + 20))
            let uncompressedSize = Int(ZipArchive.u32(raw, cursor + 24))
            let nameLength = Int(ZipArchive.u16(raw, cursor + 28))
            let extraLength = Int(ZipArchive.u16(raw, cursor + 30))
            let commentLength = Int(ZipArchive.u16(raw, cursor + 32))
            let localOffset = Int(ZipArchive.u32(raw, cursor + 42))

            let nameStart = cursor + 46
            guard nameStart + nameLength <= raw.count else { break }
            let nameBytes = Array(raw[nameStart..<(nameStart + nameLength)])
            let name = String(decoding: nameBytes, as: UTF8.self)

            if !name.hasSuffix("/") {
                parsed[name] = ZipEntry(
                    name: name,
                    method: method,
                    compressedSize: compressedSize,
                    uncompressedSize: uncompressedSize,
                    localHeaderOffset: localOffset
                )
            }
            cursor = nameStart + nameLength + extraLength + commentLength
            remaining -= 1
        }

        guard !parsed.isEmpty else {
            throw ParseError.corruptedArchive("no entries")
        }
        self.entries = parsed
    }

    // MARK: 读取

    var fileNames: [String] { Array(entries.keys).sorted() }

    func contains(_ name: String) -> Bool {
        entries[name] != nil
    }

    /// 忽略大小写与首尾斜杠地查找条目（EPUB 里 href 大小写不一致很常见）。
    func entry(forPath path: String) -> ZipEntry? {
        let normalized = ZipArchive.normalize(path)
        if let exact = entries[normalized] { return exact }
        let lowered = normalized.lowercased()
        for (key, value) in entries where key.lowercased() == lowered {
            return value
        }
        return nil
    }

    func read(_ name: String) throws -> Data? {
        guard let entry = entry(forPath: name) else { return nil }
        let start = entry.localHeaderOffset
        guard start + 30 <= bytes.count, ZipArchive.u32(bytes, start) == 0x0403_4B50 else {
            throw ParseError.corruptedArchive(entry.name)
        }
        let nameLength = Int(ZipArchive.u16(bytes, start + 26))
        let extraLength = Int(ZipArchive.u16(bytes, start + 28))
        let dataStart = start + 30 + nameLength + extraLength
        let dataEnd = dataStart + entry.compressedSize
        guard dataEnd <= bytes.count, dataStart <= dataEnd else {
            throw ParseError.corruptedArchive(entry.name)
        }

        let payload = Data(bytes[dataStart..<dataEnd])
        switch entry.method {
        case 0:
            return payload
        case 8:
            return try ZipArchive.inflate(payload, expectedSize: entry.uncompressedSize)
        default:
            throw ParseError.zipUnsupported("compression method \(entry.method)")
        }
    }

    func readText(_ name: String) throws -> String? {
        guard let data = try read(name) else { return nil }
        return TextDecoding.decode(data)
    }

    // MARK: 内部

    private static func normalize(_ path: String) -> String {
        var value = path
        while value.hasPrefix("/") { value.removeFirst() }
        return value
    }

    private static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        guard expectedSize > 0 else { return Data() }
        var output = [UInt8](repeating: 0, count: expectedSize)
        let written = data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
            guard let sourcePointer = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            // Array.withUnsafeMutableBufferPointer 的闭包参数是 inout UnsafeMutableBufferPointer<Element>，
            // 写显式非 inout 类型会报 "cannot convert value of type ... to expected argument type (inout ...)"。
            // 交给类型推断即可。
            return output.withUnsafeMutableBufferPointer { destination in
                guard let destinationPointer = destination.baseAddress else { return 0 }
                return compression_decode_buffer(
                    destinationPointer,
                    expectedSize,
                    sourcePointer,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard written > 0 else {
            throw ParseError.corruptedArchive("deflate stream invalid")
        }
        return Data(output[0..<written])
    }

    /// 从尾部向前找 EOCD 签名（0x06054b50），最长 64 KB 注释。
    private static func findEndOfCentralDirectory(_ raw: [UInt8]) throws -> Int {
        let signature: UInt32 = 0x0605_4B50
        let minimumIndex = max(0, raw.count - 22 - 65_535)
        var index = raw.count - 22
        while index >= minimumIndex {
            if u32(raw, index) == signature {
                return index
            }
            index -= 1
        }
        throw ParseError.corruptedArchive("EOCD not found")
    }

    private static func u16(_ buffer: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 1 < buffer.count else { return 0 }
        return UInt16(buffer[offset]) | (UInt16(buffer[offset + 1]) << 8)
    }

    private static func u32(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 3 < buffer.count else { return 0 }
        return UInt32(buffer[offset])
            | (UInt32(buffer[offset + 1]) << 8)
            | (UInt32(buffer[offset + 2]) << 16)
            | (UInt32(buffer[offset + 3]) << 24)
    }
}