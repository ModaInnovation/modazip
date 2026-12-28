import AppKit
import Testing
import ZIPFoundation
@testable import modaZip

// 自建虚构项目，使用 7-Zip 26.06 和 RAR 7.30 生成。
private let formats = ["7z", "rar"]
private let sampleFiles = [
    "项目/First.txt": Data("first preview\n".utf8),
    "项目/Second.txt": Data("second preview\n".utf8),
    "项目/文档/样本.txt": Data("测试资料一\n".utf8),
    "项目/日志/样本.txt": Data("测试资料二\n".utf8),
    "项目/文档/数据.bin": Data([0, 255, 17, 7, 0]),
    "项目/文档/长文.txt": Data(String(repeating: "sample line\n", count: 2000).utf8),
    "项目/空文件": Data(),
]

private func fixture(_ name: String, _ format: String) throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: format, subdirectory: "Fixtures"))
}

private func withFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(folder)
    #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains(where: Staging.isDirectoryName))
}

@Test(arguments: formats, ["ordinary", "solid"])
func readFormats(_ format: String, _ kind: String) throws {
    let url = try fixture(kind, format)
    #expect(ArchiveFormat.shouldOpen(url))
    let archive = try ArchiveFile(url)
    let index = BrowserIndex(archive)
    #expect(archive.members.count == 11)
    #expect(Set(index.rows.filter { !$0.directory }.map(\.path)) == Set(sampleFiles.keys))
    let matches = index.rows.filter { $0.path.localizedStandardContains("样本") }
    #expect(matches.count == 2)
    try withFolder { folder in
        let output = folder.appendingPathComponent("all")
        try archive.extract(Set(index.rows.map(\.path)), to: output)
        for (path, expected) in sampleFiles {
            #expect(try Data(contentsOf: output.appendingPathComponent(path)) == expected)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("项目/空目录").path).isEmpty)
        let selected = folder.appendingPathComponent("part")
        try archive.extract(["项目/日志/样本.txt", "项目/文档/数据.bin"], to: selected)
        let paths = FileManager.default.enumerator(atPath: selected.path)?.allObjects as? [String]
        #expect(Set(paths ?? []) == ["项目", "项目/文档", "项目/日志", "项目/日志/样本.txt", "项目/文档/数据.bin"])
        for path in ["项目/日志/样本.txt", "项目/文档/数据.bin"] {
            #expect(try Data(contentsOf: selected.appendingPathComponent(path)) == sampleFiles[path])
        }
        #expect(throws: ZipError.self) { try archive.extract(["项目"], to: selected) }
        #expect(!FileManager.default.fileExists(atPath: selected.appendingPathComponent("项目/First.txt").path))
        let directory = folder.appendingPathComponent("directory")
        try archive.extract(["项目/文档"], to: directory)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("项目/文档").path)
        #expect(Set(files) == ["样本.txt", "数据.bin", "长文.txt"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("项目").path) == ["文档"])
    }
}

@Test(arguments: formats)
func previewAndDragFromSolidArchive(_ format: String) async throws {
    let archive = try ArchiveFile(fixture("solid", format))
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let rows = BrowserIndex(archive).rows.filter { $0.path.contains("样本") }
    for row in rows {
        let stage = try archive.prepare([row.path], beside: folder.appendingPathComponent("preview"))
        #expect(try Data(contentsOf: stage.root.appendingPathComponent(row.path)) == sampleFiles[row.path])
        withExtendedLifetime(stage) {}
    }
    let plan = ExportPlan(rows: rows, indexes: IndexSet(rows.indices))
    #expect(plan.items.count == 2)
    let writer = ExportWriter(zip: archive, plan: plan)
    for item in plan.items.values {
        try await writer.write(item, to: folder.appendingPathComponent(item.name))
        let path = item.name + "/样本.txt"
        #expect(try Data(contentsOf: folder.appendingPathComponent(path)) == sampleFiles["项目/" + path])
    }
    #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains(where: Staging.isDirectoryName))
}

