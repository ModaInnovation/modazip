import Foundation
import Testing
@testable import modaZip

private struct EncryptedFixture {
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let password: ZIPPassword
    let contents: Data
    let file = "文档/样本.txt"
    var url: URL { folder.appendingPathComponent("资料.zip") }
    let archive: ArchiveFile

    init() throws {
        var bytes = Data(count: 256 * 1024)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        contents = Data("用来核对的虚构数据\n".utf8) + bytes
        let root = folder.appendingPathComponent("文档")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("空目录"), withIntermediateDirectories: true)
        try contents.write(to: folder.appendingPathComponent(file))
        try Data().write(to: root.appendingPathComponent("空文件"))
        var plan = try PackagePlan([root])
        plan.encrypt = true
        password = try ZIPPassword(UUID().uuidString)
        archive = try plan.write(to: folder.appendingPathComponent("资料.zip"), password: password)
    }
}

@Test func encryptedZIPRoundTrip() throws {
    let fixture = try EncryptedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    #expect(throws: ZipError.passwordRequired) { try ArchiveFile(fixture.url) }
    #expect(throws: ZipError.wrongPassword) { try ArchiveFile(fixture.url, password: ZIPPassword(UUID().uuidString)) }
    let archive = try ArchiveFile(fixture.url, password: fixture.password)
    let output = fixture.folder.appendingPathComponent("out")
    try archive.extract(["文档"], to: output)
    #expect(try Data(contentsOf: output.appendingPathComponent(fixture.file)) == fixture.contents)
    #expect(try Data(contentsOf: output.appendingPathComponent("文档/空文件")).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("文档/空目录").path).isEmpty)
    let selected = fixture.folder.appendingPathComponent("selected")
    try fixture.archive.extract([fixture.file], to: selected)
    #expect(try Data(contentsOf: selected.appendingPathComponent(fixture.file)) == fixture.contents)
}

@Test func rejectsMissingOrInvalidPasswordsAndPreservesDestinations() throws {
    for value in ["", String(repeating: "密", count: 43), "a\u{0}b"] {
        #expect(throws: ZipError.passwordFormat) { try ZIPPassword(value) }
    }
    let fixture = try EncryptedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    var plan = try PackagePlan([fixture.folder.appendingPathComponent(fixture.file)])
    plan.encrypt = true
    let output = fixture.folder.appendingPathComponent("out")
    #expect(throws: ZipError.passwordRequired) { try plan.write(to: output) }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    let original = try Data(contentsOf: fixture.url)
    #expect(throws: ZipError.destination) { try plan.write(to: fixture.url, password: fixture.password) }
    #expect(throws: ZipError.destination) { try fixture.archive.extract([fixture.file], to: fixture.url) }
    #expect(try Data(contentsOf: fixture.url) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).allSatisfy { !Staging.isDirectoryName($0) })
}

@Test func damagedAuthenticationCodePreventsDelivery() async throws {
    let fixture = try EncryptedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    // 仅翻转认证码末字节，保留可正常解压的密文、长度与 CRC。
    let records = try #require(try ArchiveInput(fixture.url).encryptedRecords())
    let index = try #require(records.firstIndex { $0.name == fixture.file })
    var data = try Data(contentsOf: fixture.url)
    let end = index + 1 < records.count ? Int(records[index + 1].offset) : Int(data.dword(data.count - 6))
    try #require(data.dword(end - 16) == 0x08074b50)
    data[end - 17] ^= 1
    try data.write(to: fixture.url, options: .atomic)
    let damaged = try ArchiveFile(fixture.url, password: fixture.password)
    let target = fixture.folder.appendingPathComponent("out")
    #expect(throws: ZipError.changed) { try fixture.archive.extract([fixture.file], to: target) }
    #expect(throws: ZipError.invalid) { try damaged.extract([fixture.file], to: target) }
    #expect(throws: ZipError.invalid) { try damaged.extract(["文档"], to: target) }
    #expect(throws: ZipError.invalid) { try damaged.prepare([fixture.file], beside: target) }
    let rows = damaged.members.filter { !$0.directory }
    let plan = ExportPlan(rows: rows, indexes: IndexSet(rows.indices))
    let writer = ExportWriter(zip: damaged, plan: plan)
    let item = try #require(plan.items.values.first { $0.path != fixture.file })
    await #expect(throws: ZipError.invalid) { try await writer.write(item, to: target) }
    #expect(!FileManager.default.fileExists(atPath: target.path))
    #expect(try !FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).contains(where: Staging.isDirectoryName))
}

@Test @MainActor func encryptedBrowserSessionEndsOnSwitch() async throws {
    let fixture = try EncryptedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let workspace = Workspace()
    workspace.archive = BrowserIndex(fixture.archive)
    let target = fixture.folder.appendingPathComponent("sample")
    do {
        let preview = try fixture.archive.prepare([fixture.file], beside: target)
        #expect(try Data(contentsOf: preview.root.appendingPathComponent(fixture.file)) == fixture.contents)
        withExtendedLifetime(preview) {}
    }
    let rows = fixture.archive.members.filter { $0.path == fixture.file }
    let plan = ExportPlan(rows: rows, indexes: IndexSet(rows.indices))
    let item = try #require(plan.items[0])
    let writer = ExportWriter(zip: fixture.archive, plan: plan)
    try await writer.write(item, to: target)
    #expect(try Data(contentsOf: target) == fixture.contents)
    let switched = fixture.folder.appendingPathComponent("plain.zip")
    _ = try PackagePlan([target]).write(to: switched)
    workspace.open(switched)
    await workspace.job?.value
    #expect(workspace.archive?.zip.url == switched)
    #expect(throws: CancellationError.self) { try fixture.archive.prepare([fixture.file], beside: target) }
    #expect(try !FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).contains(where: Staging.isDirectoryName))
}

@Test func encryptedZIPRejectsConflictingHeaders() throws {
    let fixture = try EncryptedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let bytes = try Data(contentsOf: fixture.url)
    let aes = try #require(bytes.range(of: Data([1, 0x99, 7, 0, 1, 0, 65, 69, 3])))
    var altered = bytes
    altered[aes.upperBound - 1] = 1
    try altered.write(to: fixture.url)
    #expect(throws: ZipError.encrypted) { try ArchiveFile(fixture.url) }
    altered = bytes
    altered[aes.upperBound - 5] = 2
    try altered.write(to: fixture.url)
    #expect(throws: ZipError.invalid) { try ArchiveFile(fixture.url) }
}

@Test @MainActor func cancellingEncryptedOperationsAndClosingReleasesAccess() async throws {
    let fixture = try EncryptedFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let target = fixture.folder.appendingPathComponent("cancelled")
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try fixture.archive.extract([fixture.file], to: target)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    let workspace = Workspace()
    workspace.archive = BrowserIndex(fixture.archive)
    workspace.closeDocument()
    #expect(workspace.archive == nil)
    #expect(throws: CancellationError.self) { try fixture.archive.extract([fixture.file], to: target) }
    #expect(!FileManager.default.fileExists(atPath: target.path))
    #expect(try !FileManager.default.contentsOfDirectory(atPath: fixture.folder.path).contains(where: Staging.isDirectoryName))
}
