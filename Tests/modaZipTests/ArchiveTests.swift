import Foundation
import Testing
import ZIPFoundation
@testable import modaZip

private let samples = [
    ".gitignore": "secrets/\n.env*\n*.tmp\n!important.tmp\n", ".env": "EXAMPLE=fiction",
    "secrets/test.key": "dummy", "secrets/证书.crt": "fixture", "src/main.swift": "print(42)",
    "src/.gitignore": "local\n", "src/local": "ignored", "other.tmp": "skip", "important.tmp": "keep",
    "node_modules/lib": "dependency", "dist/binary": "output", ".git/HEAD": "fake",
    "__MACOSX/junk": "", ".hidden": "hidden", "empty": ""
]
private let sensitive = Set([".env", "secrets/test.key", "secrets/证书.crt"])

private func fixture(_ test: (URL, URL) throws -> Void) throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let root = base.appendingPathComponent("Demo")
    defer { try? manager.removeItem(at: base) }
    for (path, text) in samples {
        let file = root.appendingPathComponent(path)
        try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    try test(base, root)
}

@Test(arguments: Preset.allCases)
func roundTrip(_ preset: Preset) throws {
    try fixture { base, root in
        var plan = try PackagePlan([root])
        plan.apply(preset)
        var expected = Set(samples.keys)
        if preset != .full { expected.subtract(["node_modules/lib", "dist/binary", "__MACOSX/junk"]) }
        if preset == .share { expected.subtract(sensitive.union([".git/HEAD", "src/local", "other.tmp"])) }
        let paths = Set(expected.map { "Demo/" + $0 })
        #expect(Set(plan.included.map(\.path)) == paths)
        let zip = try plan.write(to: base.appendingPathComponent("out.zip"))
        #expect(Set(zip.members.map(\.path)) == paths)
        let output = base.appendingPathComponent("out")
        try zip.extract(paths, to: output)
        let files = try #require(FileManager.default.enumerator(atPath: output.path)?.allObjects as? [String])
        #expect(Set(files.filter { !output.appendingPathComponent($0).hasDirectoryPath }) == paths)
        for name in expected {
            #expect(try Data(contentsOf: output.appendingPathComponent("Demo/" + name)) == Data(samples[name]!.utf8))
        }
    }
}

@Test func explicitSelectionAndReset() throws {
    try fixture { base, root in
        var plan = try PackagePlan([root])
        plan.keepSensitive = true
        #expect(plan.included.filter(\.sensitive).count == sensitive.count)
        plan.choices["Demo/.env"] = false
        #expect(!plan.included.contains { $0.path == "Demo/.env" })
        plan.apply(.share)
        plan.choices["Demo/secrets/test.key"] = true
        #expect(plan.included.filter(\.sensitive).map(\.path) == ["Demo/secrets/test.key"])
        plan.apply(.backup)
        plan.apply(.share)
        #expect(!plan.keepSensitive && plan.included.allSatisfy { !$0.sensitive })
        let explicit = try PackagePlan(sensitive.map { root.appendingPathComponent($0) })
        let zip = try explicit.write(to: base.appendingPathComponent("private.zip"))
        #expect(Set(zip.members.map(\.path)) == [".env", "test.key", "证书.crt"])
        let output = base.appendingPathComponent("subset")
        try zip.extract([".env"], to: output)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == [".env"])
        #expect(try Data(contentsOf: output.appendingPathComponent(".env")) == Data(samples[".env"]!.utf8))
    }
}

@Test func rejectUnsafeInputAndRollback() throws {
    try fixture { base, root in
        let target = base.appendingPathComponent("protected")
        let sentinel = Data([0, 255, 10])
        try sentinel.write(to: target)
        let file = root.appendingPathComponent("src/main.swift")
        let plan = try PackagePlan([file])
        #expect(throws: ZipError.self) { try plan.write(to: target) }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let destination = base.appendingPathComponent("result.zip")
        #expect(throws: ZipError.self) { try plan.write(to: destination) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: target) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path).allSatisfy { !$0.hasPrefix(".modaZip-") })
        for names in [["../escape"], ["/absolute"], ["C:\\bad"], ["a", "A"], ["a/b", "a"], ["link"]] {
            let url = base.appendingPathComponent(UUID().uuidString)
            let archive = try Archive(url: url, accessMode: .create)
            for name in names {
                try archive.addEntry(with: name, type: name == "link" ? .symlink : .file,
                                     uncompressedSize: Int64(1)) { _, _ in Data([65]) }
            }
            #expect(throws: ZipError.self) { try ZipFile(url) }
        }
    }
}

@Test func corruptDataCannotPublishPartialExtraction() throws {
    try fixture { base, _ in
        let url = base.appendingPathComponent("corrupt.zip")
        let archive = try Archive(url: url, accessMode: .create)
        for name in ["first", "second"] {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(4)) { _, _ in Data([0, 17, 99, 255]) }
        }
        let index = try ZipFile(url)
        var bytes = try Data(contentsOf: url)
        let range = try #require(bytes.range(of: Data([0, 17, 99, 255]), options: .backwards))
        bytes[range.lowerBound] = 1
        try bytes.write(to: url)
        let output = base.appendingPathComponent("output")
        #expect(throws: ZipError.self) { try index.extract(["first", "second"], to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}

@Test func cancellationBeforeCommit() async throws {
    try await Task {
        try fixture { base, _ in
            let output = base.appendingPathComponent("cancelled")
            #expect(throws: CancellationError.self) {
                try staged(at: output) { payload in
                    try Data([42]).write(to: payload)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            let remaining = try FileManager.default.contentsOfDirectory(atPath: base.path)
            #expect(remaining == ["Demo"])
        }
    }.value
}
