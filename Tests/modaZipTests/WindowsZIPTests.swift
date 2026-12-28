import Foundation
import Testing
import ZIPFoundation
@testable import modaZip

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

// 用独立的 CP936、CP437 字节替换同长占位符，同时改写本地头和中央目录。nil 表示保留有标志的 UTF-8。
private func legacyZIP(_ url: URL, names: [[UInt8]?]) throws {
    let archive = try Archive(url: url, accessMode: .create)
    for (index, bytes) in names.enumerated() {
        let name = bytes.map { String(repeating: "x", count: $0.count) } ?? "漏.txt"
        let data = index == 1 ? Data() : Data([UInt8(index), 0, 255])
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { _, _ in data }
    }
    var data = try Data(contentsOf: url)
    var offset = Int(data.dword(data.count - 6))
    for bytes in names {
        let length = data.word(offset + 28)
        if let bytes {
            try #require(length == bytes.count)
            let local = Int(data.dword(offset + 42))
            data[local + 7] &= ~8
            data[offset + 9] &= ~8
            data.replaceSubrange((local + 30)..<(local + 30 + length), with: bytes)
            data.replaceSubrange((offset + 46)..<(offset + 46 + length), with: bytes)
        }
        offset += 46 + length + data.word(offset + 30) + data.word(offset + 32)
    }
    try data.write(to: url)
}

private let documents: [UInt8] = [0xcf, 0xee, 0xc4, 0xbf, 47, 0xce, 0xc4, 0xb5, 0xb5, 47]
private let note = documents + [0xcb, 0xb5, 0xc3, 0xf7] + Array(".txt".utf8)
private let ambiguous: [UInt8] = [0xc2, 0xa9] + Array(".txt".utf8) // UTF-8 的 ©，GBK 的「漏」。

@Test func windowsNamesReachSearchPreviewExtractionAndFinder() async throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("demo.zip")
    try legacyZIP(url, names: [note, documents + [0xbf, 0xd5], ambiguous])
    let automatic = try ArchiveFile(url)
    let first = "项目/文档/说明.txt"
    let empty = "项目/文档/空"
    #expect(automatic.members.map(\.path) == [first, empty, "©.txt"])
    let dos = try automatic.changingEncoding(to: .cp437)
    #expect(dos.members.last?.path == "┬⌐.txt")
    let zip = try dos.changingEncoding(to: .gbk)
    #expect(zip.members.map(\.path) == [first, empty, "漏.txt"])
    let rows = BrowserIndex(zip).rows
    #expect(rows.contains { $0.directory && $0.path == "项目/文档" })
    let search = rows.filter { $0.path.localizedStandardContains("漏") }
    #expect(search.map(\.path) == ["漏.txt"])
    let preview = try zip.prepare(["漏.txt"], beside: url)
    let content = Data([2, 0, 255])
    #expect(try Data(contentsOf: preview.root.appendingPathComponent("漏.txt")) == content)
    let plan = ExportPlan(rows: search, indexes: IndexSet(integer: 0))
    let item = try #require(plan.items[0])
    #expect(item.name == "漏.txt")
    let target = base.appendingPathComponent(item.name)
    try await ExportWriter(zip: zip, plan: plan).write(item, to: target)
    #expect(try Data(contentsOf: target) == content)
    let selected = base.appendingPathComponent("selected")
    try zip.extract(["项目/文档"], to: selected)
    #expect(try Data(contentsOf: selected.appendingPathComponent(first)) == Data([0, 0, 255]))
    #expect(try Data(contentsOf: selected.appendingPathComponent(empty)).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: selected.appendingPathComponent("漏.txt").path))
    let all = base.appendingPathComponent("all")
    try zip.extract(Set(rows.map(\.path)), to: all)
    #expect(try Data(contentsOf: all.appendingPathComponent("漏.txt")) == content)
    #expect(try zip.changingEncoding(to: .automatic).members == automatic.members)
}

@MainActor @Test func windowsEncodingChangeIsPerDocumentAndErrorsResetSelection() async throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("dos.zip")
    try legacyZIP(url, names: [[0x82] + Array(".txt".utf8), ambiguous])
    let workspace = Workspace()
    #expect(workspace.receive([url]))
    await workspace.job?.value
    #expect(workspace.archive?.zip.members.first?.path == "é.txt")
    workspace.changeEncoding(.cp437)
    await workspace.job?.value
    #expect(workspace.archive?.zip.members.last?.path == "┬⌐.txt")
    let previous = workspace.document
    var closed = false
    workspace.closePreview = { closed = true }
    workspace.changeEncoding(.gbk)
    await workspace.job?.value
    #expect(closed && workspace.document != previous)
    #expect(workspace.issue == ZipError.nameEncoding(.gbk).errorDescription)
    #expect(workspace.archive?.zip.nameEncoding == .cp437)
    #expect(workspace.archive?.zip.members.last?.path == "┬⌐.txt")
    workspace.open(url)
    await workspace.job?.value
    #expect(workspace.archive?.zip.nameEncoding == .automatic)
    #expect(workspace.issue == nil)
    #expect(workspace.archive?.zip.members.last?.path == "©.txt")
}

