import Foundation
import ModaAppCore
import ZIPFoundation

enum ZipError: LocalizedError {
    case unsafePath(String), limit, changed, invalid, destination, ignore

    var errorDescription: String? {
        switch self {
        case .unsafePath(let path):
            tr("路径不安全、重名或包含链接：\(path)", "Unsafe path, collision or link: \(path)")
        case .limit:
            tr("最多扫描 20,000 项，所选内容和 ZIP 各限 2 GiB。", "Limit: 20,000 items, 2 GiB of content and a 2 GiB ZIP.")
        case .changed:
            tr("文件已更改或无法读取，请重新选择。", "A file changed or is unreadable. Select it again.")
        case .invalid:
            tr("ZIP 损坏、加密或格式不受支持。", "Damaged, encrypted or unsupported ZIP.")
        case .destination:
            tr("请选用新的名称和可写的位置。", "Choose a new name in a writable location.")
        case .ignore:
            tr("无法读取 .gitignore 规则，请检查 Git 是否可用。", "Could not evaluate .gitignore. Check that Git is available.")
        }
    }
}

struct Paths {
    static let maxCount = 20_000
    static let maxBytes: Int64 = 2 << 30
    private var names = Set<String>()
    private var prefixes = [String: String]()

    mutating func add(_ path: String, directory: Bool) throws {
        guard names.count < Self.maxCount else { throw ZipError.limit }
        let parts = path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
        guard path.utf8.count <= 900, parts.count <= 48, names.insert(path).inserted,
              path.rangeOfCharacter(from: .controlCharacters) == nil,
              !path.utf8.contains(UInt8(ascii: "\\")), !path.utf8.contains(UInt8(ascii: ":")) else {
            throw ZipError.unsafePath(path)
        }
        var prefix = ""
        for (index, bytes) in parts.enumerated() {
            let part = String(decoding: bytes, as: UTF8.self)
            guard (1...255).contains(bytes.count), part != ".", part != ".." else { throw ZipError.unsafePath(path) }
            prefix += part
            let key = prefix.lowercased()
            if directory || index < parts.count - 1 { prefix += "/" }
            if let previous = prefixes[key], previous != prefix { throw ZipError.unsafePath(path) }
            prefixes[key] = prefix
            guard prefixes.count <= 50_000 else { throw ZipError.limit }
        }
    }
}

// Foundation 会把 /private/var 简写为 /var，后者无法通过 O_NOFOLLOW_ANY。
func physicalParent(of url: URL) throws -> URL {
    guard let path = realpath(url.deletingLastPathComponent().path, nil) else { throw ZipError.changed }
    defer { free(path) }
    return URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
}

// 旧版和当前版本共用此布局。只隔离暂存内容，不清理其他会话或用户留下的文件。
final class Staging: Sendable {
    static let prefix = ".modaZip-"
    static let payload = "payload"

