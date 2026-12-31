import Foundation
import Testing
import zlib
@testable import modaZip

private func withTempDir(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
    #expect(try !FileManager.default.contentsOfDirectory(atPath: dir.path).contains(where: Staging.isDirectoryName))
}

private func gzipData(_ input: Data, mode: String = "wb") throws -> Data {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
    defer { try? FileManager.default.removeItem(at: temp) }
    let file = try #require(gzopen(temp.path, mode))
    let written = input.withUnsafeBytes { bytes in
        input.isEmpty ? 0 : gzwrite(file, bytes.baseAddress, uInt(bytes.count))
    }
    let status = gzclose(file)
    try #require(written == input.count && status == Z_OK)
    return try Data(contentsOf: temp)
}

private func writeRawOctal(_ value: UInt64, into block: inout Data, range: Range<Int>) {
    let digits = range.count - 1
    let encoded = String(value, radix: 8)
    let padded = String(repeating: "0", count: max(0, digits - encoded.count)) + encoded
    let bytes = Array(padded.utf8.suffix(digits))
    for (i, b) in bytes.enumerated() { block[range.lowerBound + i] = b }
    block[range.upperBound - 1] = 0
}

private func finalizeChecksum(_ block: inout Data) {
    block.replaceSubrange(148..<156, with: repeatElement(UInt8(0x20), count: 8))
    let sum = block.reduce(0) { $0 + Int($1) }
    let encoded = String(format: "%06o", sum)
    block.replaceSubrange(148..<154, with: encoded.utf8)
    block[154] = 0
    block[155] = 0x20
}

private func tarHeader(
    name: String,
    prefix: String = "",
    linkName: String = "",
    typeflag: UInt8 = UInt8(ascii: "0"),
    size: Int64 = 0,
    magic: String = "ustar\0",
    version: String = "00",
    rawName: Data? = nil,
    rawSize: Data? = nil
) -> Data {
    var block = Data(count: 512)
    if let rawName {
        block.replaceSubrange(0..<min(100, rawName.count), with: rawName.prefix(100))
    } else {
        let nb = Array(name.utf8)
        block.replaceSubrange(0..<min(100, nb.count), with: nb.prefix(100))
    }
    writeRawOctal(typeflag == UInt8(ascii: "5") ? 0o755 : 0o644, into: &block, range: 100..<108)
    writeRawOctal(0, into: &block, range: 108..<116)
    writeRawOctal(0, into: &block, range: 116..<124)
    if let rawSize {
        block.replaceSubrange(124..<136, with: rawSize.prefix(12))
    } else {
        writeRawOctal(UInt64(max(0, size)), into: &block, range: 124..<136)
    }
    writeRawOctal(1_700_000_000, into: &block, range: 136..<148)
    block[156] = typeflag
    let lb = Array(linkName.utf8)
    if !lb.isEmpty {
        block.replaceSubrange(157..<(157 + min(100, lb.count)), with: lb.prefix(100))
    }
    let mb = Array(magic.utf8)
    block.replaceSubrange(257..<(257 + min(8, mb.count)), with: mb.prefix(8))
    if magic == "ustar\0" {
        let vb = Array(version.utf8)
        block.replaceSubrange(263..<(263 + min(2, vb.count)), with: vb.prefix(2))
    }
    let pb = Array(prefix.utf8)
    if !pb.isEmpty {
        block.replaceSubrange(345..<(345 + min(155, pb.count)), with: pb.prefix(155))
    }
    finalizeChecksum(&block)
    return block
}

private func tarAppend(_ archive: inout Data, header: Data, payload: Data = Data()) {
    archive.append(header)
    if !payload.isEmpty {
        archive.append(payload)
        let pad = (512 - (payload.count % 512)) % 512
        if pad > 0 { archive.append(Data(count: pad)) }
    }
}

private func encodePaxRecord(_ key: String, _ valueBytes: Data) -> Data {
    let prefix = " \(key)="
    let suffix = "\n"
    let baseLen = prefix.utf8.count + valueBytes.count + suffix.utf8.count
    var total = baseLen + 1
    while true {
        let next = String(total).utf8.count + baseLen
        if next == total { break }
        total = next
    }
    var out = Data("\(total)\(prefix)".utf8)
    out.append(valueBytes)
    out.append(contentsOf: suffix.utf8)
    return out
}

