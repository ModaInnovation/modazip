import Foundation
import ZIPFoundation

struct Source: Identifiable, Sendable {
    let url: URL
    let path: String
    let explicit: Bool
    let sensitive: Bool
    var filters: Set<Filter>
    private let metadata: stat

    var id: String { path }
    var directory: Bool { metadata.st_mode & S_IFMT == S_IFDIR }
    var blocked: Bool { !directory && metadata.st_mode & S_IFMT != S_IFREG }
    var size: Int64 { directory || blocked ? 0 : metadata.st_size }

    static func editInput(_ url: URL, path: String) throws -> Source {
        let physical = try physicalParent(of: url).appendingPathComponent(url.lastPathComponent)
        guard !Staging.containsPayload(physical) else { throw ZipError.unsafePath(path) }
        let input = try ArchiveInput(physical, followParents: false)
        return Source(url: physical, path: path, explicit: true, sensitive: isSensitive(physical.lastPathComponent.lowercased()),
                      filters: [], metadata: input.info)
    }

    func renamed(_ name: String) -> Source {
        Source(url: url, path: name, explicit: explicit, sensitive: sensitive, filters: filters, metadata: metadata)
    }

    private static func isSensitive(_ name: String) -> Bool {
        let exact = [".env", ".envrc", ".npmrc", ".netrc", ".ssh", ".aws", ".gnupg", "credentials.json", "secrets.json"]
        let prefixes = [".env.", ".env-", "id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"]
        let suffixes = [".key", ".pem", ".p12", ".pfx", ".p8", ".cer", ".crt", ".jks", ".keystore", ".env",
                        ".mobileprovision", ".ppk"]
        return exact.contains(name) || prefixes.contains(where: name.hasPrefix) || suffixes.contains(where: name.hasSuffix)
    }

    // “._” 也可以是用户文件名。只读取有限的 AppleDouble 头部和条目表，无法确认时保留。
    private static func isAppleDouble(_ url: URL, info: stat) -> Bool {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 38,
              let input = try? ArchiveInput(url, followParents: false),
              let header = try? input.bytes(at: 0, count: min(Int(info.st_size), 26 + 64 * 12)),
              (try? input.verify(info)) != nil,
              header.dword(0).byteSwapped == 0x00051607,
              [0x00010000, 0x00020000].contains(header.dword(4).byteSwapped) else { return false }
        let count = Int(UInt16(header.word(24)).byteSwapped)
        let end = 26 + count * 12
        guard count > 0, end <= header.count else { return false }
        var ids = Set<UInt32>()
        for index in stride(from: 26, to: end, by: 12) {
            let id = header.dword(index).byteSwapped
            let offset = Int64(header.dword(index + 4).byteSwapped)
            let length = Int64(header.dword(index + 8).byteSwapped)
            guard id > 1, ids.insert(id).inserted, offset >= end, offset + length <= info.st_size else { return false }
        }
        return true
    }