@Test(arguments: formats)
func unsupportedMembers(_ format: String) throws {
    for name in ["encrypted", "private"] {
        let url = try fixture(name, format)
        do {
            _ = try ArchiveFile(url)
            Issue.record("Opened \(url.lastPathComponent)")
        } catch let error as ZipError {
            #expect(error == (format == "7z" ? .passwordRequired : .encrypted))
        }
    }
    for name in ["link", "collision"] {
        let url = try fixture(name, format)
        #expect(throws: ZipError.self) { try ArchiveFile(url) }
    }
    try withFolder { folder in
        let target = folder.appendingPathComponent("cut." + format)
        let original = try Data(contentsOf: fixture("solid", format))
        try original.dropLast().write(to: target)
        #expect(throws: ZipError.self) { try ArchiveFile(target) }
    }
}

@Test(arguments: formats)
func storedIntegrity(_ format: String) throws {
    try withFolder { folder in
        let source = folder.appendingPathComponent("test." + format)
        var data = try Data(contentsOf: fixture("stored", format))
        try data.write(to: source)
        let good = try ArchiveFile(source)
        let path = "项目/First.txt"
        let saved = folder.appendingPathComponent("saved")
        try good.extract([path], to: saved)
        let bytes = try #require(sampleFiles[path])
        #expect(try Data(contentsOf: saved.appendingPathComponent(path)) == bytes)
        let range = try #require(data.range(of: bytes))
        data[range.lowerBound] ^= 1
        try data.write(to: source, options: .atomic)
        let target = folder.appendingPathComponent("failed")
        #expect(throws: ZipError.self) { try good.extract([path], to: target) }
        let corrupt = try ArchiveFile(source)
        #expect(throws: ZipError.self) { try corrupt.extract([path], to: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }
}

// 用 RAR 7.30 的 -m0 -htb 生成，文件头仅含 BLAKE2sp。完好包和等长损坏包都必须在加载时拒绝。
@Test func rar5RequiresCRCBeforeListing() throws {
    let source = try fixture("blake-only", "rar")
    #expect(throws: ZipError.missingRARChecksum) { try ArchiveFile(source) }
    try withFolder { folder in
        let damaged = folder.appendingPathComponent("damaged.rar")
        var data = try Data(contentsOf: source)
        let bytes = try #require(sampleFiles["项目/First.txt"])
        let range = try #require(data.range(of: bytes))
        data[range.lowerBound] ^= 1
        try data.write(to: damaged)
        #expect(throws: ZipError.missingRARChecksum) { try ArchiveFile(damaged) }
    }
}

@Test @MainActor func rar5CRCFailureDiscardsEntireSelection() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("damaged.rar")
    let path = "项目/Second.txt"
    var data = try Data(contentsOf: fixture("ordinary", "rar"))
    let bytes = try #require(sampleFiles[path])
    let range = try #require(data.range(of: bytes))
    data[range.lowerBound] ^= 1
    try data.write(to: source)
    let archive = try ArchiveFile(source)
    let target = folder.appendingPathComponent("result")
    #expect(throws: ZipError.invalid) { try archive.extract([path], to: target) }
    #expect(throws: ZipError.invalid) { try archive.extract(Set(archive.members.map(\.path)), to: target) }
    #expect(throws: ZipError.invalid) { try archive.prepare([path], beside: target) }

    // Finder 先请求完好文件也要等整批验证。单独请求坏文件时，已有目标必须原样保留。
    let existing = folder.appendingPathComponent("Second.txt")
    let original = Data("existing".utf8)
    try original.write(to: existing)
    let rows = archive.members.filter { $0.path == "项目/First.txt" || $0.path == path }
    try #require(rows.map(\.path) == ["项目/First.txt", path])
    for index in rows.indices {
        let workspace = Workspace()
        let drag = FileDrag(zip: archive, workspace: workspace, rows: rows, indexes: IndexSet(index..<rows.count))
        let provider = try #require(drag.provider(for: index))
        let delegate = try #require(provider.delegate)
        let name = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
        let destination = folder.appendingPathComponent(name)
        let failure: Error? = await withCheckedContinuation { continuation in
            delegate.filePromiseProvider(provider, writePromiseTo: destination) { continuation.resume(returning: $0) }
        }
        #expect(failure as? ZipError == .invalid)
        #expect(!workspace.exporting)
    }
    #expect(try Data(contentsOf: existing) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Second.txt", "damaged.rar"])
}