private func encodePaxRecord(_ key: String, _ value: String) -> Data {
    encodePaxRecord(key, Data(value.utf8))
}

private func tarTrailer() -> Data { Data(count: 1024) }

private func base256Size(_ value: UInt64) -> Data {
    var out = Data(count: 12)
    out[0] = 0x80
    var v = value
    for i in (1..<12).reversed() {
        out[i] = UInt8(v & 0xff)
        v >>= 8
    }
    return out
}

@Test func tarDirectBrowsePreviewDragAndSelectiveExtract() async throws {
    let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }

    var tar = Data()
    let longPrefix = String(repeating: "a", count: 70)
    let longName = String(repeating: "b", count: 55) + ".txt"
    let ustarLongPath = longPrefix + "/" + longName
    let paxCJKPath = "项目/文档/中文样本📦-" + String(repeating: "长", count: 40) + ".txt"
    let gnuLongPath = "gnu/" + String(repeating: "g", count: 120) + ".txt"
    let dataUstar = Data("ustar-long\n".utf8)
    let dataCJK = Data("你好，TAR 世界\n".utf8)
    let dataGNU = Data("gnu-long-name\n".utf8)
    let dataNested = Data("nested-value\n".utf8)

    // Root "./" directory should be normalized away cleanly once.
    tarAppend(&tar, header: tarHeader(name: "./", typeflag: UInt8(ascii: "5")))
    // Explicit empty directory.
    tarAppend(&tar, header: tarHeader(name: "./empty/", typeflag: UInt8(ascii: "5")))
    // USTAR prefix + name > 100 chars.
    tarAppend(&tar, header: tarHeader(name: longName, prefix: longPrefix, size: Int64(dataUstar.count)), payload: dataUstar)
    // PAX 'g' global header (comment + default path overridden/deleted by 'x').
    let globalPax = encodePaxRecord("comment", "commit-123456") + encodePaxRecord("path", "ignored-global.txt")
    tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/global", typeflag: UInt8(ascii: "g"), size: Int64(globalPax.count)), payload: globalPax)
    // PAX 'x' header with CJK + emoji + >100 bytes + size override (header size = 0) + benign xattr.
    let paxBody = encodePaxRecord("path", paxCJKPath)
        + encodePaxRecord("size", "\(dataCJK.count)")
        + encodePaxRecord("LIBARCHIVE.xattr.user.demo", "1")
        + encodePaxRecord("mtime", "1700000001.5")
    tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/cjk", typeflag: UInt8(ascii: "x"), size: Int64(paxBody.count)), payload: paxBody)
    tarAppend(&tar, header: tarHeader(name: "fallback", size: 0), payload: dataCJK)
    // GNU 'L' longname with trailing NUL (clearing global PAX path so GNU 'L' applies).
    let clearForGNU = encodePaxRecord("path", "")
    tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/clear-gnu", typeflag: UInt8(ascii: "x"), size: Int64(clearForGNU.count)), payload: clearForGNU)
    let gnuNameBytes = Data(gnuLongPath.utf8) + Data([0])
    tarAppend(&tar, header: tarHeader(name: "././@LongLink", typeflag: UInt8(ascii: "L"), size: Int64(gnuNameBytes.count), magic: "ustar  \0"), payload: gnuNameBytes)
    tarAppend(&tar, header: tarHeader(name: "truncated", size: Int64(dataGNU.count), magic: "ustar  \0"), payload: dataGNU)
    // Nested file deleting global PAX path via empty path=.
    let clearGlobal = encodePaxRecord("path", "")
    tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/clear", typeflag: UInt8(ascii: "x"), size: Int64(clearGlobal.count)), payload: clearGlobal)
    tarAppend(&tar, header: tarHeader(name: "./sub/deep/leaf.txt", size: Int64(dataNested.count)), payload: dataNested)
    tar.append(tarTrailer())

    let expectedFiles: [String: Data] = [
        ustarLongPath: dataUstar,
        paxCJKPath: dataCJK,
        gnuLongPath: dataGNU,
        "sub/deep/leaf.txt": dataNested,
    ]
    let gz = try gzipData(tar)

    let cases: [(String, Data, String)] = [
        ("bundle.tar", tar, "bundle"),
        ("bundle.tar.gz", gz, "bundle"),
        ("bundle.TGZ", gz, "bundle"),
    ]
    for (filename, content, expectedStem) in cases {
        let url = dir.appendingPathComponent(filename)
        try content.write(to: url)
        #expect(ArchiveFormat.shouldOpen(url))
        let archive = try ArchiveFile(url)
        #expect(archive.extractionName == expectedStem)

        let index = BrowserIndex(archive)
        #expect(Set(index.rows.filter { !$0.directory }.map(\.path)) == Set(expectedFiles.keys))
        #expect(index.rows.contains { $0.directory && $0.path == "empty" })
        #expect(index.rows.contains { $0.directory && $0.path == "项目/文档" })
        #expect(index.rows.contains { $0.directory && $0.path == "sub/deep" })

        // Quick Look staging writes only the selected file and cleans up on release.
        do {
            let preview = try archive.prepare([paxCJKPath], beside: dir.appendingPathComponent("preview"))
            let stagedFile = preview.root.appendingPathComponent(paxCJKPath)
            #expect(try Data(contentsOf: stagedFile) == dataCJK)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter(Staging.isDirectoryName).count == 1)
            withExtendedLifetime(preview) {}
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter(Staging.isDirectoryName).isEmpty)

        // Selective extraction and full extraction.
        let selectedOut = dir.appendingPathComponent("sel-\(filename)")
        try archive.extract([paxCJKPath, "sub/deep/leaf.txt"], to: selectedOut)
        #expect(try Data(contentsOf: selectedOut.appendingPathComponent(paxCJKPath)) == dataCJK)
        #expect(try Data(contentsOf: selectedOut.appendingPathComponent("sub/deep/leaf.txt")) == dataNested)
        #expect(!FileManager.default.fileExists(atPath: selectedOut.appendingPathComponent(gnuLongPath).path))

        let allOut = dir.appendingPathComponent("all-\(filename)")
        try archive.extract(Set(index.rows.map(\.path)), to: allOut)
        for (path, bytes) in expectedFiles {
            #expect(try Data(contentsOf: allOut.appendingPathComponent(path)) == bytes)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: allOut.appendingPathComponent("empty").path).isEmpty)

        // Drag-out via ExportPlan + ExportWriter.
        let dragRows = index.rows.filter { $0.path == paxCJKPath || $0.path == "sub/deep/leaf.txt" }
        let plan = ExportPlan(rows: dragRows, indexes: IndexSet(dragRows.indices))
        let writer = ExportWriter(zip: archive, plan: plan)
        let dragDir = dir.appendingPathComponent("drag-\(filename)")
        try FileManager.default.createDirectory(at: dragDir, withIntermediateDirectories: false)
        for item in plan.items.values {
            try await writer.write(item, to: dragDir.appendingPathComponent(item.name))
        }
        #expect(try Data(contentsOf: dragDir.appendingPathComponent("sub/deep/leaf.txt")) == dataNested)
        #expect(try Data(contentsOf: dragDir.appendingPathComponent(paxCJKPath)) == dataCJK)
    }
}