@Test func windowsEncodingRechecksCollisionsUnsafeNamesAndCRC() throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("unsafe.zip")
    try legacyZIP(url, names: [ambiguous, nil])
    let zip = try ArchiveFile(url)
    #expect(zip.members.map(\.path) == ["©.txt", "漏.txt"])
    #expect(throws: ZipError.unsafePath("漏.txt")) { try zip.changingEncoding(to: .gbk) }
    #expect(throws: ZipError.nameEncoding(.utf8)) { try ZIPNameEncoding.utf8.decode(Data(note)) }

    let trail = base.appendingPathComponent("trail.zip")
    try legacyZIP(trail, names: [[0x81, 0x5c] + Array(".txt".utf8)])
    let original = try ArchiveFile(trail)
    #expect(original.members.first?.path == "乗.txt")
    #expect(throws: ZipError.unsafePath("ü\\.txt")) { try original.changingEncoding(to: .cp437) }
    var data = try Data(contentsOf: trail)
    let payload = 30 + data.word(26) + data.word(28)
    data[payload] ^= 1
    try data.write(to: trail, options: .atomic)
    #expect(throws: ZipError.changed) { try original.changingEncoding(to: .gbk) }
    let damaged = try ArchiveFile(trail, encoding: .gbk)
    let output = base.appendingPathComponent("out")
    #expect(throws: ZipError.invalid) { try damaged.extract(["乗.txt"], to: output) }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: base.path).filter(Staging.isDirectoryName).isEmpty)
}

@Test func windowsManifestKeepsRealDotFilesAndCanRestoreMetadata() throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("示例")
    let realFiles = [".hidden", "._笔记", "._资料/原件", "文档/说明.txt", "文档/空", ".gitignore"]
    let systemFiles = [".DS_Store", "__MACOSX/说明", "文档/._说明.txt", "Thumbs.db", "desktop.ini"]
    var files = Dictionary(uniqueKeysWithValues: (realFiles + systemFiles).map { ($0, Data($0.utf8)) })
    files["文档/空"] = Data()
    files[".gitignore"] = Data(".env\n*.tmp\n".utf8)
    files[".env"] = Data("TEST_ONLY=fiction".utf8)
    files["out.tmp"] = Data([1, 2, 3])
    // AppleDouble v2，资源分支由一个条目描述。截断的相似前缀属于要保留的用户文件。
    var sidecar = Data([0, 5, 0x16, 7, 0, 2, 0, 0])
    sidecar.append(Data(count: 16))
    sidecar.append(contentsOf: [0, 1, 0, 0, 0, 2, 0, 0, 0, 38, 0, 0, 0, 3, 1, 2, 3])
    files["文档/._说明.txt"] = sidecar
    files["._笔记"] = sidecar.dropLast()
    for (name, bytes) in files {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
    }
    var plan = try PackagePlan([root])
    let included = Set(realFiles.map { "示例/" + $0 })
    let metadata = Set(systemFiles.map { "示例/" + $0 })
    #expect(Set(plan.sources.filter { $0.filters.contains(.junk) }.map(\.path)) == metadata)
    #expect(Set(plan.included.map(\.path)) == included)
    let zip = try plan.write(to: base.appendingPathComponent("windows.zip"))
    #expect(zip.nameEncoding == nil)
    #expect(Set(zip.members.map(\.path)) == included)
    let input = try ArchiveInput(zip.url)
    let (count, central) = try ArchiveFile.centralDirectory(input)
    for _ in 0..<count {
        let header = try #require(try central.read(upToCount: 46))
        let local = try input.bytes(at: Int64(header.dword(42)), count: 30)
        #expect(header.word(8) & 0x800 != 0)
        #expect(local.word(6) & 0x800 != 0)
        let name = try #require(try central.read(upToCount: header.word(28)))
        #expect(included.contains(String(decoding: name, as: UTF8.self)))
        try central.seek(toOffset: central.offset() + UInt64(header.word(30) + header.word(32)))
    }
    let out = base.appendingPathComponent("out")
    try zip.extract(["示例"], to: out)
    for name in realFiles {
        #expect(try Data(contentsOf: out.appendingPathComponent("示例/" + name)) == files[name])
    }
    plan.excluded.remove(.junk)
    #expect(Set(plan.included.map(\.path)) == included.union(metadata))
    plan.apply(.full)
    #expect(plan.included.count == files.count)
    plan.apply(.share)
    plan.choices["示例/文档/._说明.txt"] = true
    let custom = try plan.write(to: base.appendingPathComponent("custom.zip"))
    #expect(Set(custom.members.map(\.path)) == included.union(["示例/文档/._说明.txt"]))
    let restored = base.appendingPathComponent("restored")
    try custom.extract(["示例/文档/._说明.txt"], to: restored)
    #expect(try Data(contentsOf: restored.appendingPathComponent("示例/文档/._说明.txt")) == sidecar)
    plan.keepSensitive = true
    #expect(plan.included.contains { $0.path == "示例/.env" && $0.filters.contains(.ignored) })
    plan.apply(.share)
    for source in plan.sources { plan.choices[source.path] = source.sensitive }
    let only = try plan.write(to: base.appendingPathComponent("only.zip"))
    #expect(only.members.map(\.path) == ["示例/.env"])
    let result = base.appendingPathComponent("only")
    try only.extract(["示例"], to: result)
    #expect(try Data(contentsOf: result.appendingPathComponent("示例/.env")) == files[".env"])
}