@Test func volumeSolidArchiveAcrossHeaderBoundaries() throws {
    let data = try Data(contentsOf: fixture("solid", "7z"))
    try withFolder { folder in
        // 让首部、固实数据和目录都横跨多卷。同名目录与分卷无关。
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("项目.7z"), withIntermediateDirectories: false)
        for offset in stride(from: 0, to: data.count, by: 19) {
            let name = String(format: "项目.7z.%03d", offset / 19 + 1)
            try data[offset..<min(offset + 19, data.count)].write(to: folder.appendingPathComponent(name))
        }
        let entry = folder.appendingPathComponent("项目.7z.003")
        #expect(ArchiveFormat.shouldOpen(entry))
        let archive = try ArchiveFile(entry)
        #expect(!archive.url.hasDirectoryPath)
        let selected = "项目/日志/样本.txt"
        let output = folder.appendingPathComponent("selected")
        try archive.extract([selected], to: output)
        #expect(try Data(contentsOf: output.appendingPathComponent(selected)) == sampleFiles[selected])
        #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("项目/文档/样本.txt").path))
    }
}

@Test func volumeDetection() throws {
    for name in ["part.ZIP.002", "part.R00", "part.z01"] {
        let url = URL(fileURLWithPath: name)
        #expect(ArchiveFormat.shouldOpen(url))
        do {
            _ = try ArchiveFile(url)
            Issue.record("Opened \(name)")
        } catch ZipError.multipart {}
    }
    do {
        _ = try ArchiveFile(fixture("split", "rar"))
        Issue.record("Opened split RAR")
    } catch ZipError.multipart {}
    #expect(!ArchiveFormat.shouldOpen(URL(fileURLWithPath: "file.001")))
    #expect(!ArchiveFormat.shouldOpen(URL(fileURLWithPath: "project.rar", isDirectory: true)))
}

// 手工构造的 RAR4 存储块，用 RAR 7.30 的测试命令核对过。
@Test func legacyRAR() throws {
    let source = try fixture("legacy-stored", "rar")
    let archive = try ArchiveFile(source)
    try withFolder { folder in
        let output = folder.appendingPathComponent("legacy")
        try archive.extract(["First.txt"], to: output)
        #expect(try Data(contentsOf: output.appendingPathComponent("First.txt")) == sampleFiles["项目/First.txt"])
        let modified = folder.appendingPathComponent("modified.rar")
        var data = try Data(contentsOf: source)
        let name = try #require(data.range(of: Data("First.txt".utf8)))
        data.replaceSubrange(name, with: "../escape".utf8)
        let crc = data[22..<name.upperBound].crc32(checksum: 0)
        data[20] = UInt8(truncatingIfNeeded: crc)
        data[21] = UInt8(truncatingIfNeeded: crc >> 8)
        try data.write(to: modified)
        do {
            _ = try ArchiveFile(modified)
            Issue.record("Opened a traversal path")
        } catch ZipError.unsafePath {}
    }
}

@Test(arguments: formats)
func cancelledSolidRead(_ format: String) async throws {
    let source = try fixture("solid", format)
    let archive = try #require(try NativeArchive(source))
    let task = Task {
        try archive.read { member, read in
            if member.size > 0 {
                try read { _ in withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
}