@Test func systemTarInteropAndTarGzipCreation() throws {
    try withTempDir { dir in
        let src = dir.appendingPathComponent("Demo")
        let sub = src.appendingPathComponent("资料")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let longDir = src.appendingPathComponent(String(repeating: "d", count: 80))
        try FileManager.default.createDirectory(at: longDir, withIntermediateDirectories: true)
        let longFile = longDir.appendingPathComponent(String(repeating: "f", count: 50) + ".txt")
        let files: [(URL, String)] = [
            (sub.appendingPathComponent("报告📦.txt"), "中文报告\n"),
            (longFile, "long-path-content\n"),
            (src.appendingPathComponent(".env"), "TOKEN=dummy"),
            (src.appendingPathComponent(".hidden"), "visible-hidden"),
            (src.appendingPathComponent(".gitignore"), "*.tmp\n"),
            (src.appendingPathComponent("skip.tmp"), "ignored"),
        ]
        for (url, content) in files { try Data(content.utf8).write(to: url) }

        // Read archives created by /usr/bin/tar.
        for args in [(["-cf", "sys.tar", "Demo"], "sys.tar"), (["-czf", "sys.tar.gz", "Demo"], "sys.tar.gz")] {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.currentDirectoryURL = dir
            proc.environment = ["LANG": "en_US.UTF-8"]
            proc.arguments = args.0
            try proc.run()
            proc.waitUntilExit()
            try #require(proc.terminationStatus == 0)
            let opened = try ArchiveFile(dir.appendingPathComponent(args.1))
            #expect(opened.members.contains { $0.path == "Demo/资料/报告📦.txt" })
            #expect(opened.members.contains { $0.path.hasSuffix(longFile.lastPathComponent) })
        }

        // Create .tar.gz via PackagePlan respecting presets, sensitive files, and rejecting passwords.
        var plan = try PackagePlan([src])
        plan.format = .tarGzip
        #expect(!plan.supportsEncryption)
        #expect(!plan.shouldEncrypt)
        let outShare = dir.appendingPathComponent("share.tar.gz")
        #expect(throws: ZipError.unsupported) {
            try plan.write(to: outShare, password: ArchivePassword("secret"))
        }
        plan.encrypt = true // Ignored for tar.gz.
        let share = try plan.write(to: outShare)
        #expect(share.members.contains { $0.path == "Demo/资料/报告📦.txt" })
        #expect(share.members.contains { $0.path == "Demo/.hidden" })
        #expect(!share.members.contains { $0.path == "Demo/.env" })
        #expect(!share.members.contains { $0.path == "Demo/skip.tmp" })

        plan.apply(.backup)
        plan.format = .tarGzip
        let backup = try plan.write(to: dir.appendingPathComponent("backup.tar.gz"))
        #expect(backup.members.contains { $0.path == "Demo/.env" })
        #expect(backup.members.contains { $0.path == "Demo/skip.tmp" })

        // Verify /usr/bin/tar extracts our generated .tar.gz cleanly.
        let unpacked = dir.appendingPathComponent("unpacked")
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: false)
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xzf", backup.url.path, "-C", unpacked.path]
        try extract.run()
        extract.waitUntilExit()
        try #require(extract.terminationStatus == 0)
        #expect(try Data(contentsOf: unpacked.appendingPathComponent("Demo/资料/报告📦.txt")) == Data("中文报告\n".utf8))
        #expect(try Data(contentsOf: unpacked.appendingPathComponent("Demo/.env")) == Data("TOKEN=dummy".utf8))
    }
}

