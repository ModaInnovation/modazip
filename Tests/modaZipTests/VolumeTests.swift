import Foundation
import Testing
@testable import modaZip

private struct VolumeFixture {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let sample = "项目/目录/跨卷.bin"
    let bytes: Data
    let password: ArchivePassword?
    let plan: PackagePlan
    let archive: ArchiveFile
    var folder: URL { root.appendingPathComponent("分卷") }
    var first: URL { folder.appendingPathComponent("分卷.7z.001") }
    var second: URL { folder.appendingPathComponent("分卷.7z.002") }
    var output: URL { root.appendingPathComponent("output") }

    init(hidden: Bool? = nil, keep: Bool = false) throws {
        let source = root.appendingPathComponent("项目")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("目录/空目录"), withIntermediateDirectories: true)
        var data = Data(count: 100 * 1024)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        bytes = data
        try data.write(to: root.appendingPathComponent(sample))
        try Data().write(to: source.appendingPathComponent("空文件"))
        try Data(".env\n".utf8).write(to: source.appendingPathComponent(".gitignore"))
        try Data("FICTION=demo\n".utf8).write(to: source.appendingPathComponent(".env"))
        var plan = try PackagePlan([source])
        plan.format = .sevenZip
        plan.encrypt = hidden != nil
        plan.hideNames = hidden == true
        plan.keepSensitive = keep
        plan.volumeSize = 8192
        self.plan = plan
        password = plan.encrypt ? try ArchivePassword(UUID().uuidString) : nil
        archive = try plan.write(to: root.appendingPathComponent("分卷"), password: password)
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    func checkStaging() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(!names.contains(where: Staging.isDirectoryName))
    }
}

@Test(arguments: [nil, true, false] as [Bool?])
func volumeRoundTrip(_ hidden: Bool?) async throws {
    let f = try VolumeFixture(hidden: hidden, keep: hidden == false)
    defer { f.clean() }
    #expect(f.archive.url.resolvingSymlinksInPath() == f.first.resolvingSymlinksInPath())
    #expect(f.archive.extractionName == "分卷")
    let names = try FileManager.default.contentsOfDirectory(atPath: f.folder.path).sorted()
    #expect(names == (1...13).map { String(format: "分卷.7z.%03d", $0) })
    #expect(try ArchiveInput(f.first).info.st_size == 8192)
    if f.plan.encrypt {
        #expect(throws: ZipError.passwordRequired) { try ArchiveFile(f.second) }
        #expect(throws: ZipError.wrongPassword) { try ArchiveFile(f.second, password: ArchivePassword(UUID().uuidString)) }
    }
    let archive = try ArchiveFile(f.second, password: f.password)
    #expect(archive.members == f.archive.members)
    #expect(archive.namesHidden == f.plan.encryptNames)
    #expect(archive.members.contains { $0.path == "项目/.env" } == f.plan.keepSensitive)
    #expect(Set(archive.members.map(\.path)) == Set(f.plan.included.map(\.path)))
    try archive.extract(["项目"], to: f.output)
    #expect(try Data(contentsOf: f.output.appendingPathComponent(f.sample)) == f.bytes)
    #expect(try Data(contentsOf: f.output.appendingPathComponent("项目/空文件")).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.output.appendingPathComponent("项目/目录/空目录").path).isEmpty)
    let selected = f.root.appendingPathComponent("selected")
    try f.archive.extract([f.sample], to: selected)
    #expect(try Data(contentsOf: selected.appendingPathComponent(f.sample)) == f.bytes)
    #expect(!FileManager.default.fileExists(atPath: selected.appendingPathComponent("项目/空文件").path))
    let preview = try archive.prepare([f.sample], beside: f.output)
    #expect(try Data(contentsOf: preview.root.appendingPathComponent(f.sample)) == f.bytes)
    let export = ExportPlan(rows: archive.members.filter { $0.path == f.sample }, indexes: IndexSet(integer: 0))
    let writer = ExportWriter(zip: archive, plan: export)
    let target = f.root.appendingPathComponent("拖出.bin")
    let item = try #require(export.items[0])
    try await writer.write(item, to: target)
    #expect(try Data(contentsOf: target) == f.bytes)
}

@Test func volumeFailuresAndChanges() throws {
    let f = try VolumeFixture()
    defer { f.clean() }
    let fm = FileManager.default
    let backup = f.root.appendingPathComponent("held")
    for part in [f.first, f.second, f.folder.appendingPathComponent("分卷.7z.013")] {
        try fm.moveItem(at: part, to: backup)
        let entry = part == f.first ? f.second : f.first
        #expect(throws: ZipError.missingVolume(part.lastPathComponent)) { try ArchiveFile(entry) }
        try fm.moveItem(at: backup, to: part)
    }
    let last = f.folder.appendingPathComponent("分卷.7z.013")
    let bytes = try Data(contentsOf: last)
    try bytes.dropLast().write(to: last)
    #expect(throws: ZipError.shortVolume("分卷.7z.013", "分卷.7z.014")) { try ArchiveFile(f.first) }
    try bytes.write(to: last)
    let archive = try ArchiveFile(f.first)
    let second = try Data(contentsOf: f.second)
    try second.write(to: f.second, options: .atomic)
    #expect(throws: ZipError.changed) { try archive.extract([f.sample], to: f.output) }
    #expect(throws: ZipError.changed) { try archive.prepare([f.sample], beside: f.output) }
    var damaged = second
    damaged[819] ^= 1
    try damaged.write(to: f.second)
    #expect(throws: ZipError.volumeData) { try ArchiveFile(f.second) }
    try fm.moveItem(at: f.second, to: backup)
    try fm.createSymbolicLink(at: f.second, withDestinationURL: backup)
    #expect(throws: ZipError.unsafePath("分卷.7z.002")) { try ArchiveFile(f.first) }
    #expect(!fm.fileExists(atPath: f.output.path))
    try f.checkStaging()
}

