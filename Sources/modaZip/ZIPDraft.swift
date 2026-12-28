import Foundation

// 打开时固定文件版本和物理父目录，另存为也要检查来源。
struct ZIPOrigin: Sendable {
    let parent: Staging.Parent
    let info: stat

    init(_ url: URL, expected: stat? = nil) throws {
        parent = try Staging.Parent(of: url)
        let input = try ArchiveInput(url)
        if let expected { try input.verifyContent(expected) }
        info = input.info
    }

    @discardableResult
    func validate(_ url: URL) throws -> ArchiveInput {
        try parent.validate(url)
        let input = try ArchiveInput(url)
        try input.verifyContent(info)
        try input.verify(info)
        return input
    }
}

struct ZIPDraft: Sendable {
    struct Item: Identifiable, Sendable {
        let id = UUID()
        let original: Member?
        var path: String
        var input: Source?
        var removed = false
        var directory: Bool { original?.directory == true }
        var renamed: Bool {
            guard let original else { return false }
            return !path.utf8.elementsEqual(original.path.utf8)
        }
        var changed: Bool { removed || input != nil || renamed }
    }

    let zip: ArchiveFile
    private(set) var items: [Item]
    private var emptyFolders = [String]()
    var dirty: Bool { items.contains(where: \.changed) }

    init(_ zip: ArchiveFile) {
        self.zip = zip
        items = zip.members.map { Item(original: $0, path: $0.path) }
    }

    enum Change {
        case add(URL, String), rename(UUID, String), replace(UUID, URL), remove(UUID), undo(UUID)
    }

    // 输入法可能给出等价但字节不同的目录名。逐层复用现有目录的拼法，保留用户输入的叶子名。
    private func targetPath(_ path: String) throws -> String {
        let slash = UInt8(ascii: "/")
        guard path.utf8.contains(slash) else { return path }
        var validation = Paths()
        try validation.add(path, directory: false)
        var parts = path.utf8.split(separator: slash).map { String(decoding: $0, as: UTF8.self) }
        func match(_ stored: String, directory: Bool) -> Bool {
            let known = stored.utf8.split(separator: slash)
            let depth = min(parts.count - 1, directory ? known.count : known.count - 1)
            for index in 0..<depth {
                let name = String(decoding: known[index], as: UTF8.self)
                guard name == parts[index] else { return false }
                parts[index] = name
            }
            return depth == parts.count - 1
        }
        for item in items where !item.removed {
            if match(item.path, directory: item.directory) { return parts.joined(separator: "/") }
        }
        for folder in emptyFolders {
            if match(folder, directory: true) { break }
        }
        return parts.joined(separator: "/")
    }

    // 在副本上验证整个目标清单。重名、路径或大小错误时保留上一次修改。
    mutating func apply(_ change: Change) throws {
        var next = items
        func index(_ id: UUID) throws -> Int {
            guard let index = items.firstIndex(where: { $0.id == id && !$0.directory }) else { throw ZipError.invalid }
            return index
        }
        switch change {
        case .add(let url, let requested):
            let path = try targetPath(requested)
            next.append(Item(original: nil, path: path, input: try Source.editInput(url, path: path)))
        case .rename(let id, let requested):
            let i = try index(id)
            let path = try targetPath(requested)
            if let input = next[i].input {
                next[i].input = input.renamed(path)
            }
            next[i].path = path
        case .replace(let id, let url):
            let i = try index(id)
            next[i].input = try Source.editInput(url, path: items[i].path)
        case .remove(let id):
            let i = try index(id)
            if items[i].original == nil { next.remove(at: i) }
            else { next[i].removed = true }
        case .undo(let id):
            let i = try index(id)
            if let original = items[i].original {
                next[i].path = original.path
                next[i].removed = false
                next[i].input = nil
            } else {
                next.remove(at: i)
            }
        }
        var catalog = ArchiveCatalog()
        for item in next where !item.removed {
            _ = try catalog.add(item.path, directory: item.directory,
                                size: item.input?.size ?? item.original?.size ?? 0, crc: nil, zipName: .unicode(item.path))
        }
        // 删除或移动最后一个文件时，把原来的隐式父目录保留为空目录。
        var folders = Set<String>()
        for item in next {
            guard let original = item.original, item.removed || item.renamed,
                  let slash = original.path.lastIndex(of: "/") else { continue }
            folders.insert(String(original.path[..<slash]))
        }
        var empty = [String]()
        for path in folders.sorted(by: >) where !catalog.containsFolder(path) {
            _ = try catalog.add(path, directory: true, size: 0, crc: nil, zipName: .unicode(path))
            empty.append(path)
        }
        emptyFolders = empty
        items = next
    }

