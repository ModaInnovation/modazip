import CZipWriter
import Foundation
import Synchronization

// 密码只属于当前文档。文件承诺可能比窗口活得更久，切换或关闭时主动清空。
final class ArchivePassword: Sendable, CustomReflectable {
    private let bytes: Mutex<[CChar]>
    var customMirror: Mirror { Mirror(self, children: [:]) }

    init(_ text: String) throws {
        guard (1...128).contains(text.utf8.count), !text.utf8.contains(0) else { throw ZipError.passwordFormat }
        bytes = Mutex(Array(text.utf8CString))
    }

    func withCString<T: Sendable>(_ body: (UnsafePointer<CChar>) -> T) throws -> T {
        try bytes.withLock { value in
            guard !value.isEmpty else { throw CancellationError() }
            return value.withUnsafeBufferPointer { body($0.baseAddress!) }
        }
    }

    func clear() {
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

// 编辑和加密打包共用分块写入。读出明文后直接交给 ZIP 写入器。
final class ZIPStream {
    private let payload: URL
    private let password: ArchivePassword?
    private let writer: UnsafeMutableRawPointer
    private var closed = false

    init(_ payload: URL, password: ArchivePassword?) throws {
        guard let writer = mzCreateZIP(payload.path) else { throw ZipError.destination }
        self.writer = writer
        self.payload = payload
        self.password = password
    }

    deinit { if !closed { mzFinishZIP(writer) } }

    func finish() throws {
        closed = true
        guard mzFinishZIP(writer) == 0 else { throw ZipError.destination }
    }

    func append(_ source: Source) throws -> Member {
        try append(path: source.path, directory: source.directory, size: source.size) { consume in
            try source.withValidatedFile(beside: payload) { file in
                var remaining = source.size
                while remaining > 0 {
                    let count = Int(min(remaining, 65536))
                    guard let data = try file.read(upToCount: count), data.count == count else { throw ZipError.changed }
                    try consume(data)
                    remaining -= Int64(count)
                }
            }
        }
    }

    func append(path: String, directory: Bool, size: Int64,
                read: ((Data) throws -> Void) throws -> Void) throws -> Member {
        try Task.checkCancellation()
        let name = directory ? path + "/" : path
        let status: Int32
        if let password {
            status = try password.withCString { mzBeginEntry(writer, name, size, directory, true, $0) }
        } else {
            status = mzBeginEntry(writer, name, size, directory, false, nil)
        }
        guard status == 0 else { throw ZipError.destination }
        var remaining = size
        var crc: UInt32 = 0
        try read { data in
            try Task.checkCancellation()
            guard data.count <= remaining else { throw ZipError.invalid }
            crc = data.crc32(checksum: crc)
            let written = data.withUnsafeBytes { mzWriteBytes(writer, $0.baseAddress, UInt32(data.count)) }
            guard written == 0 else { throw ZipError.destination }
            remaining -= Int64(data.count)
        }
        guard remaining == 0 else { throw ZipError.invalid }
        guard mzEndEntry(writer) == 0 else { throw ZipError.destination }
        return Member(path: path, directory: directory, size: size, crc: directory && password != nil ? nil : crc)
    }
}

func writeEncrypted(_ files: [Source], to payload: URL, password: ArchivePassword) throws {
    guard files.contains(where: { !$0.directory }) else { throw ZipError.filesRequired }
    let stream = try ZIPStream(payload, password: password)
    for source in files { _ = try stream.append(source) }
    try stream.finish()
}

struct ZIPRecord: Sendable {
    let offset: Int64
    let name: String
    let size: Int64
    let crc: UInt32?
    var directory: Bool { name.hasSuffix("/") }
}

extension ArchiveInput {
    // 普通 ZIP 继续交给 ZIPFoundation。加密 ZIP 只接受 AES-256 文件和普通目录。
    func encryptedRecords() throws -> [ZIPRecord]? {
        let (count, file) = try ArchiveFile.centralDirectory(self)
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
