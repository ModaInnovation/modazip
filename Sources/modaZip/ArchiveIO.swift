import Foundation
import ModaAppCore
import Synchronization
import ZIPFoundation

enum ZipError: LocalizedError, Equatable {
    case unsafePath(String), limit, changed, invalid, destination, ignore
    case nameEncoding(ZIPNameEncoding)
    case editUnsupported, recovery(String)
    case encrypted, multipart, unsupported, legacySolid, missingRARChecksum, redirection
    case passwordRequired, wrongPassword, passwordFormat, filesRequired, noSevenData
    case missingVolume(String), shortVolume(String, String?), volumeGroup, volumeData, volumeLimit, volumeSize

    var errorDescription: String? {
        switch self {
        case .unsafePath(let path):
            tr("路径不安全、重名或包含链接：\(path)", "Unsafe path, collision or link: \(path)")
        case .limit:
            tr("最多扫描 20,000 项，文件内容和压缩包各限 2 GiB。", "Limit: 20,000 items, 2 GiB of content and a 2 GiB archive.")
        case .changed:
            tr("文件已更改或无法读取，请重新选择。", "A file changed or is unreadable. Select it again.")
        case .editUnsupported:
            tr("无法保留此 ZIP 的附加内容，请使用原工具编辑。", "This ZIP contains additional data. Edit it with the original tool to preserve it.")
        case .recovery(let path):
            tr("保存时文件再次被更改。已保留冲突文件：\(path)", "The file changed again during save. Conflicting file preserved at \(path)")
        case .invalid:
            tr("压缩包损坏或压缩方式不受支持。", "Damaged archive or unsupported compression method.")
        case .nameEncoding(let encoding):
            tr("部分文件名无法用\(encoding.title)读取。请尝试其他文件名编码。",
               "Some file names can’t be read using \(encoding.title). Try another file name encoding.")
        case .encrypted:
            tr("暂不支持此加密方式。请选择使用同一密码的 AES-256 ZIP 或 7z 压缩包。",
               "Unsupported encryption. Choose an AES-256 ZIP or 7z archive with one password.")
        case .passwordRequired:
            tr("请输入压缩包密码。", "Enter the archive password.")
        case .wrongPassword:
            tr("密码错误或文件已损坏，请重试。", "Incorrect password or damaged file. Try again.")
        case .passwordFormat:
            tr("请输入 1 至 128 个 UTF-8 字节的密码，不能包含空字符。", "Use 1–128 UTF-8 bytes without null characters.")
        case .filesRequired:
            tr("请至少选择一个文件进行加密。", "Select at least one file to encrypt.")
        case .noSevenData:
            tr("请选择至少一个非空文件，或开启文件名加密。", "Select a nonempty file or encrypt file names.")
        case .multipart:
            tr("仅支持 7z 分卷，请选择单卷 ZIP 或 RAR。", "Only 7z volumes are supported. Choose a single-volume ZIP or RAR.")
        case .volumeGroup:
            tr("请选择同一文件夹中同组且编号连续的 7z 分卷。", "Choose consecutive volumes of one 7z archive in the same folder.")
        case .missingVolume(let name):
            tr("缺少分卷「\(name)」，请将它放回同一文件夹。", "Missing volume “\(name)”. Put it in the same folder.")
        case .shortVolume(let name, let next):
            if let next {
                tr("分卷不完整，请检查「\(name)」是否被截断，或是否缺少「\(next)」。",
                   "Incomplete set. Check for a truncated “\(name)” or missing “\(next)”.")
            } else {
                tr("分卷「\(name)」为空，请重新获取。", "Volume “\(name)” is empty. Replace it and try again.")
            }
        case .volumeData:
            tr("7z 分卷已损坏、混入其他压缩包的分卷或压缩方式不受支持。",
               "Damaged or mismatched 7z volumes, or unsupported compression method.")
        case .volumeLimit:
            tr("最多支持 4096 卷。创建时请增大每卷容量。", "Up to 4,096 volumes are supported. Increase the volume size when creating.")
        case .volumeSize:
            tr("请输入整数，每卷容量为 1 KiB 至 2 GiB。", "Enter a whole number from 1 KiB to 2 GiB.")
        case .unsupported:
            tr("请选择 ZIP、7z、RAR、TAR、Gzip 或 7z 分卷。", "Choose a ZIP, 7z, RAR, TAR, Gzip or numbered 7z volume.")
        case .legacySolid:
            tr("暂不支持旧版固实 RAR，请使用 RAR5 或非固实包。", "Legacy solid RAR archives are unsupported. Use RAR5 or a non-solid archive.")
        case .missingRARChecksum:
            tr("无法打开此 RAR5 压缩包。每个文件都需要 CRC32 校验值，仅有 BLAKE2sp 时无法验证。",
               "Cannot open this RAR5 archive. Each file needs a CRC32 checksum. BLAKE2sp alone is unsupported.")
        case .redirection:
            tr("压缩包包含链接或文件重定向，无法安全解压。", "This archive contains links or file redirections and cannot be safely extracted.")
        case .destination:
            tr("请选用新的名称和可写的位置。", "Choose a new name in a writable location.")
        case .ignore:
            tr("无法读取 .gitignore 规则，请检查 Git 是否可用。", "Could not evaluate .gitignore. Check that Git is available.")
        }
    }
}