    static func isDirectoryName(_ name: String) -> Bool {
        name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    static func containsPayload(_ url: URL) -> Bool {
        let parts = url.pathComponents
        return zip(parts, parts.dropFirst()).contains { isDirectoryName($0) && $1 == payload }
    }

    private let directory: URL
    let root: URL

    init(beside destination: URL) throws {
        let parent = try physicalParent(of: destination)
        let folder = parent.appendingPathComponent(Self.prefix + UUID().uuidString)
        guard mkdir(folder.path, 0o700) == 0 else { throw ZipError.destination }
        directory = folder
        root = folder.appendingPathComponent(Self.payload)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func publish(_ source: URL, to destination: URL) throws {
        let parent = try physicalParent(of: destination)
        guard parent.path == directory.deletingLastPathComponent().path else { throw ZipError.destination }
        let target = parent.appendingPathComponent(destination.lastPathComponent)
        try Task.checkCancellation()
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else { throw ZipError.destination }
    }
}

// 同卷暂存，成功后一次性提交。即使目标在处理期间出现，也不能覆盖。
func staged<T>(at destination: URL, write: (URL) throws -> T) throws -> T {
    let stage = try Staging(beside: destination)
    let result = try write(stage.root)
    try stage.publish(stage.root, to: destination)
    return result
}

struct Member: Identifiable, Equatable, Sendable {
    let path: String
    let directory: Bool
    let size: Int64
    let crc: UInt32
    var id: String { path }
    var components: [String] { (path as NSString).pathComponents }

    func isSelected(by paths: Set<String>) -> Bool {
        if paths.contains(path) { return true }
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty {
            if paths.contains(parent) { return true }
            parent = (parent as NSString).deletingLastPathComponent
        }
        return false
    }
}

private extension Data {
    func word(_ offset: Int) -> Int {
        Int(self[offset]) | Int(self[offset + 1]) << 8
    }

    func dword(_ offset: Int) -> UInt32 {
        UInt32(word(offset)) | UInt32(word(offset + 2)) << 16
    }
}

struct ZipFile: Sendable {
    let url: URL
    let members: [Member]

    init(url: URL, members: [Member]) {
        self.url = url
        self.members = members
    }

    init(_ url: URL) throws {
        self.url = url
        members = try Self.read(url) { _, _, _ in }
    }

    // ZIPFoundation 在加密或损坏的条目处可能结束迭代。核对末尾目录记录，避免展示残缺清单。
    private static func centralDirectory(_ url: URL) throws -> (count: Int, file: FileHandle) {
        let fd = open(url.path, O_NONBLOCK | O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw ZipError.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ZipError.invalid }
        let length = try file.seekToEnd()
        guard length <= Paths.maxBytes else { throw ZipError.limit }
        let tailSize = 65535 + 22 + 76
        try file.seek(toOffset: length - min(length, UInt64(tailSize)))
        let bytes = try file.read(upToCount: tailSize) ?? Data()
        guard let start = bytes.range(of: Data([0x50, 0x4b, 5, 6]), options: .backwards)?.lowerBound,
              start + 22 <= bytes.count else { throw ZipError.invalid }
        let count = bytes.word(start + 10)
        guard start + 22 + bytes.word(start + 20) == bytes.count, bytes.dword(start + 4) == 0,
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
    private static func path(for entry: Entry, in file: FileHandle) throws -> String {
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
        let utf8 = String(validating: name, as: UTF8.self)
        if header.word(8) & 0x0800 != 0 {
            guard let utf8 else { throw ZipError.invalid }
            return utf8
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
                return unicode
            }
            offset += size
        }
        // 系统 ditto 和 zip 可能写入没有编码标志的 UTF-8，旧编码仍由库回退到 CP437。
        return utf8 ?? entry.path
    }

    private static func read(_ url: URL, visit: (Archive, Entry, Member) throws -> Void) throws -> [Member] {
        let records = try centralDirectory(url)
        defer { try? records.file.close() }
        let archive = try Archive(url: url, accessMode: .read)
        var paths = Paths()
        var result = [Member]()
        var remaining = Paths.maxBytes
        for entry in archive {
            try Task.checkCancellation()
            let name = try path(for: entry, in: records.file)
            guard entry.type != .symlink else { throw ZipError.unsafePath(name) }
            let directory = entry.type == .directory
            let path = directory && name.hasSuffix("/") ? String(name.dropLast()) : name
            try paths.add(path, directory: directory)
            guard entry.uncompressedSize <= remaining, entry.compressedSize <= Paths.maxBytes else { throw ZipError.limit }
            guard !directory || entry.uncompressedSize == 0 else { throw ZipError.invalid }
            let member = Member(path: path, directory: directory, size: Int64(entry.uncompressedSize), crc: entry.checksum)
            remaining -= member.size
            result.append(member)
            try visit(archive, entry, member)
        }
        guard result.count == records.count else { throw ZipError.invalid }
        return result
    }

    func extract(_ selection: Set<String>, to destination: URL) throws {
        let stage = try prepare(selection, beside: destination)
        try stage.publish(stage.root, to: destination)
    }

    func prepare(_ selection: Set<String>, beside destination: URL) throws -> Staging {
        try Task.checkCancellation()
        guard !selection.isEmpty else { throw ZipError.invalid }
        let exactFile = selection.count == 1 && members.contains { !$0.directory && selection.contains($0.path) }
        let stage = try Staging(beside: destination)
        var matched = false
        var index = 0
        let updated = try Self.read(url) { archive, entry, member in
            guard index < members.count, members[index] == member else { throw ZipError.changed }
            index += 1
            guard exactFile ? selection.contains(member.path) : member.isSelected(by: selection) else { return }
            matched = true
            let target = stage.root.appendingPathComponent(member.path)
            let folder = member.directory ? target : target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard !member.directory else { return }
            let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
            guard fd >= 0 else { throw ZipError.destination }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var remaining = member.size
            let crc = try archive.extract(entry, bufferSize: 65536) { data in
                try Task.checkCancellation()
                remaining -= Int64(data.count)
                guard remaining >= 0 else { throw ZipError.invalid }
                try file.write(contentsOf: data)
            }
            try file.close()
            guard remaining == 0, crc == member.crc else { throw ZipError.invalid }
        }
        guard updated.count == members.count else { throw ZipError.changed }
        guard matched else { throw ZipError.invalid }
        try Task.checkCancellation()
        return stage
    }
}