@Test func plainGzipExact64KiBBoundaryRegression() throws {
    try withTempDir { dir in
        let url = dir.appendingPathComponent("exact.bin.gz")
        let payload = Data(repeating: 0x5a, count: 64 * 1024)
        let part2 = Data("tail".utf8)
        try (gzipData(payload) + gzipData(part2)).write(to: url)
        let archive = try ArchiveFile(url)
        #expect(archive.extractionName == "exact.bin")
        #expect(archive.members.map(\.path) == ["exact.bin"])
        #expect(archive.members.first?.size == Int64(payload.count + part2.count))
        let out = dir.appendingPathComponent("out")
        try archive.extract(["exact.bin"], to: out)
        #expect(try Data(contentsOf: out.appendingPathComponent("exact.bin")) == payload + part2)
    }
}

@Test func tarSecurityRejectsTraversalLinksSpecialsAndNullBytes() throws {
    try withTempDir { dir in
        func assertRejected(_ data: Data, label: String, expectedUnsafe: Bool = true) throws {
            let tarURL = dir.appendingPathComponent("bad.tar")
            try data.write(to: tarURL)
            let gzURL = dir.appendingPathComponent("bad.tar.gz")
            try gzipData(data).write(to: gzURL)
            for url in [tarURL, gzURL] {
                do {
                    _ = try ArchiveFile(url)
                    Issue.record("Expected rejection for \(label) (\(url.lastPathComponent))")
                } catch let error as ZipError {
                    if expectedUnsafe {
                        guard case .unsafePath = error else {
                            Issue.record("Expected unsafePath for \(label), got \(error)")
                            return
                        }
                    }
                }
            }
        }

        // Path traversal, absolute paths, dot segments, backslashes, colons.
        for badPath in ["../escape", "a/../../escape", "./../escape", "a/./b", "/etc/passwd", ".//etc/passwd", "..\\escape", "dir\\file.txt", "C:bad.txt"] {
            var tar = Data()
            tarAppend(&tar, header: tarHeader(name: badPath, size: 1), payload: Data("x".utf8))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "path:\(badPath)")
        }

        // Embedded NUL in PAX path, GNU L longname, and garbage after NUL in ustar name.
        do {
            var tar = Data()
            let pax = encodePaxRecord("path", Data("safe\0evil".utf8))
            tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/n", typeflag: UInt8(ascii: "x"), size: Int64(pax.count)), payload: pax)
            tarAppend(&tar, header: tarHeader(name: "safe", size: 1), payload: Data("x".utf8))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "pax-nul")
        }
        do {
            var tar = Data()
            let long = Data("safe\0evil\0".utf8)
            tarAppend(&tar, header: tarHeader(name: "@LongLink", typeflag: UInt8(ascii: "L"), size: Int64(long.count), magic: "ustar  \0"), payload: long)
            tarAppend(&tar, header: tarHeader(name: "safe", size: 1, magic: "ustar  \0"), payload: Data("x".utf8))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "gnu-L-nul")
        }
        do {
            var tar = Data()
            let name = Data("safe.txt\0../evil".utf8)
            tarAppend(&tar, header: tarHeader(name: "", size: 1, rawName: name), payload: Data("x".utf8))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "ustar-nul-smuggle")
        }

        // Symlinks, hardlinks, device nodes, FIFOs, contiguous/sparse entries.
        for type: Unicode.Scalar in ["1", "2", "3", "4", "6", "7", "S"] {
            var tar = Data()
            tarAppend(&tar, header: tarHeader(name: "entry", linkName: "target", typeflag: UInt8(ascii: type)))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "typeflag:\(type)")
        }

        // Regular file with non-empty header linkname, PAX linkpath, GNU K longlink, or PAX sparse.
        do {
            var tar = Data()
            tarAppend(&tar, header: tarHeader(name: "a.txt", linkName: "b.txt"))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "header-linkname")
        }
        do {
            var tar = Data()
            let pax = encodePaxRecord("linkpath", "b.txt")
            tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/l", typeflag: UInt8(ascii: "x"), size: Int64(pax.count)), payload: pax)
            tarAppend(&tar, header: tarHeader(name: "a.txt"))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "pax-linkpath")
        }
        do {
            var tar = Data()
            let target = Data("other/target.txt\0".utf8)
            tarAppend(&tar, header: tarHeader(name: "@LongLink", typeflag: UInt8(ascii: "K"), size: Int64(target.count), magic: "ustar  \0"), payload: target)
            tarAppend(&tar, header: tarHeader(name: "a.txt", magic: "ustar  \0"))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "gnu-K-longlink")
        }
        do {
            var tar = Data()
            let pax = encodePaxRecord("GNU.sparse.major", "1")
            tarAppend(&tar, header: tarHeader(name: "PaxHeaders.0/s", typeflag: UInt8(ascii: "x"), size: Int64(pax.count)), payload: pax)
            tarAppend(&tar, header: tarHeader(name: "a.txt"))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "pax-sparse")
        }

        // APFS case-insensitive collision, file/dir collision, duplicate path, duplicate root "./".
        for names in [["Readme.md", "readme.md"], ["Dir/a.txt", "dir/b.txt"], ["a", "a/b"], ["a.txt", "a.txt"]] {
            var tar = Data()
            for name in names {
                tarAppend(&tar, header: tarHeader(name: name, size: 1), payload: Data("x".utf8))
            }
            tar.append(tarTrailer())
            try assertRejected(tar, label: "collision:\(names.joined(separator: ","))")
        }
        do {
            var tar = Data()
            tarAppend(&tar, header: tarHeader(name: "./", typeflag: UInt8(ascii: "5")))
            tarAppend(&tar, header: tarHeader(name: "./", typeflag: UInt8(ascii: "5")))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "duplicate-root")
        }
        do {
            var tar = Data()
            tarAppend(&tar, header: tarHeader(name: "", typeflag: UInt8(ascii: "5")))
            tar.append(tarTrailer())
            try assertRejected(tar, label: "empty-dir-name")
        }

        // Renamed malicious .tar.gz disguised as .gz must still be rejected as unsafe tar.
        var evil = Data()
        tarAppend(&evil, header: tarHeader(name: "link", linkName: "/etc/passwd", typeflag: UInt8(ascii: "2")))
        evil.append(tarTrailer())
        let disguised = dir.appendingPathComponent("disguised.gz")
        try gzipData(evil).write(to: disguised)
        #expect(throws: ZipError.unsafePath("link")) { try ArchiveFile(disguised) }
    }
}

