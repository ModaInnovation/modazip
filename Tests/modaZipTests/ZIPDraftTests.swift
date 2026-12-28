import Foundation
import Testing
@testable import modaZip

private struct EditFixture {
    let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let url: URL
    let input: URL
    let password: ArchivePassword?
    let original: Data
    let archive: ArchiveFile

    init(encrypted: Bool = false) throws {
        let root = base.appendingPathComponent("资料")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("空目录"), withIntermediateDirectories: true)
        for file in ["甲", "乙", "丙", ".env", ".DS_Store", "空"] {
            try (file == "空" ? Data() : Data(file.utf8)).write(to: root.appendingPathComponent(file))
        }
        input = base.appendingPathComponent("新增")
        try Data([0, 255, 2]).write(to: input)
        url = base.appendingPathComponent("文档.zip")
        var plan = try PackagePlan([root])
        plan.apply(.full)
        plan.encrypt = encrypted
        password = encrypted ? try ArchivePassword(UUID().uuidString) : nil
        archive = try plan.write(to: url, password: password)
        original = try Data(contentsOf: url)
    }

    func clean() { try? FileManager.default.removeItem(at: base) }
    func checkOriginal() throws {
        #expect(try Data(contentsOf: url) == original)
        #expect(try !FileManager.default.contentsOfDirectory(atPath: base.path).contains(where: Staging.isDirectoryName))
    }
}

