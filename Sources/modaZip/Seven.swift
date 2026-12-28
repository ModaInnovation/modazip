import CSeven
import Foundation

private final class SevenSession {
    let handle: OpaquePointer

    init(password: ArchivePassword?) throws {
        let bundle = Bundle(for: SevenSession.self)
        let directory = bundle.bundleURL.pathExtension == "xctest"
            ? bundle.bundleURL.deletingLastPathComponent() : bundle.executableURL?.deletingLastPathComponent()
        guard let tool = directory?.appendingPathComponent("modaZipSeven") else { throw ZipError.unsupported }
        let cancel: SevenCancel = { Task.isCancelled }
        var handle: OpaquePointer?
        if let password {
            try password.withCString { handle = sevenCreate(tool.path, $0, cancel) }
        } else {
            handle = sevenCreate(tool.path, nil, cancel)
        }
        if handle == nil { try Task.checkCancellation() }
        guard let handle else { throw ZipError.invalid }
        self.handle = handle
    }

    deinit { sevenFree(handle) }
}

// SDK 按索引请求单个文件，路径解析和独占创建全部由应用完成。描述符交给 SDK 关闭。
private final class SevenFiles {
    private let open: (Int) throws -> Int32
    private var failure: Error?

    init(_ open: @escaping (Int) throws -> Int32) { self.open = open }

    static let callback: SevenFile = { context, index in
        let files = Unmanaged<SevenFiles>.fromOpaque(context!).takeUnretainedValue()
        do {
            try Task.checkCancellation()
            return try files.open(Int(index))
        } catch {
            files.failure = error
            return -1
        }
    }

    var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    func check() throws {
        try Task.checkCancellation()
        if let failure { throw failure }
    }

    func perform(_ operation: (SevenFile, UnsafeMutableRawPointer) -> Bool) throws {
        let success = operation(Self.callback, context)
        try check()
        guard success else { throw ZipError.invalid }
    }
}

func writeSeven(_ files: [Source], to url: URL, password: ArchivePassword?, hideNames: Bool) throws {
    if password != nil && !hideNames && !files.contains(where: { $0.size > 0 }) { throw ZipError.noSevenData }
    let session = try SevenSession(password: password)
    for file in files {
        try Task.checkCancellation()
        guard sevenAdd(session.handle, file.path, UInt64(file.size), file.directory) else { throw ZipError.invalid }
    }
    let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
    guard fd >= 0 else { throw ZipError.destination }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    let sources = SevenFiles { index in
        guard files.indices.contains(index), !files[index].directory else { throw ZipError.invalid }
        var descriptor: Int32 = -1
        do {
            try files[index].withValidatedFile(beside: url) { descriptor = dup($0.fileDescriptor) }
        } catch {
            if descriptor >= 0 { close(descriptor) }
            throw error
        }
        guard descriptor >= 0 else { throw ZipError.changed }
        return descriptor
    }
    try sources.perform { sevenWrite(session.handle, fd, hideNames, $0, $1) }
    try output.close()
    // SDK 可以重排条目，也会跳过空文件的读取。压缩结束后逐项复核源文件身份。
    for file in files {
        try Task.checkCancellation()
        try file.withValidatedFile(beside: url) { _ in }
    }
}

enum SevenInput {
    case single(ArchiveInput), volumes(SevenVolumes)

    func verify() throws {
        switch self {
        case .single(let file): try file.verify(file.info)
        case .volumes(let group): try group.verify()
        }
    }
}

final class SevenReader {
    private let session: SevenSession
    private let input: SevenInput
    private let volumes: SevenFiles?
    private let encrypted: Bool
    let members: [Member]
    let namesHidden: Bool

    init(_ input: SevenInput, password: ArchivePassword?) throws {
        self.input = input
        self.encrypted = password != nil
        session = try SevenSession(password: password)
        let handle = session.handle
        let opened: Bool
        switch input {
        case .single(let file):
            volumes = nil
            opened = sevenOpen(handle, file.file.fileDescriptor)
        case .volumes(let group):
            try group.verify()
            let files = SevenFiles(group.descriptor)
            volumes = files
            let sizes = group.sizes
            opened = sevenOpenVolumes(handle, sizes, UInt32(sizes.count), SevenFiles.callback, files.context)
            try files.check()
        }
        try Task.checkCancellation()
        namesHidden = sevenHidden(handle)
        if namesHidden && password == nil { throw ZipError.passwordRequired }
        guard opened else {
            if namesHidden { throw ZipError.wrongPassword }
            throw volumes == nil ? ZipError.invalid : ZipError.volumeData
        }
        let count = sevenCount(handle)
        guard count <= Paths.maxCount else { throw ZipError.limit }
        var catalog = ArchiveCatalog()
        for index in 0..<count {
            try Task.checkCancellation()
            var path: UnsafePointer<CChar>?
            var size: UInt64 = 0
            var directory = false
            var encrypted = false
            var crc: UInt32 = 0
            guard sevenItem(handle, index, &path, &size, &directory, &encrypted, &crc),
                  let path, let name = String(validatingCString: path) else { throw ZipError.invalid }
            guard size <= Paths.maxBytes else { throw ZipError.limit }
            if size > 0 && encrypted != self.encrypted {
                throw encrypted ? ZipError.passwordRequired : ZipError.encrypted
            }
            _ = try catalog.add(name, directory: directory, size: Int64(size), crc: crc)
        }
        members = catalog.members
        try input.verify()
    }

    func verify(all: Bool) throws {
        var indices = members.indices.filter { members[$0].size > 0 }.map(UInt32.init)
        if indices.isEmpty {
            guard namesHidden || !encrypted else { throw ZipError.invalid }
            return
        }
        if !all { indices = [indices[0]] }
        let success = sevenExtract(session.handle, indices, UInt32(indices.count), nil, nil)
        try Task.checkCancellation()
        try volumes?.check()
        try input.verify()
        guard success else {
            if encrypted && !namesHidden { throw ZipError.wrongPassword }
            throw volumes == nil ? ZipError.invalid : ZipError.volumeData
        }
    }

    func extract(_ selection: Set<String>, into stage: Staging) throws {
        var matched = false
        var indices = [UInt32]()
        for (index, member) in members.enumerated() where member.isSelected(by: selection) {
            try Task.checkCancellation()
            matched = true
            if member.size == 0 {
                if let fd = try stage.create(member) { close(fd) }
            } else {
                indices.append(UInt32(index))
            }
        }
        guard matched else { throw ZipError.invalid }
        if !indices.isEmpty {
            let selected = Set(indices)
            let targets = SevenFiles { [members] index in
                guard selected.contains(UInt32(index)), let fd = try stage.create(members[index]) else {
                    throw ZipError.invalid
                }
                return fd
            }
            do {
                try targets.perform { sevenExtract(session.handle, indices, UInt32(indices.count), $0, $1) }
            } catch {
                try volumes?.check()
                throw error
            }
            for index in indices {
                try Task.checkCancellation()
                let member = members[Int(index)]
                let target = stage.root.appendingPathComponent(member.path)
                guard try ArchiveInput(target).info.st_size == member.size else { throw ZipError.invalid }
            }
        }
        try input.verify()
        try Task.checkCancellation()
    }
}