@Test func tarCorruptStreamsAndLimits() throws {
    try withTempDir { dir in
        var valid = Data()
        tarAppend(&valid, header: tarHeader(name: "a.txt", size: 4), payload: Data("abcd".utf8))
        valid.append(tarTrailer())

        // Bad checksum.
        var badSum = valid
        badSum[150] = UInt8(ascii: "7")
        let corruptURL = dir.appendingPathComponent("bad.tar")
        for sample in [
            badSum,
            Data(valid.prefix(256)),          // Truncated header.
            Data(valid.prefix(600)),          // Truncated payload/padding.
            Data(valid.dropLast(1024)),       // Missing EOF zero blocks.
            Data(valid.dropLast(512)),        // Only one zero block.
            valid + Data([1]),                // Non-zero trailing garbage.
            valid + Data(count: 100),         // Non-multiple-of-512 trailer.
        ] {
            try sample.write(to: corruptURL)
            #expect(throws: ZipError.invalid) { try ArchiveFile(corruptURL) }
        }

        // Orphaned metadata before EOF.
        var orphan = Data()
        let pax = encodePaxRecord("path", "x.txt")
        tarAppend(&orphan, header: tarHeader(name: "PaxHeaders.0/x", typeflag: UInt8(ascii: "x"), size: Int64(pax.count)), payload: pax)
        orphan.append(tarTrailer())
        try orphan.write(to: corruptURL)
        #expect(throws: ZipError.invalid) { try ArchiveFile(corruptURL) }

        // Non-tar payload named .tar.gz / .tgz must throw invalid (never fall back to plain gzip).
        let nonTarGZ = dir.appendingPathComponent("fake.tar.gz")
        try gzipData(Data("plain text, not tar".utf8)).write(to: nonTarGZ)
        #expect(throws: ZipError.invalid) { try ArchiveFile(nonTarGZ) }
        let nonTarTGZ = dir.appendingPathComponent("fake.tgz")
        try gzipData(Data("plain text, not tar".utf8)).write(to: nonTarTGZ)
        #expect(throws: ZipError.invalid) { try ArchiveFile(nonTarTGZ) }

        // Invalid PAX framing.
        var badPax = Data()
        let badBody = Data("99 path=a\n".utf8)
        tarAppend(&badPax, header: tarHeader(name: "PaxHeaders.0/x", typeflag: UInt8(ascii: "x"), size: Int64(badBody.count)), payload: badBody)
        tarAppend(&badPax, header: tarHeader(name: "a.txt"))
        badPax.append(tarTrailer())
        try badPax.write(to: corruptURL)
        #expect(throws: ZipError.invalid) { try ArchiveFile(corruptURL) }

        // Corrupt gzip CRC after selected file must fail cleanly without leaking staging dirs.
        var multiTar = Data()
        tarAppend(&multiTar, header: tarHeader(name: "first.txt", size: 5), payload: Data("first".utf8))
        tarAppend(&multiTar, header: tarHeader(name: "second.txt", size: 6), payload: Data("second".utf8))
        multiTar.append(tarTrailer())
        var gzBytes = try gzipData(multiTar)
        let gzURL = dir.appendingPathComponent("multi.tar.gz")
        try gzBytes.write(to: gzURL)
        let opened = try ArchiveFile(gzURL)
        gzBytes[gzBytes.count - 8] ^= 1
        try gzBytes.write(to: gzURL, options: .atomic)
        let out = dir.appendingPathComponent("out")
        #expect(throws: ZipError.self) { try opened.prepare(["first.txt"], beside: out) }
        #expect(throws: ZipError.self) { try ArchiveFile(gzURL) }
        #expect(!FileManager.default.fileExists(atPath: out.path))

        // Header claiming size > 2 GiB (base-256 and PAX).
        var huge = Data()
        tarAppend(&huge, header: tarHeader(name: "big.bin", rawSize: base256Size(UInt64(Paths.maxBytes) + 1)))
        huge.append(tarTrailer())
        try huge.write(to: corruptURL)
        #expect(throws: ZipError.limit) { try ArchiveFile(corruptURL) }

        var hugePax = Data()
        let bigPax = encodePaxRecord("size", "\(Paths.maxBytes + 1)")
        tarAppend(&hugePax, header: tarHeader(name: "PaxHeaders.0/b", typeflag: UInt8(ascii: "x"), size: Int64(bigPax.count)), payload: bigPax)
        tarAppend(&hugePax, header: tarHeader(name: "big.bin"))
        hugePax.append(tarTrailer())
        try hugePax.write(to: corruptURL)
        #expect(throws: ZipError.limit) { try ArchiveFile(corruptURL) }

        // Entry count cap (> 20,000 entries).
        var many = Data()
        many.reserveCapacity((Paths.maxCount + 3) * 512)
        for i in 0...Paths.maxCount {
            many.append(tarHeader(name: "f\(i)"))
        }
        many.append(tarTrailer())
        try many.write(to: corruptURL)
        #expect(throws: ZipError.limit) { try ArchiveFile(corruptURL) }

        // Metadata header flood (> 80,000 'x' headers).
        let emptyPaxHeader = tarHeader(name: "PaxHeaders.0/e", typeflag: UInt8(ascii: "x"), size: 0)
        var flood = Data()
        flood.reserveCapacity((TarHeader.maxMetadataRecords + 3) * 512)
        for _ in 0...TarHeader.maxMetadataRecords {
            flood.append(emptyPaxHeader)
        }
        flood.append(tarTrailer())
        try flood.write(to: corruptURL)
        #expect(throws: ZipError.limit) { try ArchiveFile(corruptURL) }

        // Streaming decompression cap (exact boundary via maxBytes, plus real >2 GiB gzip bomb).
        let boundaryLimit: Int64 = 128 * 1024
        var exactTar = Data()
        exactTar.append(Data(count: Int(boundaryLimit)))
        let exactURL = dir.appendingPathComponent("exact.tar.gz")
        try gzipData(exactTar).write(to: exactURL)
        #expect(try TarReader.read(input: ArchiveInput(exactURL), compressed: true, maxBytes: boundaryLimit) { _, _ in }.isEmpty)
        let overURL = dir.appendingPathComponent("over.tar.gz")
        try gzipData(exactTar + Data(count: 512)).write(to: overURL)
        #expect(throws: ZipError.limit) {
            try TarReader.read(input: ArchiveInput(overURL), compressed: true, maxBytes: boundaryLimit) { _, _ in }
        }
        #expect(throws: ZipError.limit) {
            try ArchiveInput(overURL).readGzip(maxBytes: boundaryLimit) { _ in }
        }

        // Real >2 GiB concatenated zero-stream .tar.gz bomb (~2 MiB on disk, >2 GiB decompressed).
        let zeroChunkGZ = try gzipData(Data(count: 16 * 1024 * 1024))
        let bombURL = dir.appendingPathComponent("bomb.tar.gz")
        FileManager.default.createFile(atPath: bombURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: bombURL)
        for _ in 0..<129 { try handle.write(contentsOf: zeroChunkGZ) }
        try handle.close()
        #expect(throws: ZipError.limit) { try ArchiveFile(bombURL) }
    }
}