@Test func volumeChangesWhileUnlocking() throws {
    let f = try VolumeFixture(hidden: true)
    defer { f.clean() }
    let snapshot = try SevenVolumes(f.second)
    #expect(throws: ZipError.passwordRequired) { try ArchiveFile(f.second, volumes: snapshot) }
    // 模拟 Launch Services 在等待输入密码时写入最近使用时间。
    var stamp = timespec()
    #expect(clock_gettime(CLOCK_REALTIME, &stamp) == 0)
    let result = withUnsafeBytes(of: &stamp) {
        setxattr(f.second.path, "com.apple.lastuseddate#PS", $0.baseAddress, $0.count, 0, 0)
    }
    try #require(result == 0)
    let archive = try ArchiveFile(f.second, password: f.password, volumes: snapshot)
    #expect(archive.members == f.archive.members)
    let bytes = try Data(contentsOf: f.second)
    let handle = try FileHandle(forWritingTo: f.second)
    try handle.write(contentsOf: Data([bytes[0] ^ 1]))
    try handle.close()
    #expect(throws: ZipError.changed) { try archive.extract([f.sample], to: f.output) }
    #expect(!FileManager.default.fileExists(atPath: f.output.path))
    try f.checkStaging()
}

@Test @MainActor func volumeOpenAndDrop() async throws {
    let f = try VolumeFixture()
    defer { f.clean() }
    let workspace = Workspace()
    #expect(workspace.receive([f.second, f.first]))
    await workspace.job?.value
    #expect(workspace.archive?.zip.members == f.archive.members)
    #expect(!workspace.receive([f.second, f.folder.appendingPathComponent("另一组.7z.001")]))
    #expect(workspace.issue == ZipError.volumeGroup.errorDescription)
    #expect(!workspace.receive([f.first, f.root.appendingPathComponent(f.sample)]))
    #expect(workspace.plan == nil)
}

@Test func volumeSensitiveChoiceAndProtection() throws {
    let f = try VolumeFixture(hidden: true)
    defer { f.clean() }
    var only = f.plan
    for file in only.sources { only.choices[file.path] = file.sensitive }
    let archive = try only.write(to: f.output, password: f.password)
    #expect(archive.members.map(\.path) == ["项目/.env"])
    let selected = f.root.appendingPathComponent("selected")
    try archive.extract(["项目"], to: selected)
    #expect(try Data(contentsOf: selected.appendingPathComponent("项目/.env")) == Data("FICTION=demo\n".utf8))
    let original = try Data(contentsOf: f.second)
    #expect(throws: ZipError.destination) { try only.write(to: f.folder, password: f.password) }
    #expect(throws: ZipError.destination) { try f.archive.extract(["项目"], to: f.folder) }
    #expect(try Data(contentsOf: f.second) == original)
    only.volumeSize = 0
    #expect(throws: ZipError.volumeSize) { try only.write(to: f.output, password: f.password) }
    try f.checkStaging()
}

@Test func volumeBoundariesAndUnexpectedParts() throws {
    let f = try VolumeFixture()
    defer { f.clean() }
    let fm = FileManager.default
    let extra = f.folder.appendingPathComponent("分卷.7z.014")
    try Data("unrelated".utf8).write(to: extra)
    #expect(throws: ZipError.volumeGroup) { try ArchiveFile(f.first) }
    #expect(throws: ZipError.volumeGroup) { try f.archive.extract([f.sample], to: f.output) }
    #expect(try Data(contentsOf: extra) == Data("unrelated".utf8))
    #expect(throws: ZipError.volumeGroup) { try SevenVolumes.entry([f.folder.appendingPathComponent("a.7z.0001")]) }
    #expect(throws: ZipError.volumeLimit) { try SevenVolumes.entry([f.folder.appendingPathComponent("a.7z.4097")]) }
    let oversized = f.root.appendingPathComponent("oversized")
    try Data().write(to: oversized)
    let handle = try FileHandle(forWritingTo: oversized)
    try handle.truncate(atOffset: UInt64(SevenVolumes.maxParts * 1024 + 1))
    try handle.close()
    #expect(throws: ZipError.volumeLimit) {
        try SevenVolumes.split(oversized, into: f.output, destination: f.output, size: 1024)
    }
    #expect(!fm.fileExists(atPath: f.output.path))
    try f.checkStaging()
}

@Test func volumeCancellation() async throws {
    let f = try VolumeFixture()
    defer { f.clean() }
    let target = f.root.appendingPathComponent("cancelled")
    await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        #expect(throws: CancellationError.self) { try f.plan.write(to: target) }
        #expect(throws: CancellationError.self) { try f.archive.extract([f.sample], to: target) }
    }.value
    await Task { () -> Void in
        #expect(throws: CancellationError.self) {
            try staged(at: target) { payload in
                let first = try SevenVolumes.split(f.first, into: payload, destination: target, size: 1024)
                #expect(try ArchiveInput(first).info.st_size == 1024)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
    }.value
    #expect(!FileManager.default.fileExists(atPath: target.path))
    try f.checkStaging()
}
