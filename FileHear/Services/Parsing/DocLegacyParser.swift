import Foundation

// MARK: - Word 97–2003（.doc）文本提取

/// `.doc` 不是 `.docx` 的旧名字，而是完全不同的二进制格式：
/// OLE 复合文档（CFB）里放一条 `WordDocument` 流，正文真正的文字由「分片表」（piece table）描述，
/// 分片可能压缩成 8 位 ANSI，也可能是 UTF-16LE，还会穿插域代码、表格标记、脚注引用。
///
/// 这里只做一件事：把能读的文字按原顺序取出来，交给 `TextPipeline` 切句。
/// 不解析样式、不还原版式，也不联网。遇到加密文档直接报错，不猜。
enum DocLegacyParser {

    static func parse(url: URL, fallbackTitle: String) throws -> ParsedDocument {
        let container = try CompoundFile(url: url)

        guard let wordStream = try container.stream(named: "WordDocument") else {
            throw ParseError.corruptedArchive("WordDocument")
        }
        guard wordStream.count >= 0x0200, readUInt16(wordStream, 0) == 0xA5EC else {
            throw ParseError.corruptedArchive("doc header")
        }

        let flags = readUInt16(wordStream, 0x000A)
        if flags & 0x0100 != 0 {
            // fEncrypted：正文是加密的，离线也没有密钥可解。
            throw ParseError.corruptedArchive("doc encrypted")
        }
        let tableName = (flags & 0x0200) != 0 ? "1Table" : "0Table"
        guard let tableStream = try container.stream(named: tableName) else {
            throw ParseError.corruptedArchive(tableName)
        }

        // FIB：csw → rgw97 → cslw → rglw97 → cbRgFcLcb → rgFcLcb
        let csw = Int(readUInt16(wordStream, 32))
        var cursor = 34 + csw * 2
        guard cursor + 2 <= wordStream.count else { throw ParseError.corruptedArchive("doc fib") }
        let cslw = Int(readUInt16(wordStream, cursor))
        cursor += 2 + cslw * 4
        guard cursor + 2 <= wordStream.count else { throw ParseError.corruptedArchive("doc fib") }
        let cbRgFcLcb = Int(readUInt16(wordStream, cursor))
        cursor += 2
        // fcClx / lcbClx 是 FibRgFcLcb97 里的第 34 对（0 基索引 33）。
        guard cbRgFcLcb > 33 else { throw ParseError.corruptedArchive("doc fib") }
        let clxPair = cursor + 33 * 8
        guard clxPair + 8 <= wordStream.count else { throw ParseError.corruptedArchive("doc fcClx") }

        let fcClx = Int(readUInt32(wordStream, clxPair))
        let lcbClx = Int(readUInt32(wordStream, clxPair + 4))
        guard lcbClx > 0, fcClx >= 0, fcClx + lcbClx <= tableStream.count else {
            throw ParseError.corruptedArchive("doc clx")
        }

        let clx = Array(tableStream[fcClx..<(fcClx + lcbClx)])
        let pieces = try readPieces(clx: clx, wordStream: wordStream, tableStream: tableStream)
        let cleaned = clean(pieces)
        guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ParseError.emptyText
        }

