import Foundation
import ZIPFoundation

public struct RARIndex: Sendable {
    public var checksums = [UInt32?]()
    public var solid = false

    public init() {}
}

// 系统读取器可能把截断当成 EOF，部分版本也不报告 RAR5 加密记录。
// 先按块边界检查到结束头，再与 libarchive 返回的成员数和实际输出 CRC 对照。
public extension ArchiveInput {
    func checkRAR4() throws -> RARIndex {
        var offset: Int64 = 7
        var index = RARIndex()
        for _ in 0..<(Paths.maxCount * 2 + 2) {
            try Task.checkCancellation()
            let header = try bytes(at: offset, count: 7)
            let type = header[2]
            let flags = header.word(3)
            let length = header.word(5)
            guard length >= 7, offset != 7 || type == 0x73 else { throw ZipError.invalid }
            let block = try bytes(at: offset, count: length)
            guard block.dropFirst(2).crc32(checksum: 0) & 0xffff == header.word(0) else { throw ZipError.invalid }
            offset += Int64(length)
            switch type {
            case 0x73:
                if flags & 1 != 0 { throw ZipError.multipart }
                if flags & 0x80 != 0 { throw ZipError.encrypted }
                if flags & 8 != 0 { throw ZipError.legacySolid }
            case 0x74:
                guard length >= 32, flags & 0x8000 != 0 else { throw ZipError.invalid }
                if flags & 3 != 0 { throw ZipError.multipart }
                if flags & 4 != 0 { throw ZipError.encrypted }
                if flags & 0x100 != 0 {
                    guard length >= 40 else { throw ZipError.invalid }
                    guard block.dword(32) == 0, block.dword(36) == 0 else { throw ZipError.limit }
                }
                index.checksums.append(block.dword(16))
            case 0x7b:
                if flags & 1 != 0 { throw ZipError.multipart }
                return index
            default: break
            }
            if flags & 0x8000 != 0 {
                guard length >= 11 else { throw ZipError.invalid }
                offset += Int64(block.dword(7))
            }
        }
        throw ZipError.limit
    }

    func checkRAR5() throws -> RARIndex {
        var offset: Int64 = 8
        var index = RARIndex()
        for _ in 0..<(Paths.maxCount * 2 + 2) {
            try Task.checkCancellation()
            // RAR5 块头最多 2 MiB，长度字段最多占 3 字节。
            let prefix = try bytes(at: offset, count: 7)
            var sizeBytes = prefix.dropFirst(4)
            let size = try sizeBytes.takeNumber()
            let start = sizeBytes.startIndex
            let block = try bytes(at: offset, count: start + size)
            guard block.dropFirst(4).crc32(checksum: 0) == prefix.dword(0) else { throw ZipError.invalid }
            var header = block.dropFirst(start)
            let type = try header.takeNumber()
            let flags = try header.takeNumber()
            if flags & 0x18 != 0 { throw ZipError.multipart }
            let extraSize = flags & 1 == 0 ? 0 : try header.takeNumber()
            let dataSize = flags & 2 == 0 ? 0 : try header.takeNumber()
            guard extraSize <= header.count, dataSize <= info.st_size - offset - Int64(block.count) else {
                throw ZipError.invalid
            }
            var extras = header.suffix(extraSize)
            header = header.dropLast(extraSize)
            guard offset != 8 || type == 1 || type == 4 else { throw ZipError.invalid }
            offset += Int64(block.count) + Int64(dataSize)
            switch type {
            case 1:
                let archiveFlags = try header.takeNumber()
                if archiveFlags & 1 != 0 { throw ZipError.multipart }
                index.solid = archiveFlags & 4 != 0
            case 2, 3:
                while !extras.isEmpty {
                    let size = try extras.takeNumber()
                    guard size <= extras.count else { throw ZipError.invalid }
                    var record = extras.prefix(size)
                    switch try record.takeNumber() {
                    case 1: throw ZipError.encrypted
                    case 5: throw ZipError.redirection
                    default: break
                    }
                    extras = extras.dropFirst(size)
                }
                if type == 2 {
                    let fileFlags = try header.takeNumber()
                    guard fileFlags & 8 == 0 else { throw ZipError.invalid }
                    let size = try header.takeNumber()
                    guard size <= Paths.maxBytes else { throw ZipError.limit }
                    _ = try header.takeNumber() // 属性
                    if fileFlags & 2 != 0 { header = header.dropFirst(4) }
                    if fileFlags & 4 != 0 {
                        guard header.count >= 4 else { throw ZipError.invalid }
                        index.checksums.append(header.dword(header.startIndex))
                        header = header.dropFirst(4)
                    } else {
                        // 系统读取器可能跳过存储文件的 BLAKE2sp 校验。只有目录可以省略 CRC32。
                        guard fileFlags & 1 != 0 else { throw ZipError.missingRARChecksum }
                        index.checksums.append(nil)
                    }
                    _ = try header.takeNumber() // 压缩参数
                    _ = try header.takeNumber() // 来源系统
                    let length = try header.takeNumber()
                    guard length > 0, length <= header.count, !header.prefix(length).contains(0) else {
                        throw ZipError.invalid
                    }
                }
            case 4: throw ZipError.encrypted
            case 5:
                if try header.takeNumber() & 1 != 0 { throw ZipError.multipart }
                return index
            default: throw ZipError.unsupported
            }
        }
        throw ZipError.limit
    }
}

private extension Data {
    // 仅用于块头中的长度、标志和类型，限制到 Int 的非负范围。
    mutating func takeNumber() throws -> Int {
        var value = 0
        for shift in stride(from: 0, to: 63, by: 7) {
            guard let byte = popFirst() else { throw ZipError.invalid }
            value |= Int(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return value }
        }
        throw ZipError.invalid
    }
}