@Test func tarStartingWithPKOpensAsTarNotZIP() throws {
    try withTempDir { dir in
        let payload = Data("pk-prefixed-content\n".utf8)
        let synthetic: [(file: String, entry: String, magic: String)] = [
            ("ustar-pk.tar", "PK_readme.txt", "ustar\0"),
            ("gnu-pk.tar", "PKGBUILD", "ustar  \0"),
            ("noext-pk", "PKI/cert.pem", "ustar\0"),
        ]
        for item in synthetic {
            var tar = Data()
            tarAppend(&tar, header: tarHeader(name: item.entry, size: Int64(payload.count), magic: item.magic), payload: payload)
            tar.append(tarTrailer())
            let url = dir.appendingPathComponent(item.file)
            try tar.write(to: url)
            let archive = try ArchiveFile(url)
            #expect(archive.members.map(\.path) == [item.entry])
            let out = dir.appendingPathComponent("out-\(item.file)")
            try archive.extract([item.entry], to: out)
            #expect(try Data(contentsOf: out.appendingPathComponent(item.entry)) == payload)
        }

        let src = dir.appendingPathComponent("src")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: false)
        try payload.write(to: src.appendingPathComponent("PK_readme.txt"))
        for format in ["ustar", "gnutar"] {
            let outTar = dir.appendingPathComponent("sys-\(format).tar")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            proc.arguments = ["--format=\(format)", "-cf", outTar.path, "-C", src.path, "PK_readme.txt"]
            try proc.run()
            proc.waitUntilExit()
            try #require(proc.terminationStatus == 0)
            let archive = try ArchiveFile(outTar)
            #expect(archive.members.map(\.path) == ["PK_readme.txt"])
            let out = dir.appendingPathComponent("sys-out-\(format)")
            try archive.extract(["PK_readme.txt"], to: out)
            #expect(try Data(contentsOf: out.appendingPathComponent("PK_readme.txt")) == payload)
        }
    }
}

