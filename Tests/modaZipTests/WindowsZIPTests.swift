import Foundation
import Testing
import ZIPFoundation
@testable import modaZip

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

// 用独立的 CP936、CP437 字节替换同长占位符，同时改写本地头和中央目录。marked 保留 UTF-8 标志。
private func legacyZIP(_ url: URL, names: [[UInt8]], marked: Set<Int> = []) throws {
    let archive = try Archive(url: url, accessMode: .create)
    for (index, bytes) in names.enumerated() {
        if bytes.last == UInt8(ascii: "/") {
            let name = String(repeating: "x", count: bytes.count - 1) + "/"
            try archive.addEntry(with: name, type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
            continue
        }
        let name = String(repeating: "x", count: bytes.count)
        let data = index == 1 ? Data() : Data([UInt8(index), 0, 255])
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count)) { _, _ in data }
    }
    var data = try Data(contentsOf: url)
    var offset = Int(data.dword(data.count - 6))
    for (index, bytes) in names.enumerated() {
        let length = data.word(offset + 28)
        try #require(length == bytes.count)
        let local = Int(data.dword(offset + 42))
        if !marked.contains(index) {
            data[local + 7] &= ~8
            data[offset + 9] &= ~8
        }
        data.replaceSubrange((local + 30)..<(local + 30 + length), with: bytes)
        data.replaceSubrange((offset + 46)..<(offset + 46 + length), with: bytes)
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
    var draft = ZIPDraft(zip)
    try draft.apply(.rename(try #require(draft.items.first?.id), "项目/文档/改名.txt"))
    let edited = try draft.save()
    #expect(edited.nameEncoding == nil)
    #expect(edited.members.map(\.path) == ["项目/文档/改名.txt", empty, "漏.txt"])
    let after = base.appendingPathComponent("after")
    try edited.extract(["漏.txt"], to: after)
    #expect(try Data(contentsOf: after.appendingPathComponent("漏.txt")) == content)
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

@Test func windowsMixedEntriesShareASCIIDirectories() throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("common.zip")
    let names = [Array("a/b/".utf8) + [0x82], Array("a/b/甲".utf8)]
    try legacyZIP(url, names: names, marked: [1])
    let zip = try ArchiveFile(url)
    #expect(zip.nameEncoding == .automatic)
    #expect(zip.members.map(\.path) == ["a/b/é", "a/b/甲"])
}

@MainActor @Test(arguments: [false, true], [false, true])
func windowsDistinctDirectoriesNeverShareExports(_ nested: Bool, _ marked: Bool) async throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("siblings.zip")
    let parent = nested ? "a/b/" : ""
    // C3 A9 既是 UTF-8 的 é，也是 GBK 的「茅」。A8 A6 是 GBK 的 é。
    let left = Array(parent.utf8) + [0xc3, 0xa9, 47]
    let right = marked ? left : Array(parent.utf8) + [0xa8, 0xa6, 47]
    var names = [left + Array("one.txt".utf8), right + Array("two.txt".utf8)]
    if nested { names.insert(right, at: 0) }
    let utf8: Set<Int> = nested ? [0, 2] : [1]
    try legacyZIP(url, names: names, marked: marked ? utf8 : [])
    let original = try Data(contentsOf: url)
    #expect(throws: ZipError.self) { try ArchiveFile(url) }

    let workspace = Workspace()
    var offered = false
    workspace.open(url) { _ in
        offered = true
        return true
    }
    await workspace.job?.value
    let index = try #require(workspace.archive)
    #expect(offered && index.zip.nameEncoding == .gbk)
    #expect(throws: ZipError.self) { try index.zip.changingEncoding(to: .automatic) }
    let all = base.appendingPathComponent("all")
    try index.zip.extract(Set(index.rows.map(\.path)), to: all)
    let expected = [(parent + "茅", "one.txt", nested ? Data() : Data([0, 0, 255])),
                    (parent + "é", "two.txt", nested ? Data([2, 0, 255]) : Data())]
    for (folder, leaf, bytes) in expected {
        let row = try #require(index.rows.firstIndex { $0.directory && $0.path == folder })
        let selected = base.appendingPathComponent(UUID().uuidString)
        try index.zip.extract([folder], to: selected)
        let drag = FileDrag(zip: index.zip, workspace: workspace, rows: index.rows, indexes: IndexSet(integer: row))
        let provider = try #require(drag.provider(for: row))
        let delegate = try #require(provider.delegate)
        let name = delegate.filePromiseProvider(provider, fileNameForType: provider.fileType)
        #expect(name == (folder as NSString).lastPathComponent)
        let promised = base.appendingPathComponent(name)
        let failure: Error? = await withCheckedContinuation { continuation in
            delegate.filePromiseProvider(provider, writePromiseTo: promised) { continuation.resume(returning: $0) }
        }
        #expect(failure == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: selected.appendingPathComponent(parent).path) == [name])
        for directory in [all.appendingPathComponent(folder), selected.appendingPathComponent(folder), promised] {
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [leaf])
            #expect(try Data(contentsOf: directory.appendingPathComponent(leaf)) == bytes)
        }
    }
    #expect(try Data(contentsOf: url) == original)
}

