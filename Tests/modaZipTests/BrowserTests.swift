import Foundation
import Testing
import ZIPFoundation
@testable import modaZip

private struct BrowserFixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let zip: ArchiveFile
    let first = "项目/文档/样本.txt"
    let second = "项目/其它/样本.txt"
    let nested = "项目/文档/子目录/字节.bin"
    let bytes = Data([0, 3, 127, 128, 255])

    init() throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        let url = base.appendingPathComponent("example.zip")
        let archive = try Archive(url: url, accessMode: .create)
        for name in ["项目/文档/", "项目/空目录/"] {
            try archive.addEntry(with: name, type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
        }
        for path in [first, second, nested, "项目/其它/未选"] {
            let data = path == nested ? bytes : Data(path.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { _, _ in data }
        }
        zip = try ArchiveFile(url)
    }

    func plan(_ names: Set<String>) -> ExportPlan {
        let rows = zip.members.filter { names.contains($0.path) }
        return ExportPlan(rows: rows, indexes: IndexSet(rows.indices))
    }

    func stagedFolders() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: base.path).filter(Staging.isDirectoryName)
    }

    func corruptNestedFile() throws {
        var data = try Data(contentsOf: zip.url)
        let range = try #require(data.range(of: bytes))
        data[range.lowerBound] = 42
        try data.write(to: zip.url)
    }
}

@Test func previewExtractsOnlySelectedBytesAndReleasesThem() throws {
    let f = try BrowserFixture()
    defer { try? FileManager.default.removeItem(at: f.base) }
    try f.corruptNestedFile()
    do {
        let stage = try f.zip.prepare([f.first], beside: f.zip.url)
        let file = stage.root.appendingPathComponent(f.first)
        #expect(try Data(contentsOf: file) == Data(f.first.utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == ["样本.txt"])
        #expect(try f.stagedFolders().count == 1)
        withExtendedLifetime(stage) {}
    }
    #expect(throws: ZipError.self) { try f.zip.prepare([f.nested], beside: f.zip.url) }
    #expect(try f.stagedFolders().isEmpty)
}

@Test func dragGroupsBranchesAndCollapsesOverlappingSelections() async throws {
    let f = try BrowserFixture()
    defer { try? FileManager.default.removeItem(at: f.base) }
    let plan = f.plan(["项目/文档", f.first, f.second, f.nested, "项目/空目录"])
    #expect(plan.items.count == 3)
    #expect(Set(plan.items.values.map(\.name)) == ["文档", "其它", "空目录"])
    let writer = ExportWriter(zip: f.zip, plan: plan)
    for item in plan.items.values {
        #expect(item.directory)
        try await writer.write(item, to: f.base.appendingPathComponent(item.name))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.base.appendingPathComponent("空目录").path).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.base.appendingPathComponent("其它").path) == ["样本.txt"])
    for path in [f.first, f.second, f.nested] {
        let url = f.base.appendingPathComponent(String(path.dropFirst("项目/".count)))
        #expect(try Data(contentsOf: url) == (path == f.nested ? f.bytes : Data(path.utf8)))
    }
    #expect(try f.stagedFolders().isEmpty)
}

@Test func dragImplicitFolderFromSearch() async throws {
    let f = try BrowserFixture()
    defer { try? FileManager.default.removeItem(at: f.base) }
    let index = BrowserIndex(f.zip)
    #expect(index.rows.filter { $0.path == "项目/文档" }.count == 1)
    let matches = index.rows.filter { $0.path.localizedStandardContains("子目录") }
    let folder = try #require(matches.firstIndex { $0.directory })
    let plan = ExportPlan(rows: matches, indexes: IndexSet(integer: folder))
    let item = try #require(plan.items[folder])
    #expect(item.directory && item.name == "子目录")
    let writer = ExportWriter(zip: f.zip, plan: plan)
    let output = f.base.appendingPathComponent(item.name)
    try await writer.write(item, to: output)
    #expect(try Data(contentsOf: output.appendingPathComponent("字节.bin")) == f.bytes)
    #expect(try f.stagedFolders().isEmpty)
}

@Test func dragProtectsExistingFilesAndRejectsRepeatRequests() async throws {
    let f = try BrowserFixture()
    defer { try? FileManager.default.removeItem(at: f.base) }
    let plan = f.plan([f.nested])
    let item = try #require(plan.items[0])
    #expect(!item.directory && item.name == "字节.bin")
    let target = f.base.appendingPathComponent(item.name)
    let sentinel = Data("existing".utf8)
    try sentinel.write(to: target)
    let writer = ExportWriter(zip: f.zip, plan: plan)
    await #expect(throws: ZipError.self) { try await writer.write(item, to: target) }
    #expect(try Data(contentsOf: target) == sentinel)
    let renamed = f.base.appendingPathComponent("字节 2.bin")
    await #expect(throws: CancellationError.self) { try await writer.write(item, to: renamed) }
    let retry = ExportWriter(zip: f.zip, plan: plan)
    try await retry.write(item, to: renamed)
    #expect(try Data(contentsOf: renamed) == f.bytes)
    #expect(try f.stagedFolders().isEmpty)
}

@Test func dragVerifiesEntireSelectionBeforePublishingAndDiscardsUnrequestedItems() async throws {
    let f = try BrowserFixture()
    defer { try? FileManager.default.removeItem(at: f.base) }
    let plan = f.plan([f.first, f.nested])
    let item = try #require(plan.items.values.first { !$0.directory })
    let other = try #require(plan.items.values.first { $0.directory })
    let target = f.base.appendingPathComponent(item.name)
    let writer = ExportWriter(zip: f.zip, plan: plan)
    try await writer.write(item, to: target)
    #expect(try f.stagedFolders().count == 1)
    await writer.discard()
    await #expect(throws: CancellationError.self) { try await writer.write(other, to: f.base.appendingPathComponent(other.name)) }
    #expect(try Data(contentsOf: target) == Data(f.first.utf8))
    #expect(try f.stagedFolders().isEmpty)

    try f.corruptNestedFile()
    let damaged = ExportWriter(zip: f.zip, plan: plan)
    let failed = f.base.appendingPathComponent("failed")
    await #expect(throws: ZipError.self) { try await damaged.write(item, to: failed) }
    #expect(!FileManager.default.fileExists(atPath: failed.path))
    #expect(try f.stagedFolders().isEmpty)
}
