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

@Test(arguments: Preset.allCases, [false, true])
func roundTrip(_ preset: Preset, _ encrypt: Bool) throws {
    try fixture { base, root in
        var plan = try PackagePlan([root])
        plan.encrypt = encrypt
        plan.apply(preset)
        #expect(plan.encrypt == encrypt)
        var expected = Set(samples.keys)
        if preset != .full { expected.subtract(["node_modules/lib", "dist/binary", "__MACOSX/junk"]) }
        if preset == .share { expected.subtract(sensitive.union([".git/HEAD", "src/local", "other.tmp"])) }
        let paths = Set(expected.map { "Demo/" + $0 })
        #expect(Set(plan.included.map(\.path)) == paths)
        let password = encrypt ? try ArchivePassword(UUID().uuidString) : nil
        let zip = try plan.write(to: base.appendingPathComponent("out.zip"), password: password)
        #expect((zip.password != nil) == encrypt)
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

@Test(arguments: [OutputFormat.zip, .sevenZip])
func encryptedSensitiveChoicesOverrideIgnoreRules(_ format: OutputFormat) throws {
    try fixture { base, root in
        var plan = try PackagePlan([root])
        plan.format = format
        plan.hideNames = format == .sevenZip
        plan.encrypt = true
        plan.keepSensitive = true
        let password = try ArchivePassword(UUID().uuidString)
        let all = try plan.write(to: base.appendingPathComponent("keep." + format.rawValue), password: password)
        let secrets = Set(sensitive.map { "Demo/" + $0 })
        #expect(secrets.isSubset(of: Set(all.members.map(\.path))))
        plan.apply(.share)
        for source in plan.sources { plan.choices[source.path] = source.sensitive }
        let only = try plan.write(to: base.appendingPathComponent("only." + format.rawValue), password: password)
        #expect(Set(only.members.map(\.path)) == secrets)
        let output = base.appendingPathComponent("selected")
        try only.extract(["Demo"], to: output)
        for key in sensitive {
            #expect(try Data(contentsOf: output.appendingPathComponent("Demo/" + key)) == Data(samples[key]!.utf8))
        }
    }
}

@Test(arguments: [false, true, nil] as [Bool?])
func sevenRoundTrip(_ hidden: Bool?) throws {
    try fixture { base, root in
        let path = "Demo/目录/样本📦.txt"
        let sample = Data(String(repeating: "中文内容\n", count: 4096).utf8)
        let empty = root.appendingPathComponent("目录/空文件夹")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try sample.write(to: base.appendingPathComponent(path))
        var plan = try PackagePlan([root])
        plan.format = .sevenZip
        plan.encrypt = hidden != nil
        plan.hideNames = hidden == true
        let password = plan.encrypt ? try ArchivePassword(UUID().uuidString + "中文📦") : nil
        let url = base.appendingPathComponent("测试.7z")
        let archive = try plan.write(to: url, password: password)
        #expect(archive.namesHidden == plan.hideNames)
        #expect(plan.included.allSatisfy { !$0.sensitive })
        #expect(Set(archive.members.map(\.path)) == Set(plan.included.map(\.path)))
        if plan.encrypt {
            #expect(throws: ZipError.passwordRequired) { try ArchiveFile(url) }
            #expect(throws: ZipError.wrongPassword) { try ArchiveFile(url, password: ArchivePassword(UUID().uuidString)) }
        }
        let reopened = try ArchiveFile(url, password: password)
        let out = base.appendingPathComponent("output")
        try reopened.extract(["Demo"], to: out)
        #expect(try Data(contentsOf: out.appendingPathComponent(path)) == sample)
        #expect(try Data(contentsOf: out.appendingPathComponent("Demo/empty")).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.appendingPathComponent("Demo/目录/空文件夹").path).isEmpty)
        #expect(throws: ZipError.destination) { try archive.extract([path], to: out) }
        let selection = base.appendingPathComponent("selection")
        try archive.extract([path], to: selection)
        #expect(try Data(contentsOf: selection.appendingPathComponent(path)) == sample)
        #expect(!FileManager.default.fileExists(atPath: selection.appendingPathComponent("Demo/empty").path))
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
            #expect(throws: ZipError.self) { try ArchiveFile(url) }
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
        let index = try ArchiveFile(url)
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

@Test func ignoreRulesFollowSourceVolume() throws {
    try fixture { base, root in
        let rules = "PRIVATE/\n*.TEMP\n.env\n"
        try Data(rules.utf8).write(to: root.appendingPathComponent(".gitignore"))
        let privateFiles = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: privateFiles, withIntermediateDirectories: false)
        let names = ["private/unpublished.txt", "tracking.temp", "UPPER.TEMP"]
        for name in names { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
        let volume = try root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let sensitiveNames = try #require(volume.volumeSupportsCaseSensitiveNames as Bool?)
        #expect(try Source.ignored(names, in: root, caseSensitive: true) == ["UPPER.TEMP"])
        #expect(try Source.ignored(names, in: root, caseSensitive: false) == Set(names))
        var plan = try PackagePlan([root])
        let zip = try plan.write(to: base.appendingPathComponent("share.zip"))
        for name in names {
            let included = zip.members.contains { $0.path == "Demo/" + name }
            #expect(included == (sensitiveNames && name != "UPPER.TEMP"))
        }
        plan.choices["Demo/UPPER.TEMP"] = true
        plan.keepSensitive = true
        #expect(plan.included.contains { $0.path == "Demo/UPPER.TEMP" })
        #expect(plan.included.contains { $0.path == "Demo/.env" })
    }
}

@Test(arguments: ["ditto", "zip"])
func systemZipPaths(_ tool: String) throws {
    try fixture { base, _ in
        let folder = base.appendingPathComponent("资料")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let names = ["中文证书.crt", "Café📦.txt"]
        for name in names { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let process = Process()
        process.currentDirectoryURL = base
        process.environment = ["HOME": base.path, "LANG": "en_US.UTF-8"]
        process.executableURL = URL(fileURLWithPath: "/usr/bin/" + tool)
        process.arguments = tool == "ditto" ? ["-c", "-k", "--sequesterRsrc", "--keepParent", "资料", "demo.zip"]
                                            : ["-q", "-r", "demo.zip", "资料"]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        let zip = try ArchiveFile(base.appendingPathComponent("demo.zip"))
        let matches = zip.members.filter { $0.path.hasPrefix("资料/") && $0.path.localizedStandardContains("证书") }
        #expect(matches.map(\.path) == ["资料/中文证书.crt"])
        #expect(zip.members.contains { $0.path == "资料/Café📦.txt" })
        let output = base.appendingPathComponent("selected")
        try zip.extract(Set(matches.map(\.path)), to: output)
        let extracted = output.appendingPathComponent("资料")
        #expect(try FileManager.default.contentsOfDirectory(atPath: extracted.path) == [names[0]])
        #expect(try Data(contentsOf: extracted.appendingPathComponent(names[0])) == Data(names[0].utf8))
        var draft = ZIPDraft(zip)
        try draft.apply(.add(folder.appendingPathComponent(names[0]), "资料/副本"))
        let edited = try draft.save()
        #expect(edited.members.dropLast() == zip.members[...])
        #expect(edited.members.last?.path == "资料/副本")
    }
}

@Test func interruptedPayloadsStayOutOfArchives() throws {
    try fixture { base, root in
        let output = root.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let first = try PackagePlan([root]).write(to: output.appendingPathComponent("first.zip"))
        #expect(first.members.contains { $0.path == "Demo/exports" && $0.directory })
        try FileManager.default.removeItem(at: first.url)
        let emptyOutputPlan = try PackagePlan([root])
        let scratch = output.appendingPathComponent(".modaZip-\(UUID())")
        let payload = scratch.appendingPathComponent("payload")
        let userFiles = ["payload", ".modaZip-my-notes/payload", ".modaZip-\(UUID())/notes.txt"]
        for name in userFiles {
            let file = output.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: file)
        }
        #expect(throws: ZipError.self) { try emptyOutputPlan.write(to: first.url) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        let secret = Data("PK\u{3}\u{4}demo-private-backup".utf8)
        try secret.write(to: payload)
        #expect(try PackagePlan([payload]).sources.isEmpty)
        try staged(at: output.appendingPathComponent("extracted")) { pending in
            try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
            try secret.write(to: pending.appendingPathComponent("unfinished.txt"))
            var plan = try PackagePlan([output])
            let expected = Set(userFiles.map { "exports/" + $0 })
            for preset in Preset.allCases {
                plan.apply(preset)
                #expect(Set(plan.included.map(\.path)) == expected)
            }
            let share = try PackagePlan([root]).write(to: output.appendingPathComponent("share.zip"))
            let entries = share.members.filter { $0.path.hasPrefix("Demo/exports/") }
            #expect(Set(entries.map(\.path)) == Set(expected.map { "Demo/" + $0 }))
            let result = base.appendingPathComponent("result")
            try share.extract(Set(share.members.map(\.path)), to: result)
            for name in userFiles {
                let file = result.appendingPathComponent("Demo/exports/" + name)
                #expect(try Data(contentsOf: file) == Data(name.utf8))
            }
        }
        #expect(try Data(contentsOf: payload) == secret)
    }
}

@Test(arguments: [false, true])
func unicodePathMetadataAndLegacyFallback(_ explicitParent: Bool) throws {
    try fixture { base, _ in
        let url = base.appendingPathComponent("names.zip")
        let archive = try Archive(url: url, accessMode: .create)
        let second = "资料/other.txt"
        for name in ["x.txt", second] {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(1)) { _, _ in
                Data([name == second ? 43 : 42])
            }
        }
        if explicitParent {
            try archive.addEntry(with: "资料/", type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }
        }
        // 第一项为 CP437 的 é.txt，在中央目录插入带原始文件名 CRC 的 Unicode 路径。
        var original = try Data(contentsOf: url)
        let start = try #require(original.range(of: Data([0x50, 0x4b, 1, 2]))?.lowerBound)
        original[7] &= ~0x08
        original[start + 9] &= ~0x08
        original[30] = 0x82
        original[start + 46] = 0x82
        let crc = original[(start + 46)..<(start + 51)].crc32(checksum: 0)
        func write(_ path: String, checksum: UInt32) throws {
            var data = original
            var field = Data([0x75, 0x70, UInt8(5 + path.utf8.count), 0, 1])
            field.append(contentsOf: withUnsafeBytes(of: checksum.littleEndian) { Array($0) })
            field.append(contentsOf: path.utf8)
            data[start + 30] += UInt8(field.count)
            data[data.count - 10] += UInt8(field.count)
            data.insert(contentsOf: field, at: start + 51)
            try data.write(to: url)
        }
        try write("资料/原名.txt", checksum: crc)
        let zip = try ArchiveFile(url)
        #expect(zip.members.first?.path == "资料/原名.txt")
        #expect(try ArchiveFile(url, encoding: .gbk).members == zip.members)
        #expect(zip.nameEncoding == nil)
        let selected = base.appendingPathComponent("selected")
        try zip.extract(["资料/原名.txt"], to: selected)
        #expect(try Data(contentsOf: selected.appendingPathComponent("资料/原名.txt")) == Data([42]))
        #expect(!FileManager.default.fileExists(atPath: selected.appendingPathComponent(second).path))
        let output = base.appendingPathComponent("output")
        #expect(BrowserIndex(zip).rows.filter(\.directory).map(\.path) == ["资料"])
        try zip.extract(["资料"], to: output)
        #expect(try Data(contentsOf: output.appendingPathComponent("资料/原名.txt")) == Data([42]))
        #expect(try Data(contentsOf: output.appendingPathComponent(second)) == Data([43]))
        try write("ignored.txt", checksum: crc ^ 1)
        #expect(try ArchiveFile(url).members.first?.path == "é.txt")
        for unsafe in ["../escape", "资料/OTHER.txt"] {
            try write(unsafe, checksum: crc)
            #expect(throws: ZipError.self) { try ArchiveFile(url) }
        }
    }
}
