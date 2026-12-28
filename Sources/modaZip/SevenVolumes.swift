import Foundation
import ZIPFoundation

struct SevenVolumes: Sendable {
    static let maxParts = 4096
    static let minimumSize: Int64 = 1024
    private(set) var base: URL
    private var parts: [stat] = []
    var sizes: [UInt64] { parts.map { UInt64($0.st_size) } }
    var first: URL { part(1) }

    static func matches(_ url: URL) -> Bool {
        !url.hasDirectoryPath && url.deletingPathExtension().pathExtension.lowercased() == "7z"
            && url.pathExtension.wholeMatch(of: /[0-9]{3,}/) != nil
    }

    private static func suffix(_ index: Int) -> String {
        String(format: "%03d", index)
    }

    static func entry(_ urls: [URL]) throws -> URL? {
        guard let first = urls.first(where: matches) else { return nil }
        let base = first.deletingPathExtension()
        var latest = first
        var highest = 0
        for url in urls {
            guard matches(url), url.deletingPathExtension() == base,
                  let index = Int(url.pathExtension), index > 0, suffix(index) == url.pathExtension else {
                throw ZipError.volumeGroup
            }
            guard index <= maxParts else { throw ZipError.volumeLimit }
            if index > highest {
                latest = url
                highest = index
            }
        }
        return latest
    }

    private func part(_ number: Int) -> URL { base.appendingPathExtension(Self.suffix(number)) }

    mutating func moved(to directory: URL) throws {
        let physical = try physicalParent(of: directory).appendingPathComponent(directory.lastPathComponent)
        base = physical.appendingPathComponent(base.lastPathComponent, isDirectory: false)
    }

    // 7-Zip 在原始 7z 字节流上连续切分。首部的下一段头偏移与长度给出整组精确长度。
    private static func archiveSize(_ header: Data) throws -> Int64 {
        guard header.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]),
              header[12..<32].crc32(checksum: 0) == header.dword(8) else { throw ZipError.volumeData }
        let length = 32 + Int64(header.dword(12)) + Int64(header.dword(20))
        guard header.dword(16) == 0, header.dword(24) == 0, length <= Paths.maxBytes else {
            throw ZipError.limit
        }
        return length
    }

    init(_ selected: URL) throws {
        guard try Self.entry([selected]) != nil, let requested = Int(selected.pathExtension) else {
            throw ZipError.volumeGroup
        }
        let filename = selected.deletingPathExtension().lastPathComponent
        base = try physicalParent(of: selected).appendingPathComponent(filename, isDirectory: false)
        var header = Data()
        var expected: Int64 = 32
        var total: Int64 = 0
        var shortPart: String?
        while total < expected {
            try Task.checkCancellation()
            let url = part(parts.count + 1)
            guard parts.count < Self.maxParts else { throw ZipError.volumeLimit }
            let file: ArchiveInput
            do {
                file = try Self.open(url)
            } catch ZipError.missingVolume(let missing) {
                if let shortPart, requested <= parts.count { throw ZipError.shortVolume(shortPart, missing) }
                throw ZipError.missingVolume(missing)
            }
            let size = file.info.st_size
            guard size > 0 else { throw ZipError.shortVolume(url.lastPathComponent, nil) }
            guard size <= Paths.maxBytes - total else { throw ZipError.limit }
            if header.count < 32 {
                header.append(try file.bytes(at: 0, count: min(Int(size), 32 - header.count)))
                if header.count == 32 { expected = try Self.archiveSize(header) }
            }
            if shortPart == nil, let initial = parts.first, size < initial.st_size { shortPart = url.lastPathComponent }
            total += size
            parts.append(file.info)
        }
        guard total == expected, requested <= parts.count else { throw ZipError.volumeGroup }
        try checkEnd()
    }

    private static func open(_ url: URL) throws -> ArchiveInput {
        let name = url.lastPathComponent
        guard name.utf8.count <= 255, url.path.utf8.count < Int(PATH_MAX) else { throw ZipError.unsafePath(name) }
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { throw ZipError.missingVolume(name) }
            throw ZipError.changed
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ZipError.unsafePath(name) }
        let input = try ArchiveInput(url, followParents: false)
        try input.verifyContent(info)
        return input
    }

    private func checked(_ index: Int) throws -> ArchiveInput {
        guard parts.indices.contains(index) else { throw ZipError.volumeGroup }
        let input = try Self.open(part(index + 1))
        try input.verifyContent(parts[index])
        return input
    }

    func descriptor(_ index: Int) throws -> Int32 {
        let input = try checked(index)
        let fd = dup(input.file.fileDescriptor)
        guard fd >= 0 else { throw ZipError.changed }
        return fd
    }

    func verify() throws {
        for index in parts.indices {
            try Task.checkCancellation()
            _ = try checked(index)
        }
        try checkEnd()
    }

    private func checkEnd() throws {
        var extra = stat()
        guard lstat(part(parts.count + 1).path, &extra) != 0, errno == ENOENT else {
            throw ZipError.volumeGroup
        }
    }

    static func split(_ archive: URL, into folder: URL, destination: URL, size: Int64) throws -> URL {
        guard (minimumSize...Paths.maxBytes).contains(size) else { throw ZipError.volumeSize }
        let input = try ArchiveInput(archive)
        let count = Int((input.info.st_size + size - 1) / size)
        guard (1...maxParts).contains(count) else { throw ZipError.volumeLimit }
        let name = destination.lastPathComponent
        let filename = destination.pathExtension.lowercased() == "7z" ? name : name + ".7z"
        let base = folder.appendingPathComponent(filename, isDirectory: false)
        let longest = base.appendingPathExtension(suffix(count))
        let published = try physicalParent(of: destination).appendingPathComponent(name)
            .appendingPathComponent(longest.lastPathComponent)
        guard longest.lastPathComponent.utf8.count <= 255, longest.path.utf8.count < Int(PATH_MAX),
              published.path.utf8.count < Int(PATH_MAX) else { throw ZipError.unsafePath(name) }
        guard mkdir(folder.path, 0o700) == 0 else { throw ZipError.destination }
        var offset: Int64 = 0
        for number in 1...count {
            try Task.checkCancellation()
            let path = base.appendingPathExtension(suffix(number))
            let fd = Darwin.open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
            guard fd >= 0 else { throw ZipError.destination }
            let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let end = min(input.info.st_size, offset + size)
            while offset < end {
                try Task.checkCancellation()
                let length = min(256 * 1024, Int(end - offset))
                try output.write(contentsOf: input.bytes(at: offset, count: length))
                offset += Int64(length)
            }
            try output.close()
        }
        try input.verify(input.info)
        return base.appendingPathExtension(suffix(1))
    }
}