private struct ZIPNameCollision: Error {}

struct ZIPNameSource: Equatable {
    let bytes: Data
    let guessed: Bool

    static func unicode(_ path: String) -> Self {
        Self(bytes: Data(path.utf8), guessed: false)
    }

    // ASCII 父目录不依赖编码，即使同一条目中的其他部分需要猜码。
    func components() -> [ZIPNameSource] {
        bytes.split(separator: UInt8(ascii: "/"), maxSplits: 48).map { part in
            ZIPNameSource(bytes: Data(part), guessed: guessed && part.contains { $0 >= 128 })
        }
    }
}

struct Paths {
    static let maxCount = 20_000
    static let maxBytes: Int64 = 2 << 30
    private var names = Set<String>()
    fileprivate var prefixes = [String: (path: String, source: ZIPNameSource?)]()

    mutating func add(_ path: String, directory: Bool, zipName: ZIPNameSource? = nil) throws {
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

    // 完整包和分卷共用首次打开的父目录。路径相同也可能已经换成另一个目录。
    struct Parent: Sendable {
        let url: URL
        private let handle: FileHandle
        var fd: Int32 { handle.fileDescriptor }

        init(of destination: URL) throws {
            url = try physicalParent(of: destination)
            let fd = open(url.path, O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw ZipError.destination }
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }

        func validate(_ destination: URL) throws {
            let current = try physicalParent(of: destination)
            guard current.path == url.path, Staging.matches(handle, at: current.path) else {
                throw ZipError.destination
            }
        }
    }

    private static func matches(_ handle: FileHandle, at path: String, relativeTo fd: Int32 = AT_FDCWD) -> Bool {
        var original = stat(), current = stat()
        return fstat(handle.fileDescriptor, &original) == 0 &&
            fstatat(fd, path, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
            original.st_dev == current.st_dev && original.st_ino == current.st_ino
    }

    let parent: Parent
    private let directory: URL
    private let handle: FileHandle
    private let keepForRecovery = Mutex(false)
    let root: URL

    init(beside destination: URL, parent: Parent? = nil) throws {
        try parent?.validate(destination)
        let parent = try parent ?? Parent(of: destination)
        let name = Self.prefix + UUID().uuidString
        guard mkdirat(parent.fd, name, 0o700) == 0 else { throw ZipError.destination }
        let fd = openat(parent.fd, name, O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            unlinkat(parent.fd, name, AT_REMOVEDIR)
            throw ZipError.destination
        }
        self.parent = parent
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        directory = parent.url.appendingPathComponent(name, isDirectory: true)
        root = directory.appendingPathComponent(Self.payload)
    }

    deinit {
        // 父目录被移走时仍能清理自己的暂存，且不碰同路径下的替代目录。
        let name = directory.lastPathComponent
        guard !keepForRecovery.withLock({ $0 }), Self.matches(handle, at: name, relativeTo: parent.fd) else { return }
        removefileat(parent.fd, name, nil, removefile_flags_t(REMOVEFILE_RECURSIVE))
    }

    func create(_ member: Member) throws -> Int32? {
        let target = root.appendingPathComponent(member.path)
        let folder = member.directory ? target : target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard !member.directory else { return nil }
        let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
        guard fd >= 0 else { throw ZipError.destination }
        return fd
    }

    func createZIPPayload() throws -> FileHandle {
        let fd = openat(handle.fileDescriptor, Self.payload, O_EXCL | O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ZipError.destination }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func publish(_ source: URL, to destination: URL, expected: ArchiveInput? = nil) throws {
        try parent.validate(destination)
        let prefix = directory.pathComponents
        guard source.pathComponents.starts(with: prefix),
              Self.matches(handle, at: directory.lastPathComponent, relativeTo: parent.fd) else { throw ZipError.destination }
        let relative = source.pathComponents.dropFirst(prefix.count).joined(separator: "/")
        if let expected {
            guard Self.matches(expected.file, at: relative, relativeTo: handle.fileDescriptor) else { throw ZipError.changed }
            try expected.verify(expected.info)
        }
        try Task.checkCancellation()
        guard renameatx_np(handle.fileDescriptor, relative, parent.fd, destination.lastPathComponent,
                           UInt32(RENAME_EXCL)) == 0 else { throw ZipError.destination }
    }

    // 交换后核实移入暂存的确是原件。若校验与交换之间发生替换，换回外部文件。
    func replace(_ destination: URL, original: ArchiveInput, candidate: ArchiveInput,
                 finish: () throws -> Void) throws {
        let fd = handle.fileDescriptor
        let name = destination.lastPathComponent
        func swap() -> Bool {
            renameatx_np(fd, Self.payload, parent.fd, name, UInt32(RENAME_SWAP)) == 0
        }
        try parent.validate(destination)
        guard Self.matches(handle, at: directory.lastPathComponent, relativeTo: parent.fd),
              Self.matches(candidate.file, at: Self.payload, relativeTo: fd),
              Self.matches(original.file, at: name, relativeTo: parent.fd) else { throw ZipError.changed }
        try candidate.verify(candidate.info)
        try original.verify(original.info)
        try Task.checkCancellation()
        guard swap() else { throw ZipError.destination }
        var installed = stat()
        do {
            var displaced = stat()
            guard fstat(candidate.file.fileDescriptor, &installed) == 0,
                  ArchiveInput.sameContent(installed, candidate.info),
                  fstatat(fd, Self.payload, &displaced, AT_SYMLINK_NOFOLLOW) == 0,
                  ArchiveInput.sameContent(displaced, original.info) else { throw ZipError.changed }
            try parent.validate(destination)
            try finish()
            try original.verify(displaced)
            try candidate.verify(installed)
        } catch {
            guard ArchiveInput.sameContent(installed, candidate.info),
                  (try? candidate.verify(installed)) != nil,
                  Self.matches(candidate.file, at: name, relativeTo: parent.fd), swap(),
                  Self.matches(candidate.file, at: Self.payload, relativeTo: fd) else {
                keepForRecovery.withLock { $0 = true }
                throw ZipError.recovery(root.path)
            }
            throw error
        }
    }
}

// 同卷暂存，成功后一次性提交。即使目标在处理期间出现，也不能覆盖。
func staged<T>(at destination: URL, parent: Staging.Parent? = nil, write: (URL) throws -> T) throws -> T {
    let stage = try Staging(beside: destination, parent: parent)
    let result = try write(stage.root)
    try stage.publish(stage.root, to: destination)
    return result
}

struct Member: Identifiable, Equatable, Sendable {
    let path: String
    let directory: Bool
    let size: Int64
    let crc: UInt32?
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

extension Data {
    func word(_ offset: Int) -> Int {
        Int(self[offset]) | Int(self[offset + 1]) << 8
    }

    func dword(_ offset: Int) -> UInt32 {
        UInt32(word(offset)) | UInt32(word(offset + 2)) << 16
    }
}

// 两种引擎按顺序交出条目。只有选中条目才向暂存文件写入数据。
typealias MemberVisitor = (Member, (_ consume: (Data) throws -> Void) throws -> Void) throws -> Void

struct ArchiveCatalog {
    private var paths = Paths()
    private var remaining = Paths.maxBytes
    private(set) var members = [Member]()

    func containsFolder(_ path: String) -> Bool {
        paths.prefixes[path.lowercased()]?.path.utf8.elementsEqual((path + "/").utf8) == true
    }

    mutating func add(_ name: String, directory: Bool, size: Int64, crc: UInt32?,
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

struct ArchiveFile: Sendable {
    private(set) var url: URL
    let members: [Member]
    private(set) var nameEncoding: ZIPNameEncoding?
    private var zipInfo: stat?
    private(set) var zipOrigin: ZIPOrigin?
    private var native: NativeArchive?
    private var volumes: SevenVolumes?
    var extractionName: String {
        let base = volumes?.base ?? url
        let stripped = base.deletingPathExtension()
        let ext = base.pathExtension.lowercased()
        if (ext == "gz" || ext == "gzip") && stripped.pathExtension.lowercased() == "tar" {
            return stripped.deletingPathExtension().lastPathComponent
        }
        return stripped.lastPathComponent
    }
    let password: ArchivePassword?
    private(set) var namesHidden = false

    mutating func published(at destination: URL) throws {
        try native?.published(at: destination)
        if let zipOrigin {
            self.zipOrigin = try ZIPOrigin(destination, expected: zipOrigin.info)
        }
        volumes?.moved(to: destination)
        url = volumes?.first ?? destination
    }

    init(_ url: URL, password: ArchivePassword? = nil, verifyAll: Bool = false,
         volumes snapshot: SevenVolumes? = nil, encoding: ZIPNameEncoding = .automatic,
         offerGBK: Bool = false) throws {
        self.password = password
        if SevenVolumes.matches(url) {
            let group = try snapshot ?? SevenVolumes(url)
            self.url = group.first
            volumes = group
            let reader = try SevenReader(.volumes(group), password: password)
            try reader.verify(all: true)
            members = reader.members
            namesHidden = reader.namesHidden
            return
        }
        self.url = url
        if ArchiveFormat.isVolume(url) { throw ZipError.multipart }
        let reader = try NativeArchive(url)
        native = reader
        if let reader, reader.isSevenZip, let password {
            let seven = try SevenReader(.single(reader.checkedInput()), password: password)
            try seven.verify(all: verifyAll)
            members = seven.members
            namesHidden = seven.namesHidden
            return
        }
        if reader?.usesAES == true {
            guard password != nil else { throw ZipError.passwordRequired }
        } else if password != nil {
            throw ZipError.changed
        }
        let probe = reader?.passwordProbe
        if reader == nil || reader?.usesAES == true { zipOrigin = try ZIPOrigin(url) }
        let listing = try Self.read(url, native: reader, password: password, encoding: encoding,
                                    expected: zipOrigin?.info, offerGBK: offerGBK && !verifyAll) { member, read in
            if !member.directory && (verifyAll || member.path == probe) {
                try read { _ in try Task.checkCancellation() }
            }
        }
        try zipOrigin?.validate(url)
        members = listing.members
        zipInfo = listing.unmarkedZIP
        nameEncoding = zipInfo == nil ? nil : listing.encoding
    }

    func verifyZIPSource() throws {
        guard let zipInfo else { throw ZipError.changed }
        try ArchiveInput(url).verifyContent(zipInfo)
    }

    func changingEncoding(to encoding: ZIPNameEncoding) throws -> ArchiveFile {
        try verifyZIPSource()
        let updated = try ArchiveFile(url, encoding: encoding)
        try verifyZIPSource()
        return updated
    }

    // ZIPFoundation 在加密或损坏的条目处可能结束迭代。核对末尾目录记录，避免展示残缺清单。
    static func centralDirectory(_ input: ArchiveInput) throws -> (count: Int, file: FileHandle) {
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

    private static func read(_ url: URL, native: NativeArchive?, password: ArchivePassword?,
                             encoding: ZIPNameEncoding, expected: stat? = nil,
                             offerGBK: Bool = false,
                             visit: MemberVisitor) throws -> (members: [Member], unmarkedZIP: stat?, encoding: ZIPNameEncoding) {
        if let native { return (try native.read(password: password, visit: visit), nil, encoding) }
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
                    return try read(url, native: nil, password: nil, encoding: .gbk, expected: input.info) { _, _ in }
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

    func extract(_ selection: Set<String>, to destination: URL) throws {
        let stage = try prepare(selection, beside: destination)
        try stage.publish(stage.root, to: destination)
    }

    private func sevenInput() throws -> SevenInput? {
        if let volumes { return .volumes(volumes) }
        if let native, native.isSevenZip, password != nil { return .single(try native.checkedInput()) }
        return nil
    }

    func prepare(_ selection: Set<String>, beside destination: URL) throws -> Staging {
        try Task.checkCancellation()
        guard !selection.isEmpty else { throw ZipError.invalid }
        let exactFile = selection.count == 1 && members.contains { !$0.directory && selection.contains($0.path) }
        let stage = try Staging(beside: destination)
        if let input = try sevenInput() {
            let seven = try SevenReader(input, password: password)
            guard seven.members == members, seven.namesHidden == namesHidden else { throw ZipError.changed }
            try seven.extract(selection, into: stage)
            return stage
        }
        var matched = false
        try visitMembers { member, read in
            guard exactFile ? selection.contains(member.path) : member.isSelected(by: selection) else { return }
            matched = true
            guard let fd = try stage.create(member) else { return }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var remaining = member.size
            try read { data in
                try Task.checkCancellation()
                remaining -= Int64(data.count)
                guard remaining >= 0 else { throw ZipError.invalid }
                try file.write(contentsOf: data)
            }
            try file.close()
            guard remaining == 0 else { throw ZipError.invalid }
        }
        guard matched else { throw ZipError.invalid }
        try Task.checkCancellation()
        return stage
    }

    func visitMembers(_ visit: MemberVisitor) throws {
        var index = 0
        let updated = try Self.read(url, native: native, password: password,
                                    encoding: nameEncoding ?? .automatic, expected: zipInfo) { member, read in
            guard index < members.count, members[index] == member else { throw ZipError.changed }
            index += 1
            try withoutActuallyEscaping(read) { try visit(member, $0) }
        }
        guard updated.members.count == members.count else { throw ZipError.changed }
    }
}
