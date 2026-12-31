import Foundation
import Synchronization
import ZIPFoundation

struct ZIPNameCollision: Error {}

public struct ZIPNameSource: Equatable, Sendable {
    public let bytes: Data
    public let guessed: Bool

    public init(bytes: Data, guessed: Bool) {
        self.bytes = bytes
        self.guessed = guessed
    }

    public static func unicode(_ path: String) -> Self {
        Self(bytes: Data(path.utf8), guessed: false)
    }

    // ASCII 父目录不依赖编码，即使同一条目中的其他部分需要猜码。
    public func components() -> [ZIPNameSource] {
        bytes.split(separator: UInt8(ascii: "/"), maxSplits: 48).map { part in
            ZIPNameSource(bytes: Data(part), guessed: guessed && part.contains { $0 >= 128 })
        }
    }
}

public struct Paths: Sendable {
    public static let maxCount = 20_000
    public static let maxBytes: Int64 = 2 << 30
    private var names = Set<String>()
    var prefixes = [String: (path: String, source: ZIPNameSource?)]()

    public init() {}

    public mutating func add(_ path: String, directory: Bool, zipName: ZIPNameSource? = nil) throws {
        guard names.count < Self.maxCount else { throw ZipError.limit }
        let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard path.utf8.count <= 900, parts.count <= 48,
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.utf8.contains(UInt8(ascii: "\\")), !path.utf8.contains(UInt8(ascii: ":")) else {
            throw ZipError.unsafePath(path)
        }
        let sources = zipName?.components()
        if let sources, sources.count != parts.count { throw ZipError.unsafePath(path) }
        var prefix = ""
        for (index, bytes) in parts.enumerated() {
            let part = String(decoding: bytes, as: UTF8.self)
            guard (1...255).contains(bytes.count), part != ".", part != ".." else { throw ZipError.unsafePath(path) }
            prefix += part
            let key = prefix.lowercased()
            let folder = directory || index < parts.count - 1
            if folder { prefix += "/" }
            let source = sources?[index]
            if let previous = prefixes[key] {
                guard previous.source == source else {
                    if previous.source?.guessed == true || source?.guessed == true { throw ZIPNameCollision() }
                    throw ZipError.unsafePath(path)
                }
                guard previous.path == prefix else { throw ZipError.unsafePath(path) }
            }
            prefixes[key] = (prefix, source)
            guard prefixes.count <= 50_000 else { throw ZipError.limit }
        }
        guard names.insert(path).inserted else { throw ZipError.unsafePath(path) }
    }
}

public struct Member: Identifiable, Equatable, Sendable {
    public let path: String
    public let directory: Bool
    public let size: Int64
    public let crc: UInt32?
    public var id: String { path }
    public var components: [String] { (path as NSString).pathComponents }

    public init(path: String, directory: Bool, size: Int64, crc: UInt32?) {
        self.path = path
        self.directory = directory
        self.size = size
        self.crc = crc
    }