@Test func ustarHeaderAcceptsSizesUpToTwoGiBAndEightGiBMinusOne() throws {
    let validSizes: [Int64] = [1 << 30, Paths.maxBytes, Int64(0o77_777_777_777)]
    for size in validSizes {
        let header = try makeUstarHeader(name: "large.bin", prefix: "", mode: 0o600, size: size,
                                         mtime: 1_700_000_000, typeflag: UInt8(ascii: "0"))
        #expect(TarHeader.hasUstarMagicAndValidChecksum(header))
        #expect(try TarHeader.parseSize(header[124..<136], maxBytes: Int64.max) == size)
    }
    for invalidSize: Int64 in [-1, Int64(0o77_777_777_777) + 1] {
        #expect(throws: ZipError.limit) {
            try makeUstarHeader(name: "large.bin", prefix: "", mode: 0o600, size: invalidSize,
                                mtime: 1_700_000_000, typeflag: UInt8(ascii: "0"))
        }
    }
}

@Test func tarGzipSaveFilenameNormalization() {
    #expect(TarGzipSaveDelegate.normalize("release") == "release.tar.gz")
    #expect(TarGzipSaveDelegate.normalize("release.tar") == "release.tar.gz")
    #expect(TarGzipSaveDelegate.normalize("release.gz") == "release.tar.gz")
    #expect(TarGzipSaveDelegate.normalize("release.gzip") == "release.tar.gz")
    #expect(TarGzipSaveDelegate.normalize("release.tar.gz") == "release.tar.gz")
    #expect(TarGzipSaveDelegate.normalize("release.TAR.GZ") == "release.TAR.GZ")
    #expect(TarGzipSaveDelegate.normalize("release.tgz") == "release.tgz")
    #expect(TarGzipSaveDelegate.normalize("release.TGZ") == "release.TGZ")
    #expect(TarGzipSaveDelegate.normalize("") == "")
}
