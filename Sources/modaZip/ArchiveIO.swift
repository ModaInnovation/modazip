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

// 同卷暂存，成功后一次性提交。即使目标在处理期间出现，也不能覆盖。
func staged<T>(at destination: URL, write: (URL) throws -> T) throws -> T {
    let manager = FileManager.default
    let parent = try physicalParent(of: destination)
    let scratch = parent.appendingPathComponent(".modaZip-\(UUID())")
    guard mkdir(scratch.path, 0o700) == 0 else { throw ZipError.destination }
    defer { try? manager.removeItem(at: scratch) }
    let payload = scratch.appendingPathComponent("payload")
    let result = try write(payload)
    try Task.checkCancellation()
    let target = parent.appendingPathComponent(destination.lastPathComponent)
    guard renamex_np(payload.path, target.path, UInt32(RENAME_EXCL)) == 0 else { throw ZipError.destination }
    return result
}

struct Member: Identifiable, Equatable, Sendable {
    let path: String
    let directory: Bool
    let size: Int64
    let crc: UInt32
    var id: String { path }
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
    private static func entryCount(_ url: URL) throws -> Int {
        let fd = open(url.path, O_NONBLOCK | O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw ZipError.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ZipError.invalid }
        let length = try file.seekToEnd()
        guard length <= Paths.maxBytes else { throw ZipError.limit }
        try file.seek(toOffset: length - min(length, 65535 + 22))
        let bytes = try file.read(upToCount: 65535 + 22) ?? Data()
        guard let start = bytes.range(of: Data([0x50, 0x4b, 5, 6]), options: .backwards)?.lowerBound,
              start + 22 <= bytes.count else { throw ZipError.invalid }
        func number(_ offset: Int) -> Int {
            Int(bytes[start + offset]) | Int(bytes[start + offset + 1]) << 8
        }
        guard start + 22 + number(20) == bytes.count, number(4) == 0, number(6) == 0,
              number(8) == number(10) else { throw ZipError.invalid }
        guard number(10) <= Paths.maxCount else { throw ZipError.limit }
        return number(10)
    }

    private static func read(_ url: URL, visit: (Archive, Entry, Member) throws -> Void) throws -> [Member] {
        let count = try entryCount(url)
        let archive = try Archive(url: url, accessMode: .read)
        var paths = Paths()
        var result = [Member]()
        var remaining = Paths.maxBytes
        for entry in archive {
            try Task.checkCancellation()
            guard entry.type != .symlink else { throw ZipError.unsafePath(entry.path) }
            let directory = entry.type == .directory
            let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            try paths.add(path, directory: directory)
            guard entry.uncompressedSize <= remaining, entry.compressedSize <= Paths.maxBytes else { throw ZipError.limit }
            guard !directory || entry.uncompressedSize == 0 else { throw ZipError.invalid }
            let member = Member(path: path, directory: directory, size: Int64(entry.uncompressedSize), crc: entry.checksum)
            remaining -= member.size
            result.append(member)
            try visit(archive, entry, member)
        }
        guard result.count == count else { throw ZipError.invalid }
        return result
    }

    func extract(_ selection: Set<String>, to destination: URL) throws {
        let wanted = Set(members.filter { item in
            if selection.contains(item.path) { return true }
            return item.path.indices.contains { item.path[$0] == "/" && selection.contains(String(item.path[..<$0])) }
        }.map(\.path))
        guard !wanted.isEmpty else { throw ZipError.invalid }
        try staged(at: destination) { root in
            let updated = try Self.read(url) { archive, entry, member in
                guard wanted.contains(member.path) else { return }
                let target = root.appendingPathComponent(member.path)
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
            guard updated == members else { throw ZipError.changed }
        }
    }
}