    func save(as copy: URL? = nil) throws -> ArchiveFile {
        try Task.checkCancellation()
        guard let origin = zip.zipOrigin, dirty else { throw ZipError.invalid }
        let original = try origin.validate(zip.url)
        try original.checkEditableZIP()
        let destination = copy ?? zip.url
        let stage = try Staging(beside: destination, parent: copy == nil ? origin.parent : nil)
        let output = try stage.createZIPPayload()
        let expected = try rewrite(to: output)
        try output.synchronize()
        let candidate = try ArchiveInput(stage.root, followParents: false)
        var written = stat()
        guard fstat(output.fileDescriptor, &written) == 0 else { throw ZipError.destination }
        try candidate.verify(written)
        var verified = try ArchiveFile(stage.root, password: zip.password, verifyAll: true)
        guard verified.members.elementsEqual(expected, by: { actual, planned in
            actual == planned && actual.path.utf8.elementsEqual(planned.path.utf8)
        }) else { throw ZipError.invalid }
        for item in items where !item.removed {
            try Task.checkCancellation()
            try item.input?.withValidatedFile(beside: stage.root) { _ in }
        }
        try candidate.verify(candidate.info)
        try origin.validate(zip.url)
        if let copy {
            try stage.publish(stage.root, to: copy, expected: candidate)
            try verified.published(at: copy)
        } else {
            guard flock(original.file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw ZipError.changed }
            try stage.replace(destination, original: original, candidate: candidate) {
                try verified.published(at: destination)
            }
        }
        return verified
    }

    private func rewrite(to output: FileHandle) throws -> [Member] {
        if zip.password != nil && !items.contains(where: { !$0.directory && !$0.removed }) {
            throw ZipError.filesRequired
        }
        // 只让写入器打开刚刚独占创建的文件，避免按已变化的父路径创建或覆盖文件。
        let writer = try ZIPStream(URL(fileURLWithPath: "/dev/fd/\(output.fileDescriptor)"), password: zip.password)
        var expected = [Member]()
        var index = 0
        // 原有条目的顺序固定。删除和替换也先读完原内容，损坏时禁止写回。
        try zip.visitMembers { member, read in
            let item = items[index]
            index += 1
            if item.removed || item.input != nil {
                try read { _ in try Task.checkCancellation() }
                if !item.removed, let input = item.input { expected.append(try writer.append(input)) }
            } else {
                expected.append(try writer.append(path: item.path, directory: member.directory,
                                                  size: member.size, read: read))
            }
        }
        for item in items.dropFirst(index) {
            guard let input = item.input else { throw ZipError.invalid }
            expected.append(try writer.append(input))
        }
        for path in emptyFolders {
            expected.append(try writer.append(path: path, directory: true, size: 0) { _ in })
        }
        try writer.finish()
        return expected
    }
}

private extension ArchiveInput {
    // 重建 ZIP 会丢失注释或条目以外的数据。只接受布局完整、连续的普通 ZIP 记录。
    func checkEditableZIP() throws {
        guard info.st_size >= 22 else { throw ZipError.invalid }
        let tail = try bytes(at: info.st_size - 22, count: 22)
        guard tail.dword(0) == 0x06054b50, tail.word(20) == 0 else { throw ZipError.editUnsupported }
        let (count, directory) = try ArchiveFile.centralDirectory(self)
        let start = try directory.offset()
        var blocks = [(offset: Int64, end: Int64)]()
        for _ in 0..<count {
            try Task.checkCancellation()
            guard let header = try directory.read(upToCount: 46), header.count == 46,
                  header.dword(0) == 0x02014b50 else { throw ZipError.invalid }
            guard header.word(32) == 0 else { throw ZipError.editUnsupported }
            let offset = Int64(header.dword(42))
            let local = try bytes(at: offset, count: 30)
            guard local.dword(0) == 0x04034b50, local.word(6) == header.word(8),
                  local.word(8) == header.word(10) else { throw ZipError.invalid }
            var end = offset + 30 + Int64(local.word(26) + local.word(28)) + Int64(header.dword(20))
            if header.word(8) & 8 != 0 {
                let descriptor = try bytes(at: end, count: 16)
                let skip = descriptor.dword(0) == 0x08074b50 ? 4 : 0
                guard descriptor[skip..<(skip + 12)] == header[16..<28] else { throw ZipError.editUnsupported }
                end += Int64(skip + 12)
            }
            blocks.append((offset, end))
            try directory.seek(toOffset: directory.offset() + UInt64(header.word(28) + header.word(30)))
        }
        var cursor: Int64 = 0
        for block in blocks.sorted(by: { $0.offset < $1.offset }) {
            guard block.offset == cursor else { throw ZipError.editUnsupported }
            cursor = block.end
        }
        guard cursor == start, try directory.offset() == info.st_size - 22 else { throw ZipError.editUnsupported }
    }
}
