import Foundation
import ModaAppCore
@_exported import ModaZipCore
import Synchronization
import ZIPFoundation

extension ZipError: LocalizedError {
    public var errorDescription: String? {
        localizedMessage(isChinese: ModaLocale.shared.language == .chinese)
    }
}

extension ZIPNameEncoding {
    var title: String {
        title(isChinese: ModaLocale.shared.language == .chinese)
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

    static func centralDirectory(_ input: ArchiveInput) throws -> (count: Int, file: FileHandle) {
        try ZIPArchiveReader.centralDirectory(input)
    }

    private static func read(_ url: URL, native: NativeArchive?, password: ArchivePassword?,
                             encoding: ZIPNameEncoding, expected: stat? = nil,
                             offerGBK: Bool = false,
                             visit: MemberVisitor) throws -> (members: [Member], unmarkedZIP: stat?, encoding: ZIPNameEncoding) {
        if let native { return (try native.read(password: password, visit: visit), nil, encoding) }
        return try ZIPArchiveReader.readPlainZIP(url, encoding: encoding, expected: expected, offerGBK: offerGBK, visit: visit)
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
