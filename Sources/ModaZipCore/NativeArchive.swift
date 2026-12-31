import CArchive
import Foundation
import ZIPFoundation

public enum ArchiveFormat: String, CaseIterable, Sendable {
    case zip, sevenZip = "7z", rar, tar, gzip = "gz", tarGzip = "tgz"

    public static func isTarGzipName(_ url: URL) -> Bool {
        let suffix = url.pathExtension.lowercased()
        if suffix == "tgz" { return true }
        return (suffix == "gz" || suffix == "gzip")
            && url.deletingPathExtension().pathExtension.lowercased() == "tar"
    }

    public static func isVolume(_ url: URL) -> Bool {
        let suffix = url.pathExtension.lowercased()
        if suffix.wholeMatch(of: /[rz][0-9]{2,3}/) != nil { return true }
        guard suffix.wholeMatch(of: /[0-9]{3,}/) != nil,
              let format = Self(rawValue: url.deletingPathExtension().pathExtension.lowercased()) else { return false }
        return format == .zip || format == .sevenZip || format == .rar
    }

    public static func shouldOpen(_ url: URL) -> Bool {
        guard !url.hasDirectoryPath else { return false }
        let suffix = url.pathExtension.lowercased()
        return Self(rawValue: suffix) != nil || suffix == "gzip" || isVolume(url)
    }

    public static func sniffFormat(url: URL, prefix: Data?) -> ArchiveFormat? {
        if let prefix {
            if prefix.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) {
                return .sevenZip
            }
            if prefix.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 7, 1, 0])
                || prefix.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 7, 0]) {
                return .rar
            }
            if prefix.starts(with: [0x1f, 0x8b]) {
                return isTarGzipName(url) ? .tarGzip : .gzip
            }
            if prefix.starts(with: [0x50, 0x4b, 0x03, 0x04])
                || prefix.starts(with: [0x50, 0x4b, 0x05, 0x06])
                || prefix.starts(with: [0x50, 0x4b, 0x07, 0x08]) {
                return .zip
            }
        }
        let suffix = url.pathExtension.lowercased()
        switch suffix {
        case "zip": return .zip
        case "7z": return .sevenZip
        case "rar": return .rar
        case "tar": return .tar
        case "tgz": return .tarGzip
        case "gz", "gzip": return isTarGzipName(url) ? .tarGzip : .gzip
        default:
            if isVolume(url) {
                let stem = url.deletingPathExtension().pathExtension.lowercased()
                if stem == "7z" { return .sevenZip }
                if stem == "rar" || suffix.wholeMatch(of: /r[0-9]{2,3}/) != nil { return .rar }
                if stem == "zip" || suffix.wholeMatch(of: /z[0-9]{2,3}/) != nil { return .zip }
            }
            return nil
        }
    }
}

// pread 不改变 libarchive 使用的文件偏移。读取前后比对同一个描述符的身份和修改时间。
public struct ArchiveInput {
    public let file: FileHandle
    public let info: stat

    public init(_ url: URL, followParents: Bool = true) throws {
        let fd = open(url.path, O_NONBLOCK | O_RDONLY | (followParents ? O_NOFOLLOW : O_NOFOLLOW_ANY))
        guard fd >= 0 else { throw ZipError.changed }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_mode & S_IFMT == S_IFREG else { throw ZipError.invalid }
        guard current.st_size <= Paths.maxBytes else { throw ZipError.limit }
        info = current
    }

    public func bytes(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, count > 0, count <= info.st_size - offset else { throw ZipError.invalid }
        var data = Data(count: count)
        let length = data.withUnsafeMutableBytes { pread(file.fileDescriptor, $0.baseAddress, count, offset) }
        guard length == count else { throw ZipError.changed }
        return data
    }

    // Finder 打开文件时会更新最近使用时间，原子发布也会改变 ctime。
    // 跨操作比较文件身份、大小与内容修改时间，内容仍需通过归档校验。
    public func verifyContent(_ original: stat) throws {
        guard Self.sameContent(info, original) else { throw ZipError.changed }
    }

    public static func sameContent(_ info: stat, _ original: stat) -> Bool {
        info.st_dev == original.st_dev && info.st_ino == original.st_ino &&
        info.st_size == original.st_size &&
        info.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec &&
        info.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
    }

    public func verify(_ original: stat) throws {
        var current = stat()
        guard fstat(file.fileDescriptor, &current) == 0,
              current.st_dev == original.st_dev, current.st_ino == original.st_ino,
              current.st_size == original.st_size,
              current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { throw ZipError.changed }
    }
}