@MainActor @Test func windowsFirstOpenOffersOnlyValidatedRecovery() async throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let previous = base.appendingPathComponent("original.zip")
    try legacyZIP(previous, names: [ambiguous])
    let workspace = Workspace()
    workspace.open(previous)
    await workspace.job?.value
    let document = workspace.document
    var closed = false
    workspace.closePreview = { closed = true }
    let url = base.appendingPathComponent("twin.zip")
    let prefix: [UInt8] = [0xb1, 0xa8, 0xb8, 0xe6, 47, 0xc6]
    let names = [prefix + [0xbd] + Array(".txt".utf8), prefix + [0xbc] + Array(".txt".utf8)]
    try legacyZIP(url, names: names)
    var offers = 0
    workspace.open(url) { _ in
        offers += 1
        return false
    }
    await workspace.job?.value
    #expect(offers == 1 && closed && workspace.issue == nil)
    #expect(workspace.document == document && workspace.archive?.zip.url == previous)

    let swapped = base.appendingPathComponent("swapped.zip")
    try FileManager.default.copyItem(at: url, to: swapped)
    workspace.open(swapped) { _ in
        do {
            try Data(contentsOf: previous).write(to: swapped, options: .atomic)
        } catch {
            Issue.record(error)
        }
        return true
    }
    await workspace.job?.value
    #expect(workspace.issue == ZipError.changed.errorDescription)
    #expect(workspace.document == document && workspace.archive?.zip.url == previous)

    for extra in [names[0], Array("../outside".utf8)] {
        let invalid = base.appendingPathComponent(UUID().uuidString + ".zip")
        try legacyZIP(invalid, names: names + [extra])
        workspace.open(invalid) { _ in
            offers += 1
            return true
        }
        await workspace.job?.value
        #expect(offers == 1 && workspace.issue != nil)
        #expect(workspace.document == document && workspace.archive?.zip.url == previous)
    }
    workspace.open(url) { _ in
        offers += 1
        return true
    }
    await workspace.job?.value
    #expect(offers == 2 && workspace.document != document && workspace.issue == nil)
    let paths = ["报告/平.txt", "报告/萍.txt"]
    #expect(workspace.archive?.zip.members.map(\.path) == paths)
    let recovered = workspace.document
    closed = false
    workspace.changeEncoding(.automatic)
    await workspace.job?.value
    #expect(closed && workspace.document != recovered && workspace.issue != nil)
    #expect(workspace.archive?.zip.nameEncoding == .gbk)
    #expect(workspace.archive?.zip.members.map(\.path) == paths)
}

@Test func windowsEncodingRechecksCollisionsUnsafeNamesAndCRC() throws {
    let base = try scratch()
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("unsafe.zip")
    try legacyZIP(url, names: [ambiguous, Array("漏.txt".utf8)], marked: [1])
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