        return ParsedDocument(
            title: fallbackTitle,
            author: nil,
            blocks: [ParsedBlock(title: nil, text: cleaned, pageIndex: nil)],
            warnings: []
        )
    }

    // MARK: Clx / PlcPcd

    /// Clx = 若干个 Prc（0x01 开头）+ 一个 Pcdt（0x02 开头）。
    private static func readPieces(clx: [UInt8], wordStream: [UInt8], tableStream: [UInt8]) throws -> String {
        var index = 0
        while index < clx.count, clx[index] == 0x01 {
            guard index + 3 <= clx.count else { throw ParseError.corruptedArchive("doc clx") }
            let cb = Int(readUInt16(clx, index + 1))
            index += 3 + cb
        }
        guard index + 5 <= clx.count, clx[index] == 0x02 else {
            throw ParseError.corruptedArchive("doc pcdt")
        }
        let lcb = Int(readUInt32(clx, index + 1))
        let plcStart = index + 5
        guard lcb >= 4, plcStart + lcb <= clx.count else {
            throw ParseError.corruptedArchive("doc plc")
        }

        let count = (lcb - 4) / 12
        guard count > 0 else { throw ParseError.emptyText }

        var characterPositions = [Int]()
        characterPositions.reserveCapacity(count + 1)
        for offset in 0...count {
            characterPositions.append(Int(readUInt32(clx, plcStart + offset * 4)))
        }

        let pcdStart = plcStart + (count + 1) * 4
        var output = ""
        output.reserveCapacity(max(1024, characterPositions[count]))

        for piece in 0..<count {
            let start = characterPositions[piece]
            let length = characterPositions[piece + 1] - start
            guard length > 0 else { continue }

            let pcd = pcdStart + piece * 8
            guard pcd + 8 <= clx.count else { break }
            let rawFC = readUInt32(clx, pcd + 2)
            let compressed = (rawFC & 0x4000_0000) != 0
            var fc = Int(rawFC & 0x3FFF_FFFF)

            if compressed {
                // 8 位分片：fc 存的是「字节偏移 × 2」。
                fc /= 2
                guard fc >= 0, fc + length <= wordStream.count else { continue }
                let bytes = Data(wordStream[fc..<(fc + length)])
                if let text = TextDecoding.decode(bytes) {
                    output += text
                }
            } else {
                // UTF-16LE 分片：中文、日文、韩文正文通常走这一支。
                guard fc >= 0, fc + length * 2 <= wordStream.count else { continue }
                let bytes = Data(wordStream[fc..<(fc + length * 2)])
                if let text = String(data: bytes, encoding: .utf16LittleEndian) {
                    output += text
                }
            }
        }
        _ = tableStream
        return output
    }

    // MARK: 清理

    /// 去掉域代码指令、单元格/分页控制符，把 Word 的段落标记还原成换行。
    private static func clean(_ raw: String) -> String {
        var output = String()
        output.reserveCapacity(raw.count)
        var fieldDepth = 0
        var inInstruction = false

        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x13: // 域开始：后面的指令要丢掉
                inInstruction = true
                fieldDepth += 1
            case 0x14: // 域分隔：后面是域结果，保留
                if fieldDepth > 0 { inInstruction = false }
            case 0x15: // 域结束
                if fieldDepth > 0 { fieldDepth -= 1 }
                inInstruction = false
            case 0x07: // 单元格 / 行结束
                output.append("，")
            case 0x0B, 0x0C, 0x0D: // 手动换行 / 分页 / 段落
                output.append("\n")
            case 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x08, 0x1E, 0x1F:
                continue
            default:
                if !inInstruction { output.unicodeScalars.append(scalar) }
            }
        }

        // 收拾空白：行内多余空格压成一个，连续三个以上换行压成两个。
        var lines = output.components(separatedBy: "\n").map { line -> String in
            line.replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        var collapsed: [String] = []
        var previousBlank = false
        for line in lines {
            if line.isEmpty {
                if previousBlank { continue }
                previousBlank = true
            } else {
                previousBlank = false
            }
            collapsed.append(line)
        }
        lines = collapsed
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 小工具

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - 复合文档（CFB / OLE2）

/// 只读的 CFB 读取器：够用来拿 `WordDocument`、`1Table`、`0Table` 三条流。
private struct CompoundFile {

    private struct Entry {
        var name: String
        var type: UInt8
        var startSector: Int
        var size: Int
    }

    private static let endOfChain = 0xFFFF_FFFE
    private static let freeSector = 0xFFFF_FFFF

    private let bytes: [UInt8]
    private let sectorSize: Int
    private let miniSectorSize: Int
    private let miniCutoff: Int
    private let fat: [Int]
    private let miniFAT: [Int]
    private let directory: [Entry]
    private let miniStream: [UInt8]

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let bytes = [UInt8](data)
        guard bytes.count >= 512,
              bytes[0] == 0xD0, bytes[1] == 0xCF, bytes[2] == 0x11, bytes[3] == 0xE0 else {
            throw ParseError.corruptedArchive("ole header")
        }
        self.bytes = bytes

        let sectorShift = Int(DocLegacyParser.readUInt16(bytes, 30, default: 9))
        let miniShift = Int(DocLegacyParser.readUInt16(bytes, 32, default: 6))
        sectorSize = 1 << max(7, min(16, sectorShift))
        miniSectorSize = 1 << max(4, min(12, miniShift))
        miniCutoff = Int(DocLegacyParser.readUInt32(bytes, 56, default: 4096))

        let fatCount = Int(DocLegacyParser.readUInt32(bytes, 44, default: 0))
        let directoryStart = Int(DocLegacyParser.readUInt32(bytes, 48, default: 0))
        let miniFATStart = Int(DocLegacyParser.readUInt32(bytes, 60, default: 0))
        let miniFATCount = Int(DocLegacyParser.readUInt32(bytes, 64, default: 0))
        let difatStart = Int(DocLegacyParser.readUInt32(bytes, 68, default: 0))
        let difatCount = Int(DocLegacyParser.readUInt32(bytes, 72, default: 0))

        // DIFAT：头部 109 项 + 后续 DIFAT 扇区链。
        var fatSectorIDs: [Int] = []
        for index in 0..<109 {
            let value = Int(DocLegacyParser.readUInt32(bytes, 76 + index * 4, default: UInt32(CompoundFile.freeSector)))
            if value >= 0, value < 0xFFFF_FFFA { fatSectorIDs.append(value) }
        }
        var difatSector = difatStart
        var difatGuard = 0
        while difatSector < 0xFFFF_FFFA, difatGuard < difatCount + 8 {
            let base = CompoundFile.offset(of: difatSector, sectorSize: sectorSize)
            guard base + sectorSize <= bytes.count else { break }
            let perSector = sectorSize / 4 - 1
            for index in 0..<perSector {
                let value = Int(DocLegacyParser.readUInt32(bytes, base + index * 4, default: UInt32(CompoundFile.freeSector)))
                if value >= 0, value < 0xFFFF_FFFA { fatSectorIDs.append(value) }
            }
            difatSector = Int(DocLegacyParser.readUInt32(bytes, base + sectorSize - 4,
                                                         default: UInt32(CompoundFile.endOfChain)))
            difatGuard += 1
        }
        if fatSectorIDs.count > max(fatCount, 1) * 4 {
            fatSectorIDs = Array(fatSectorIDs.prefix(max(fatCount, 1) * 4))
        }

        var fatTable: [Int] = []
        fatTable.reserveCapacity(fatSectorIDs.count * sectorSize / 4)
        for id in fatSectorIDs {
            let base = CompoundFile.offset(of: id, sectorSize: sectorSize)
            guard base + sectorSize <= bytes.count else { continue }
            for index in 0..<(sectorSize / 4) {
                fatTable.append(Int(DocLegacyParser.readUInt32(bytes, base + index * 4,
                                                               default: UInt32(CompoundFile.freeSector))))
            }
        }
        fat = fatTable

        // miniFAT 链
        var miniTable: [Int] = []
        var miniSector = miniFATStart
        var miniGuard = 0
        while miniSector < 0xFFFF_FFFA, miniGuard < miniFATCount + 8 {
            let base = CompoundFile.offset(of: miniSector, sectorSize: sectorSize)
            guard base + sectorSize <= bytes.count else { break }
            for index in 0..<(sectorSize / 4) {
                miniTable.append(Int(DocLegacyParser.readUInt32(bytes, base + index * 4,
                                                                default: UInt32(CompoundFile.freeSector))))
            }
            miniSector = miniSector < fatTable.count ? fatTable[miniSector] : CompoundFile.endOfChain
            miniGuard += 1
        }
        miniFAT = miniTable

        // 目录扇区链
        var entries: [Entry] = []
        var sector = directoryStart
        var directoryGuard = 0
        while sector < 0xFFFF_FFFA, directoryGuard < 4096 {
            let base = CompoundFile.offset(of: sector, sectorSize: sectorSize)
            guard base + sectorSize <= bytes.count else { break }
            var cursor = 0
            while cursor + 128 <= sectorSize {
                let entryStart = base + cursor
                let nameLength = Int(DocLegacyParser.readUInt16(bytes, entryStart + 64, default: 0))
                let type = bytes[entryStart + 66]
                var name = ""
                if nameLength >= 2, nameLength <= 64 {
                    let raw = Array(bytes[entryStart..<(entryStart + nameLength - 2)])
                    name = String(data: Data(raw), encoding: .utf16LittleEndian) ?? ""
                }
                let start = Int(DocLegacyParser.readUInt32(bytes, entryStart + 116, default: 0))
                let size = Int(DocLegacyParser.readUInt32(bytes, entryStart + 120, default: 0))
                entries.append(Entry(name: name, type: type, startSector: start, size: size))
                cursor += 128
            }
            sector = sector < fatTable.count ? fatTable[sector] : CompoundFile.endOfChain
            directoryGuard += 1
        }
        directory = entries

        // 迷你流 = 根条目的流
        if let root = entries.first(where: { $0.type == 5 }) {
            miniStream = CompoundFile.readChain(bytes: bytes, fat: fatTable, start: root.startSector,
                                                size: root.size, sectorSize: sectorSize) ?? []
        } else {
            miniStream = []
        }
    }

    func stream(named name: String) throws -> [UInt8]? {
        guard let entry = directory.first(where: { $0.type == 2 && $0.name == name }) else {
            return nil
        }
        if entry.size == 0 { return [] }
        if entry.size < miniCutoff, !miniFAT.isEmpty {
            return readMiniChain(start: entry.startSector, size: entry.size)
        }
        guard let data = CompoundFile.readChain(bytes: bytes, fat: fat, start: entry.startSector,
                                                size: entry.size, sectorSize: sectorSize) else {
            throw ParseError.corruptedArchive(name)
        }
        return data
    }

    private func readMiniChain(start: Int, size: Int) -> [UInt8] {
        var output: [UInt8] = []
        output.reserveCapacity(size)
        var sector = start
        var guardCount = 0
        while sector < 0xFFFF_FFFA, output.count < size, guardCount < 1_000_000 {
            let base = sector * miniSectorSize
            guard base >= 0, base + miniSectorSize <= miniStream.count else { break }
            output.append(contentsOf: miniStream[base..<(base + miniSectorSize)])
            sector = sector < miniFAT.count ? miniFAT[sector] : CompoundFile.endOfChain
            guardCount += 1
        }
        if output.count > size { output = Array(output.prefix(size)) }
        return output
    }

    private static func readChain(bytes: [UInt8], fat: [Int], start: Int, size: Int,
                                  sectorSize: Int) -> [UInt8]? {
        guard start < 0xFFFF_FFFA else { return [] }
        var output: [UInt8] = []
        output.reserveCapacity(max(0, size))
        var sector = start
        var guardCount = 0
        let limit = size > 0 ? size : Int.max
        while sector < 0xFFFF_FFFA, output.count < limit, guardCount < 4_000_000 {
            let base = offset(of: sector, sectorSize: sectorSize)
            guard base + sectorSize <= bytes.count else { break }
            output.append(contentsOf: bytes[base..<(base + sectorSize)])
            sector = sector < fat.count ? fat[sector] : endOfChain
            guardCount += 1
        }
        if output.count > size, size > 0 { output = Array(output.prefix(size)) }
        return output
    }

    private static func offset(of sector: Int, sectorSize: Int) -> Int {
        512 + sector * sectorSize
    }
}

// MARK: - 带默认值的读取（供 CFB 使用）

private extension DocLegacyParser {
    static func readUInt16(_ bytes: [UInt8], _ offset: Int, default fallback: UInt16) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return fallback }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    static func readUInt32(_ bytes: [UInt8], _ offset: Int, default fallback: UInt32) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return fallback }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}