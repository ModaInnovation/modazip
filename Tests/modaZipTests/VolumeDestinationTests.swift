import Foundation
import Testing
@testable import modaZip

@Test(arguments: [false, true])
func volumeDestinationDuringWrite(split: Bool) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let first = root.appendingPathComponent("A")
    let second = root.appendingPathComponent("B")
    try fm.createDirectory(at: first, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: second, withIntermediateDirectories: false)
    for parent in [first, second] {
        try Data(parent.lastPathComponent.utf8).write(to: parent.appendingPathComponent("existing"))
    }
    var before = stat()
    try #require(lstat(second.path, &before) == 0)
    let source = root.appendingPathComponent("跨卷.bin")
    var bytes = Data(count: 3 * 1024 * 1024)
    bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    try bytes.write(to: source)
    let link = root.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: first)
    let target = link.appendingPathComponent(split ? "Archive" : "Archive.7z")
    var plan = try PackagePlan([source])
    plan.format = .sevenZip
    plan.volumeSize = split ? 128 * 1024 : nil

    // 独立观察 SDK 首次写入，避免并发测试占用主线程时错过整个压缩过程。
    let replacement = root.appendingPathComponent("replacement")
    try fm.createSymbolicLink(at: replacement, withDestinationURL: second)
    let switchLink = DispatchWorkItem {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let names = (try? fm.contentsOfDirectory(atPath: first.path)) ?? []
            for name in names where Staging.isDirectoryName(name) {
                let file = first.appendingPathComponent(name).appendingPathComponent(Staging.payload)
                var info = stat()
                if lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 1024 {
                    rename(replacement.path, link.path)
                    return
                }
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
    DispatchQueue.global(qos: .userInitiated).async(execute: switchLink)
    let result = Result { try plan.write(to: target) }
    switchLink.wait()
    try #require(link.resolvingSymlinksInPath().path == second.resolvingSymlinksInPath().path)
    #expect(throws: ZipError.destination) { try result.get() }
    for parent in [first, second] {
        #expect(try fm.contentsOfDirectory(atPath: parent.path) == ["existing"])
        #expect(try Data(contentsOf: parent.appendingPathComponent("existing")) == Data(parent.lastPathComponent.utf8))
    }
    // 在 B 创建后又删除暂存也会修改目录时间。
    var after = stat()
    try #require(lstat(second.path, &after) == 0)
    #expect(after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec)
    #expect(after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec)
    #expect(try Data(contentsOf: source) == bytes)

    // 用户重新选择稳定的链接时，单卷和分卷都能正常交付。
    let stable = try plan.write(to: target)
    let expected = second.appendingPathComponent(split ? "Archive/Archive.7z.001" : "Archive.7z")
    #expect(stable.url.resolvingSymlinksInPath() == expected.resolvingSymlinksInPath())
    let output = root.appendingPathComponent("selected")
    try stable.extract([source.lastPathComponent], to: output)
    #expect(try Data(contentsOf: output.appendingPathComponent(source.lastPathComponent)) == bytes)
}

@Test func volumeParentReplacedAtSamePath() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let original = root.appendingPathComponent("original")
    let moved = root.appendingPathComponent("moved")
    let target = original.appendingPathComponent("Archive")
    try fm.createDirectory(at: original, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let sentinel = Data("keep".utf8)
    var replacement: URL?
    #expect(throws: ZipError.destination) {
        try staged(at: target) { payload in
            try Data("pending".utf8).write(to: payload)
            try fm.moveItem(at: original, to: moved)
            try fm.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
            try sentinel.write(to: payload)
            replacement = payload
        }
    }
    let kept = try #require(replacement)
    #expect(try Data(contentsOf: kept) == sentinel)
    #expect(try fm.contentsOfDirectory(atPath: moved.path).isEmpty)
    #expect(!fm.fileExists(atPath: target.path))
}