    // FileManager 在 macOS 上枚举时会跳过 “._” 文件，连普通用户文件也无法出现在清单中。
    private static func children(of folder: URL) throws -> [String] {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw ZipError.changed }
        guard let directory = fdopendir(fd) else {
            close(fd)
            throw ZipError.changed
        }
        defer { closedir(directory) }
        var names = [String]()
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw ZipError.changed }
                return names
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(validating: $0.prefix(length), as: UTF8.self)
            }
            guard let name else { throw ZipError.changed }
            if name == "." || name == ".." { continue }
            guard names.count < Paths.maxCount else { throw ZipError.limit }
            names.append(name)
        }
    }

    static func scan(_ roots: [URL]) throws -> [Source] {
        var paths = Paths()
        var files = [Source]()
        for input in roots {
            let root = try physicalParent(of: input).appendingPathComponent(input.lastPathComponent)
            if Staging.containsPayload(root) { continue }
            let first = files.count
            var hasRules = false
            func visit(_ url: URL, path: String, inherited: Set<Filter>, sensitive: Bool) throws {
                try Task.checkCancellation()
                var info = stat()
                guard lstat(url.path, &info) == 0 else { throw ZipError.changed }
                let folder = info.st_mode & S_IFMT == S_IFDIR
                try paths.add(path, directory: folder)
                let name = url.lastPathComponent.lowercased()
                let sensitive = sensitive || isSensitive(name)
                var filters = inherited.union(Filter.allCases.filter { $0.matches(name, directory: folder) })
                if name.hasPrefix("._"), isAppleDouble(url, info: info) { filters.insert(.junk) }
                if folder {
                    let staging = Staging.isDirectoryName(url.lastPathComponent)
                    let children = try children(of: url)
                    for child in children {
                        if staging && child == Staging.payload { continue }
                        try visit(url.appendingPathComponent(child, isDirectory: false), path: path + "/" + child,
                                  inherited: filters, sensitive: sensitive)
                    }
                    if staging || !children.isEmpty { return }
                }
                if name == ".gitignore", info.st_mode & S_IFMT == S_IFREG { hasRules = true }
                files.append(Source(url: url, path: path, explicit: url == root, sensitive: sensitive,
                                    filters: filters, metadata: info))
            }
            try visit(root, path: root.lastPathComponent, inherited: [], sensitive: false)
            if hasRules, files[first].url != root {
                let names = files[first...].map { String($0.path.dropFirst(root.lastPathComponent.count + 1)) }
                let volume = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                guard let caseSensitive = volume.volumeSupportsCaseSensitiveNames else { throw ZipError.ignore }
                let matches = try ignored(names, in: root, caseSensitive: caseSensitive)
                for (index, name) in names.enumerated() where matches.contains(name) {
                    files[first + index].filters.insert(.ignored)
                }
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // 隔离项目的 Git 配置和用户全局规则，仍由 Git 解析嵌套规则、通配符和否定匹配。
    static func ignored(_ paths: [String], in root: URL, caseSensitive: Bool) throws -> Set<String> {
        let manager = FileManager.default
        let repo = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: repo, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: repo) }
        for name in ["objects", "refs"] {
            try manager.createDirectory(at: repo.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        try Data("ref: refs/heads/main\n".utf8).write(to: repo.appendingPathComponent("HEAD"))
        let input = repo.appendingPathComponent("paths")
        try Data((paths.joined(separator: "\0") + "\0").utf8).write(to: input)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.environment = ["GIT_DIR": repo.path, "GIT_WORK_TREE": root.path, "XDG_CONFIG_HOME": repo.path,
                               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        process.arguments = ["-c", "core.ignoreCase=\(!caseSensitive)", "check-ignore", "--no-index", "-z", "--stdin"]
        process.standardInput = try FileHandle(forReadingFrom: input)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationReason == .exit, [0, 1].contains(process.terminationStatus) else { throw ZipError.ignore }
        return Set(data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) })
    }

    func withValidatedFile(beside archive: URL, _ body: (FileHandle) throws -> Void) throws {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard descriptor >= 0 else { throw ZipError.changed }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        func validate() throws {
            var current = stat()
            guard fstat(descriptor, &current) == 0,
                  metadata.st_dev == current.st_dev, metadata.st_ino == current.st_ino else { throw ZipError.changed }
            // 输出位置恰好是清单中的空目录时，创建本次暂存目录会改变它的大小和时间。
            if directory {
                let scratch = archive.deletingLastPathComponent()
                if scratch.deletingLastPathComponent().path == url.path,
                   try Self.children(of: url) == [scratch.lastPathComponent] { return }
            }
            guard metadata.st_size == current.st_size, metadata.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
                  metadata.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else {
                throw ZipError.changed
            }
        }
        try validate()
        try body(file)
        try validate()
    }

    func append(to archive: Archive) throws {
        try withValidatedFile(beside: archive.url) { file in
            try archive.addEntry(with: directory ? path + "/" : path, type: directory ? .directory : .file,
                                 uncompressedSize: size, permissions: directory ? 0o700 : 0o600,
                                 compressionMethod: .deflate, bufferSize: 65536) { _, count in
                try Task.checkCancellation()
                if count == 0 { return Data() }
                guard let data = try file.read(upToCount: count), data.count == count else { throw ZipError.changed }
                return data
            }
        }
    }
}