    public func isSelected(by paths: Set<String>) -> Bool {
        if paths.contains(path) { return true }
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty {
            if paths.contains(parent) { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }
}

public extension Data {
    func word(_ offset: Int) -> Int {
        Int(self[offset]) | Int(self[offset + 1]) << 8
    }

    func dword(_ offset: Int) -> UInt32 {
        UInt32(word(offset)) | UInt32(word(offset + 2)) << 16
    }
}

// 两种引擎按顺序交出条目。只有选中条目才向暂存文件写入数据。
public typealias MemberVisitor = (Member, (_ consume: (Data) throws -> Void) throws -> Void) throws -> Void

public struct ArchiveCatalog: Sendable {
    private var paths = Paths()
    private var remaining = Paths.maxBytes
    public private(set) var members = [Member]()

    public init() {}

    public func containsFolder(_ path: String) -> Bool {
        paths.prefixes[path.lowercased()]?.path.utf8.elementsEqual((path + "/").utf8) == true
    }

    public mutating func add(_ name: String, directory: Bool, size: Int64, crc: UInt32?,
                             zipName: ZIPNameSource? = nil) throws -> Member {
        let path = directory && name.hasSuffix("/") ? String(name.dropLast()) : name
        try paths.add(path, directory: directory, zipName: zipName)
        guard size >= 0, !directory || size == 0 else { throw ZipError.invalid }
        guard size <= remaining else { throw ZipError.limit }
        remaining -= size
        let member = Member(path: path, directory: directory, size: size, crc: crc)
        members.append(member)
        return member
    }
}

// 密码只属于当前文档。文件承诺可能比窗口活得更久，切换或关闭时主动清空。
public final class ArchivePassword: Sendable, CustomReflectable {
    private let bytes: Mutex<[CChar]>
    public var customMirror: Mirror { Mirror(self, children: [:]) }

    public init(_ text: String) throws {
        guard (1...128).contains(text.utf8.count), !text.utf8.contains(0) else { throw ZipError.passwordFormat }
        bytes = Mutex(Array(text.utf8CString))
    }

    public func withCString<T: Sendable>(_ body: (UnsafePointer<CChar>) -> T) throws -> T {
        try bytes.withLock { value in
            guard !value.isEmpty else { throw CancellationError() }
            return value.withUnsafeBufferPointer { body($0.baseAddress!) }
        }
    }

    public func clear() {
        bytes.withLock { value in
            guard !value.isEmpty else { return }
            value.withUnsafeMutableBytes { buffer in
                _ = memset_s(buffer.baseAddress, buffer.count, 0, buffer.count)
            }
            value.removeAll()
        }
    }

    deinit { clear() }
}

public struct ZIPRecord: Sendable {
    public let offset: Int64
    public let name: String
    public let size: Int64
    public let crc: UInt32?
    public var directory: Bool { name.hasSuffix("/") }

    public init(offset: Int64, name: String, size: Int64, crc: UInt32?) {
        self.offset = offset
        self.name = name
        self.size = size
        self.crc = crc
    }
}

public extension ArchiveInput {
    // 普通 ZIP 继续交给 ZIPFoundation。加密 ZIP 只接受 AES-256 文件和普通目录。
    func encryptedRecords() throws -> [ZIPRecord]? {
        let (count, file) = try ZIPArchiveReader.centralDirectory(self)
        let start = try file.offset()
        var protected = false
        for _ in 0..<count {
            try Task.checkCancellation()
            let header = try centralHeader()
            if header.word(8) & 0x41 != 0 || header.word(10) == 99 {
                protected = true
                break
            }
            let skip = header.word(28) + header.word(30) + header.word(32)
            try file.seek(toOffset: file.offset() + UInt64(skip))
        }
        guard protected else { return nil }

        try file.seek(toOffset: start)
        var records = [ZIPRecord]()
        for _ in 0..<count {
            try Task.checkCancellation()
            let header = try centralHeader()
            let flags = header.word(8)
            let method = header.word(10)
            let size = Int64(header.dword(24))
            let compressed = Int64(header.dword(20))
            let length = header.word(28)
            let extra = header.word(30)
            let offset = Int64(header.dword(42))
            guard header.word(34) == 0 else { throw ZipError.multipart }
            guard size <= Paths.maxBytes, compressed <= Paths.maxBytes else { throw ZipError.limit }
            guard (1...901).contains(length), let body = try file.read(upToCount: length + extra),
                  body.count == length + extra, let name = String(validating: body.prefix(length), as: UTF8.self)
            else { throw ZipError.invalid }
            try file.seek(toOffset: file.offset() + UInt64(header.word(32)))

            let local = try bytes(at: offset, count: 30)
            let localLength = length + local.word(28)
            guard local.dword(0) == 0x04034b50, local.word(6) == flags, local.word(8) == method,
                  local.word(26) == length, offset + 30 + Int64(localLength) + compressed <= Int64(start)
            else { throw ZipError.invalid }
            let fields = try bytes(at: offset + 30, count: localLength)
            guard fields.prefix(length) == body.prefix(length) else { throw ZipError.invalid }
            let crc: UInt32?
            if name.hasSuffix("/") {
                guard flags & 0x41 == 0, size == 0, method == 0, compressed == 0 else { throw ZipError.invalid }
                crc = nil
            } else {
                guard flags & 0x41 == 1, method == 99 else { throw ZipError.encrypted }
                let aes = try aesField(body.dropFirst(length))
                guard compressed >= 28, try aesField(fields.dropFirst(length)) == aes else { throw ZipError.invalid }
                crc = aes.word(0) == 1 ? header.dword(16) : nil
                if crc == nil, header.dword(16) != 0 { throw ZipError.invalid }
            }
            records.append(ZIPRecord(offset: offset, name: name, size: size, crc: crc))
        }
        return records.sorted { $0.offset < $1.offset }
    }

    private func centralHeader() throws -> Data {
        guard let header = try file.read(upToCount: 46), header.count == 46,
              header.dword(0) == 0x02014b50 else { throw ZipError.invalid }
        return header
    }

    // WinZip AES 扩展字段。两个头的版本、强度、压缩方式都必须相同。
    private func aesField(_ fields: Data) throws -> Data {
        var rest = fields
        var found: Data?
        while !rest.isEmpty {
            guard rest.count >= 4 else { throw ZipError.invalid }
            let tag = rest.word(rest.startIndex)
            let size = rest.word(rest.startIndex + 2)
            guard size + 4 <= rest.count else { throw ZipError.invalid }
            if tag == 0x9901 {
                guard found == nil, size == 7 else { throw ZipError.invalid }
                let aes = Data(rest.dropFirst(4).prefix(size))
                guard [1, 2].contains(aes.word(0)), aes.word(2) == 0x4541,
                      aes[4] == 3, [0, 8].contains(aes.word(5)) else { throw ZipError.encrypted }
                found = aes
            }
            rest = rest.dropFirst(4 + size)
        }
        guard let found else { throw ZipError.invalid }
        return found
    }
}

public enum ZIPArchiveReader {
    // ZIPFoundation 在加密或损坏的条目处可能结束迭代。核对末尾目录记录，避免展示残缺清单。
    public static func centralDirectory(_ input: ArchiveInput) throws -> (count: Int, file: FileHandle) {
        let file = input.file
        let length = UInt64(input.info.st_size)
        let tailSize = 65535 + 22 + 76
        try file.seek(toOffset: length - min(length, UInt64(tailSize)))
        let bytes = try file.read(upToCount: tailSize) ?? Data()
        guard let start = bytes.range(of: Data([0x50, 0x4b, 5, 6]), options: .backwards)?.lowerBound,
              start + 22 <= bytes.count else { throw ZipError.invalid }
        let count = bytes.word(start + 10)
        guard bytes.dword(start + 4) == 0 else { throw ZipError.multipart }
        guard start + 22 + bytes.word(start + 20) == bytes.count,
              bytes.word(start + 8) == count else { throw ZipError.invalid }
        guard count <= Paths.maxCount else { throw ZipError.limit }
        var offset = bytes.dword(start + 16)
        // 与库识别的 ZIP64 末尾记录和定位器对齐。2 GiB 限额内偏移高位应为零。
        if start >= 76, bytes.dword(start - 76) == 0x06064b50, bytes.dword(start - 20) == 0x07064b50 {
            guard bytes.dword(start - 24) == 0 else { throw ZipError.invalid }
            offset = bytes.dword(start - 28)
        }
        try file.seek(toOffset: UInt64(offset))
        return (count, file)
    }

    // ZIPFoundation 没有公开中央目录的 Unicode 路径扩展字段，按相同顺序逐项核对。
    private static func path(for entry: Entry, in file: FileHandle, encoding: ZIPNameEncoding,
                             hasUnmarkedNames: inout Bool) throws -> (path: String, source: ZIPNameSource) {
        guard let header = try file.read(upToCount: 46), header.count == 46,
              header.dword(0) == 0x02014b50 else { throw ZipError.invalid }
        let nameLength = header.word(28)
        let end = nameLength + header.word(30)
        let length = end + header.word(32)
        guard nameLength > 0, let body = try file.read(upToCount: length), body.count == length else {
            throw ZipError.invalid
        }
        let name = body.prefix(nameLength)
        guard entry.path(using: .isoLatin1).data(using: .isoLatin1) == name else { throw ZipError.changed }
        if header.word(8) & 0x0800 != 0 {
            guard let utf8 = String(validating: name, as: UTF8.self) else { throw ZipError.invalid }
            return (utf8, ZIPNameSource(bytes: name, guessed: false))
        }
        let nameCRC = name.crc32(checksum: 0)
        var offset = nameLength
        while offset + 4 <= end {
            let tag = body.word(offset)
            let size = body.word(offset + 2)
            offset += 4
            guard offset + size <= end else { throw ZipError.invalid }
            if tag == 0x7075, size > 5, body[offset] == 1, body.dword(offset + 1) == nameCRC,
               let unicode = String(validating: body[(offset + 5)..<(offset + size)], as: UTF8.self) {
                // 有效的 Unicode 扩展声明了完整路径，按它与 UTF-8 标记的路径逐层比对。
                return (unicode, .unicode(unicode))
            }
            offset += size
        }
        if name.allSatisfy({ $0 < 128 }) {
            return (String(decoding: name, as: UTF8.self), ZIPNameSource(bytes: name, guessed: false))
        }
        hasUnmarkedNames = true
        return (try encoding.decode(name), ZIPNameSource(bytes: name, guessed: encoding == .automatic))
    }

    public static func readPlainZIP(_ url: URL, encoding: ZIPNameEncoding = .automatic,
                                    expected: stat? = nil, offerGBK: Bool = false,
                                    visit: MemberVisitor = { _, _ in }) throws -> (members: [Member], unmarkedZIP: stat?, encoding: ZIPNameEncoding) {
        let input = try ArchiveInput(url)
        if let expected { try input.verifyContent(expected) }
        let records = try centralDirectory(input)
        defer { try? records.file.close() }
        let archive = try Archive(url: url, accessMode: .read)
        var catalog = ArchiveCatalog()
        var hasUnmarkedNames = false
        for entry in archive {
            try Task.checkCancellation()
            let (name, source) = try path(for: entry, in: records.file, encoding: encoding, hasUnmarkedNames: &hasUnmarkedNames)
            guard entry.type != .symlink else { throw ZipError.unsafePath(name) }
            guard let size = Int64(exactly: entry.uncompressedSize), entry.compressedSize <= Paths.maxBytes else {
                throw ZipError.limit
            }
            let member: Member
            do {
                member = try catalog.add(name, directory: entry.type == .directory, size: size,
                                         crc: entry.checksum, zipName: source)
            } catch is ZIPNameCollision {
                guard offerGBK, encoding == .automatic, hasUnmarkedNames else { throw ZipError.unsafePath(name) }
                // 仅首次打开时尝试纠正，重新校验同一份 ZIP 的完整目录，成功后由用户确认。
                try input.verify(input.info)
                do {
                    return try readPlainZIP(url, encoding: .gbk, expected: input.info) { _, _ in }
                } catch ZipError.nameEncoding {
                    throw ZipError.unsafePath(name)
                }
            }
            try visit(member) { consume in
                var remaining = member.size
                let crc = try archive.extract(entry, bufferSize: 65536) { data in
                    remaining -= Int64(data.count)
                    guard remaining >= 0 else { throw ZipError.invalid }
                    try consume(data)
                }
                guard remaining == 0, crc == member.crc else { throw ZipError.invalid }
            }
        }
        guard catalog.members.count == records.count else { throw ZipError.invalid }
        try input.verify(input.info)
        return (catalog.members, hasUnmarkedNames ? input.info : nil, encoding)
    }
}