public struct NativeArchive: Sendable {
    private enum Kind: Equatable { case sevenZip, rar4, rar5, aesZIP, tar, tarGzip, gzip(Member) }
    private let kind: Kind
    private var url: URL
    private var original: stat
    private var records = [ZIPRecord]()
    public var usesAES: Bool { kind == .aesZIP }
    public var isSevenZip: Bool { kind == .sevenZip }
    public var archiveSize: Int64 { original.st_size }
    public var format: ArchiveFormat {
        switch kind {
        case .sevenZip: .sevenZip
        case .rar4, .rar5: .rar
        case .aesZIP: .zip
        case .tar: .tar
        case .tarGzip: .tarGzip
        case .gzip: .gzip
        }
    }
    public var passwordProbe: String? {
        records.lazy.filter { !$0.directory }.min { $0.size < $1.size }?.name
    }

    public init?(_ url: URL, maxStreamBytes: Int64 = Paths.maxBytes) throws {
        let input = try ArchiveInput(url)
        let prefix = try input.bytes(at: 0, count: min(32, Int(input.info.st_size)))
        if prefix.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) {
            guard prefix.count == 32, prefix.dword(16) == 0, prefix.dword(24) == 0,
                  32 + Int64(prefix.dword(12)) + Int64(prefix.dword(20)) <= input.info.st_size else {
                throw ZipError.invalid
            }
            kind = .sevenZip
        } else if prefix.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 7, 1, 0]) {
            kind = .rar5
        } else if prefix.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 7, 0]) {
            kind = .rar4
        } else if prefix.starts(with: [0x1f, 0x8b]) {
            if ArchiveFormat.isTarGzipName(url) {
                kind = .tarGzip
            } else {
                let gzip = try GzipReader(input: input, maxBytes: maxStreamBytes)
                let peek = try gzip.readUpTo(TarHeader.blockSize)
                if TarHeader.hasUstarMagicAndValidChecksum(peek) {
                    kind = .tarGzip
                } else {
                    // 文件名来自用户选中的文件，忽略压缩流内可选的原始路径。
                    let name = url.deletingPathExtension().lastPathComponent
                    var catalog = ArchiveCatalog()
                    let size = try gzip.drain { _ in }
                    kind = .gzip(try catalog.add(name, directory: false, size: size, crc: nil))
                }
            }
        } else if url.pathExtension.lowercased() == "tar" {
            guard input.info.st_size >= Int64(TarHeader.blockSize) else { throw ZipError.invalid }
            kind = .tar
        } else if prefix.starts(with: [0x50, 0x4b, 0x03, 0x04])
            || prefix.starts(with: [0x50, 0x4b, 0x05, 0x06])
            || prefix.starts(with: [0x50, 0x4b, 0x07, 0x08])
            || url.pathExtension.lowercased() == "zip" {
            guard let encrypted = try input.encryptedRecords() else { return nil }
            records = encrypted
            kind = .aesZIP
        } else if input.info.st_size >= Int64(TarHeader.blockSize),
                  let header = try? input.bytes(at: 0, count: TarHeader.blockSize),
                  TarHeader.hasUstarMagicAndValidChecksum(header) {
            kind = .tar
        } else {
            throw ZipError.unsupported
        }
        self.url = url
        original = input.info
        try input.verify(original)
    }

    // 同卷发布会改变 ctime。只接受刚刚验证过的同一个文件。
    public mutating func published(at destination: URL) throws {
        let current = try ArchiveInput(destination)
        try current.verifyContent(original)
        original = current.info
        url = destination
    }

    public func checkedInput() throws -> ArchiveInput {
        try Task.checkCancellation()
        let input = try ArchiveInput(url)
        try input.verify(original)
        return input
    }

    public func read(password: ArchivePassword? = nil, maxStreamBytes: Int64 = Paths.maxBytes,
                     visit: MemberVisitor) throws -> [Member] {
        let input = try checkedInput()
        var expected: RARIndex?
        let enableFormat: (OpaquePointer?) -> Int32
        switch kind {
        case .tar:
            let members = try TarReader.read(input: input, compressed: false, visit: visit)
            try input.verify(original)
            return members
        case .tarGzip:
            let members = try TarReader.read(input: input, compressed: true, maxBytes: maxStreamBytes, visit: visit)
            try input.verify(original)
            return members
        case .gzip(let member):
            try visit(member) { consume in
                guard try input.readGzip(maxBytes: maxStreamBytes, consume) == member.size else { throw ZipError.changed }
            }
            try input.verify(original)
            return [member]
        case .sevenZip:
            enableFormat = archive_read_support_format_7zip
        case .aesZIP:
            enableFormat = archive_read_support_format_zip_seekable
        case .rar4:
            expected = try input.checkRAR4()
            enableFormat = archive_read_support_format_rar
        case .rar5:
            expected = try input.checkRAR5()
            enableFormat = archive_read_support_format_rar5
        }

        // libarchive 按当前线程的字符集转换文件名。仅在本次同步读取期间使用 UTF-8。
        guard let locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil) else { throw ZipError.invalid }
        defer { freelocale(locale) }
        guard let previous = uselocale(locale) else { throw ZipError.invalid }
        defer { uselocale(previous) }

        guard let reader = archive_read_new() else { throw ZipError.invalid }
        defer { archive_read_free(reader) }
        guard enableFormat(reader) == ARCHIVE_OK else { throw ZipError.unsupported }
        if usesAES {
            guard let password else { throw ZipError.passwordRequired }
            try check(archive_read_set_format_option(reader, "zip", "mac-ext", nil), reader)
            try check(password.withCString { archive_read_add_passphrase(reader, $0) }, reader)
        }
        try check(archive_read_open_fd(reader, input.file.fileDescriptor, 65536), reader)
        var catalog = ArchiveCatalog()
        var decodedStreamBytes: Int64 = 0
        while true {
            try Task.checkCancellation()
            var entry: OpaquePointer?
            let status = archive_read_next_header(reader, &entry)
            if status == ARCHIVE_EOF { break }
            try check(status, reader)
            guard let entry else { throw ZipError.invalid }
            let encrypted = archive_entry_is_encrypted(entry) != 0
            if encrypted && !usesAES { throw isSevenZip ? ZipError.passwordRequired : ZipError.encrypted }
            guard let raw = archive_entry_pathname_utf8(entry), var name = String(validatingCString: raw) else {
                throw ZipError.invalid
            }
            let type = archive_entry_filetype(entry)
            let directory = type == S_IFDIR
            guard directory || type == S_IFREG, archive_entry_symlink(entry) == nil,
                  archive_entry_hardlink(entry) == nil else { throw ZipError.unsafePath(name) }
            guard archive_entry_size_is_set(entry) != 0 else { throw ZipError.invalid }
            let position = catalog.members.count
            if let expected, position >= expected.checksums.count { throw ZipError.invalid }
            var crc = expected?.checksums[position]
            if usesAES {
                guard position < records.count else { throw ZipError.invalid }
                let record = records[position]
                guard record.name == name, record.directory == directory, encrypted != directory,
                      record.size == archive_entry_size(entry) else { throw ZipError.invalid }
                // macOS 的 libarchive 可能分解 Unicode。核对等价性后沿用中央目录与本地头一致的原名。
                name = record.name
                crc = record.crc
            }
            guard expected == nil || directory || crc != nil else { throw ZipError.invalid }
            let member = try catalog.add(name, directory: directory, size: archive_entry_size(entry), crc: crc,
                                         zipName: usesAES ? .unicode(name) : nil)
            var consumed = false
            try visit(member) { consume in
                consumed = true
                try readData(reader, member: member, consume: consume)
            }
            // 固实 RAR5 跳过条目也要解码。分块推进，让大文件中途可以响应取消。
            if expected?.solid == true && !consumed && !directory {
                guard member.size <= maxStreamBytes - decodedStreamBytes else { throw ZipError.limit }
                try readData(reader, member: member) { _ in }
                decodedStreamBytes += member.size
            }
        }
        try Task.checkCancellation()
        if let expected, catalog.members.count != expected.checksums.count { throw ZipError.invalid }
        if usesAES, catalog.members.count != records.count { throw ZipError.invalid }
        try input.verify(original)
        return catalog.members
    }

    private func check(_ status: Int32, _ reader: OpaquePointer) throws {
        if !usesAES && archive_read_has_encrypted_entries(reader) > 0 {
            throw isSevenZip ? ZipError.passwordRequired : ZipError.encrypted
        }
        if usesAES, status != ARCHIVE_OK, let reason = archive_error_string(reader),
           String(cString: reason).contains("Incorrect passphrase") { throw ZipError.wrongPassword }
        guard status == ARCHIVE_OK else { throw ZipError.invalid }
    }

    private func readData(_ reader: OpaquePointer, member: Member, consume: (Data) throws -> Void) throws {
        var total: Int64 = 0
        var crc: UInt32 = 0
        var emptyBlocks = 0
        while true {
            try Task.checkCancellation()
            var buffer: UnsafeRawPointer?
            var size = 0
            var offset: Int64 = 0
            let status = archive_read_data_block(reader, &buffer, &size, &offset)
            if status == ARCHIVE_EOF { break }
            try check(status, reader)
            // RAR5 可能在第一个有效块前返回空块。限制连续无进展的次数。
            if size == 0 {
                emptyBlocks += 1
                guard emptyBlocks <= 64 else { throw ZipError.invalid }
                continue
            }
            emptyBlocks = 0
            guard let buffer, size > 0, offset == total, size <= member.size - total else { throw ZipError.invalid }
            let data = Data(bytes: buffer, count: size)
            if member.crc != nil { crc = data.crc32(checksum: crc) }
            try consume(data)
            total += Int64(size)
        }
        guard total == member.size, member.crc == nil || member.crc == crc else { throw ZipError.invalid }
    }
}