@Test(arguments: [false, true])
func zipEditsPreserveContentsAndProtection(_ encrypted: Bool) throws {
    let f = try EditFixture(encrypted: encrypted)
    defer { f.clean() }
    var draft = ZIPDraft(f.archive)
    func id(_ name: String) throws -> UUID { try #require(draft.items.first { $0.path == "资料/" + name }?.id) }
    try draft.apply(.rename(id("甲"), "资料/更名"))
    try draft.apply(.replace(id("乙"), f.input))
    try draft.apply(.remove(id("丙")))
    try draft.apply(.add(f.input, "资料/嵌套/新增"))
    let copy = f.base.appendingPathComponent("另存.zip")
    let result = try draft.save(as: copy)
    try f.checkOriginal()
    #expect(throws: ZipError.destination) { try draft.save(as: copy) }
    do {
        let preview = try result.prepare(["资料/更名"], beside: copy)
        #expect(try Data(contentsOf: preview.root.appendingPathComponent("资料/更名")) == Data("甲".utf8))
    }
    var again = ZIPDraft(result)
    try again.apply(.rename(try #require(again.items.last?.id), "资料/嵌套/改名"))
    let saved = try again.save()
    #expect(saved.url == copy)
    if encrypted { #expect(throws: ZipError.passwordRequired) { try ArchiveFile(copy) } }
    let reopened = try ArchiveFile(copy, password: f.password, verifyAll: true)
    let output = f.base.appendingPathComponent("解压")
    try reopened.extract(["资料"], to: output)
    let expected = ["更名": Data("甲".utf8), "乙": Data([0, 255, 2]), "嵌套/改名": Data([0, 255, 2]),
                    "空": Data(), ".env": Data(".env".utf8), ".DS_Store": Data(".DS_Store".utf8)]
    #expect(Set(reopened.members.map(\.path)) == Set((Array(expected.keys) + ["空目录"]).map { "资料/" + $0 }))
    for (path, data) in expected {
        #expect(try Data(contentsOf: output.appendingPathComponent("资料/" + path)) == data)
    }
    try f.checkOriginal()
}

@Test(arguments: [false, true])
func zipEditRetainsImplicitFolders(_ encrypted: Bool) throws {
    let f = try EditFixture(encrypted: encrypted)
    defer { f.clean() }
    var draft = ZIPDraft(f.archive)
    try draft.apply(.add(f.input, "项目/子目录/文件"))
    let saved = try draft.save()
    var again = ZIPDraft(saved)
    let id = try #require(again.items.last?.id)
    try again.apply(.remove(id))
    try again.apply(.undo(id))
    try again.apply(.rename(id, "项目/文件"))
    let moved = try again.save()
    #expect(moved.members.contains { $0.directory && $0.path == "项目/子目录" })
    #expect(moved.members.contains { !$0.directory && $0.path == "项目/文件" })
}

@Test(arguments: [false, true], [false, true])
func zipEditPreservesUnicodeBytes(_ encrypted: Bool, _ decomposed: Bool) throws {
    let folder = decomposed ? "cafe\u{301}" : "café"
    let alternate = decomposed ? "café" : "cafe\u{301}"
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("source.zip")
    let copy = base.appendingPathComponent("copy.zip")
    let key = encrypted ? try ArchivePassword(UUID().uuidString) : nil
    let writer = try ZIPStream(url, password: key)
    let kept = [folder + "/keep.txt", "日本/ガイド/one.txt", "한국/메모.txt"]
    let original = kept + ["top.txt"]
    for path in original {
        let bytes = Data(path.utf8)
        _ = try writer.append(path: path, directory: false, size: Int64(bytes.count)) { try $0(bytes) }
    }
    try writer.finish()
    let source = try Data(contentsOf: url)
    func check(_ file: URL, _ paths: [String]) throws -> ArchiveFile {
        let zip = try ArchiveFile(file, password: key, verifyAll: true)
        #expect(zip.members.map { Data($0.path.utf8) } == paths.map { Data($0.utf8) })
        return zip
    }
    var draft = ZIPDraft(try check(url, original))
    let id = try #require(draft.items.last?.id)
    #expect(throws: ZipError.self) { try draft.apply(.rename(id, alternate + "/keep.txt")) }
    try draft.apply(.rename(id, alternate + "/new.txt"))
    _ = try draft.save(as: copy)
    #expect(try Data(contentsOf: url) == source)
    let saved = try check(copy, kept + [folder + "/new.txt"])
    let output = base.appendingPathComponent("out")
    try saved.extract([folder], to: output)
    for (name, value) in [("keep.txt", kept[0]), ("new.txt", "top.txt")] {
        #expect(try Data(contentsOf: output.appendingPathComponent(folder + "/" + name)) == Data(value.utf8))
    }
    try draft.apply(.rename(id, "other.txt"))
    let input = base.appendingPathComponent("extra")
    try Data([0, 1]).write(to: input)
    try draft.apply(.add(input, "日本/カ\u{3099}イト\u{3099}/追加"))
    _ = try draft.save()
    _ = try check(url, kept + ["other.txt", "日本/ガイド/追加"])
}

@Test func zipEditProtectsCommentsAndAllowsEmptyPlainZIP() throws {
    let f = try EditFixture()
    defer { f.clean() }
    var commented = f.original
    commented[commented.count - 2] = 3
    commented.append(contentsOf: "abc".utf8)
    try commented.write(to: f.url)
    var draft = ZIPDraft(try ArchiveFile(f.url))
    try draft.apply(.add(f.input, "added"))
    #expect(throws: ZipError.editUnsupported) { try draft.save() }
    #expect(try Data(contentsOf: f.url) == commented)

    let url = f.base.appendingPathComponent("empty.zip")
    var plain = ZIPDraft(try PackagePlan([f.input]).write(to: url))
    try plain.apply(.remove(try #require(plain.items.first?.id)))
    #expect(try plain.save().members.isEmpty)
    var empty = ZIPDraft(try ArchiveFile(url))
    try empty.apply(.add(f.input, "重新添加"))
    #expect(try empty.save().members.map(\.path) == ["重新添加"])
}

@Test func zipEditFailureAndRetry() async throws {
    let f = try EditFixture()
    defer { f.clean() }
    var draft = ZIPDraft(f.archive)
    let id = try #require(draft.items.first { $0.path == "资料/甲" }?.id)
    for bad in ["资料/乙", "资料/.ENV", "../甲", "资料/乙/甲", "/absolute"] {
        #expect(throws: ZipError.self) { try draft.apply(.rename(id, bad)) }
    }
    let link = f.base.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f.input)
    #expect(throws: ZipError.self) { try draft.apply(.replace(id, link)) }
    #expect(!draft.dirty)
    try draft.apply(.replace(id, f.input))
    try Data("changed".utf8).write(to: f.input, options: .atomic)
    #expect(throws: ZipError.changed) { try draft.save() }
    try draft.apply(.undo(id))
    #expect(!draft.dirty)
    try draft.apply(.replace(id, f.input))
    let cancelled = Task { [draft] in
        withUnsafeCurrentTask { $0?.cancel() }
        return try draft.save()
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    try f.checkOriginal()
    let saved = try draft.save()
    let extracted = try saved.prepare(["资料/甲"], beside: f.url)
    #expect(try Data(contentsOf: extracted.root.appendingPathComponent("资料/甲")) == Data("changed".utf8))
}

@Test func zipEditRejectsReplacementAndCorruption() throws {
    let f = try EditFixture()
    defer { f.clean() }
    var draft = ZIPDraft(f.archive)
    try draft.apply(.add(f.input, "added"))
    try f.original.write(to: f.url, options: .atomic)
    #expect(throws: ZipError.changed) { try draft.save() }
    try f.checkOriginal()
    var damaged = f.original
    var offset = Int(damaged.dword(damaged.count - 6))
    while damaged.dword(offset + 24) == 0 {
        offset += 46 + damaged.word(offset + 28) + damaged.word(offset + 30)
    }
    let local = Int(damaged.dword(offset + 42))
    damaged[local + 30 + damaged.word(local + 26) + damaged.word(local + 28)] ^= 128
    try damaged.write(to: f.url)
    var broken = ZIPDraft(try ArchiveFile(f.url))
    try broken.apply(.add(f.input, "added"))
    #expect(throws: (any Error).self) { try broken.save() }
    #expect(try Data(contentsOf: f.url) == damaged)
    #expect(try !FileManager.default.contentsOfDirectory(atPath: f.base.path).contains(where: Staging.isDirectoryName))
}

@Test func zipEditRetainsParentAndRollsBackFailedPublication() throws {
    let f = try EditFixture()
    defer { f.clean() }
    let fm = FileManager.default
    let other = f.base.appendingPathComponent("other")
    let link = f.base.appendingPathComponent("link")
    try fm.createDirectory(at: other, withIntermediateDirectories: false)
    try fm.createSymbolicLink(at: link, withDestinationURL: f.base)
    var draft = ZIPDraft(try ArchiveFile(link.appendingPathComponent(f.url.lastPathComponent)))
    try draft.apply(.add(f.input, "added"))
    try fm.removeItem(at: link)
    try fm.createSymbolicLink(at: link, withDestinationURL: other)
    #expect(throws: ZipError.destination) { try draft.save() }
    #expect(try fm.contentsOfDirectory(atPath: other.path).isEmpty)
    do {
        let stage = try Staging(beside: f.url)
        try Data("candidate".utf8).write(to: stage.root)
        let original = try ArchiveInput(f.url)
        let candidate = try ArchiveInput(stage.root)
        #expect(throws: ZipError.changed) {
            try stage.replace(f.url, original: original, candidate: candidate) { throw ZipError.changed }
        }
    }
    try f.checkOriginal()
}

@Test func zipEditPreservesConcurrentWriterOnOriginalDescriptor() throws {
    let f = try EditFixture()
    defer { f.clean() }
    let other = try FileHandle(forWritingTo: f.url)
    defer { try? other.close() }
    let updated = Data("updated elsewhere".utf8)
    do {
        let stage = try Staging(beside: f.url)
        try Data("candidate".utf8).write(to: stage.root)
        let original = try ArchiveInput(f.url)
        let candidate = try ArchiveInput(stage.root)
        #expect(throws: ZipError.changed) {
            try stage.replace(f.url, original: original, candidate: candidate) {
                try other.truncate(atOffset: 0)
                try other.write(contentsOf: updated)
            }
        }
    }
    #expect(try Data(contentsOf: f.url) == updated)
    #expect(try !FileManager.default.contentsOfDirectory(atPath: f.base.path).contains(where: Staging.isDirectoryName))
}

@MainActor @Test func zipEditorRefreshesAndRetainsAESUntilClose() async throws {
    let f = try EditFixture(encrypted: true)
    defer { f.clean() }
    let workspace = Workspace()
    workspace.archive = BrowserIndex(f.archive)
    let copy = f.base.appendingPathComponent("copy.zip")
    workspace.edit(f.archive, selected: "资料/甲", folder: "")
    let editor = try #require(workspace.editor)
    #expect(editor.prefix == "资料/")
    #expect(workspace.updateBlocker == nil)
    workspace.applyEdit(.add(f.input, "资料/新增"))
    #expect(workspace.updateBlocker != nil)
    await workspace.job?.value
    workspace.saveEdits(as: f.url)
    await workspace.job?.value
    #expect(workspace.issue != nil && workspace.editor?.draft.dirty == true)
    #expect(workspace.updateBlocker != nil)
    try f.checkOriginal()
    workspace.saveEdits(as: copy)
    await workspace.job?.value
    #expect(workspace.issue == nil && workspace.editor == nil)
    #expect(workspace.updateBlocker == nil)
    let saved = try #require(workspace.archive?.zip)
    #expect(saved.url == copy)
    let output = f.base.appendingPathComponent("check")
    try saved.extract(["资料/新增"], to: output)
    #expect(try Data(contentsOf: output.appendingPathComponent("资料/新增")) == Data([0, 255, 2]))
    _ = workspace.closeDocument()
    #expect(throws: CancellationError.self) { try saved.prepare(["资料/新增"], beside: copy) }
}
