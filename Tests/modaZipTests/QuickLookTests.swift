import AppKit
import Foundation
import ModaZipCore
import ModaZipQuickLookKit
import Testing
import ZIPFoundation
import zlib
@testable import modaZip

private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func fixture(_ name: String, _ ext: String) throws -> URL {
    try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
}

private func withTempDir(_ body: (URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory
        .resolvingSymlinksInPath()
        .appendingPathComponent("modazip-ql-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    try body(dir)
}

private func gzipBytes(_ input: Data) throws -> Data {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gz")
    defer { try? FileManager.default.removeItem(at: temp) }
    let file = try #require(gzopen(temp.path, "wb"))
    let written = input.withUnsafeBytes { bytes in
        input.isEmpty ? 0 : gzwrite(file, bytes.baseAddress, uInt(bytes.count))
    }
    let status = gzclose(file)
    try #require(written == input.count && status == Z_OK)
    return try Data(contentsOf: temp)
}

private func makeTarArchive(_ entries: [(name: String, data: Data, typeflag: UInt8, linkName: String)]) -> Data {
    func writeOctal(_ value: UInt64, into block: inout Data, range: Range<Int>) {
        let digits = range.count - 1
        let encoded = String(value, radix: 8)
        let padded = String(repeating: "0", count: max(0, digits - encoded.count)) + encoded
        let bytes = Array(padded.utf8.suffix(digits))
        for (i, b) in bytes.enumerated() { block[range.lowerBound + i] = b }
        block[range.upperBound - 1] = 0
    }

    var tar = Data()
    for entry in entries {
        var block = Data(count: 512)
        let nameBytes = Array(entry.name.utf8)
        block.replaceSubrange(0..<min(100, nameBytes.count), with: nameBytes.prefix(100))
        writeOctal(entry.typeflag == UInt8(ascii: "5") ? 0o755 : 0o644, into: &block, range: 100..<108)
        writeOctal(0, into: &block, range: 108..<116)
        writeOctal(0, into: &block, range: 116..<124)
        writeOctal(UInt64(entry.data.count), into: &block, range: 124..<136)
        writeOctal(1_700_000_000, into: &block, range: 136..<148)
        block.replaceSubrange(148..<156, with: repeatElement(UInt8(0x20), count: 8))
        block[156] = entry.typeflag
        let linkBytes = Array(entry.linkName.utf8)
        if !linkBytes.isEmpty {
            block.replaceSubrange(157..<(157 + min(100, linkBytes.count)), with: linkBytes.prefix(100))
        }
        block.replaceSubrange(257..<263, with: "ustar\0".utf8)
        block.replaceSubrange(263..<265, with: "00".utf8)
        let sum = block.reduce(0) { $0 + Int($1) }
        let encoded = String(format: "%06o", sum)
        block.replaceSubrange(148..<154, with: encoded.utf8)
        block[154] = 0
        block[155] = 0x20
        tar.append(block)
        if !entry.data.isEmpty {
            tar.append(entry.data)
            let pad = (512 - (entry.data.count % 512)) % 512
            if pad > 0 { tar.append(Data(count: pad)) }
        }
    }
    tar.append(Data(count: 1024))
    return tar
}

private func makeLegacyGBKZip(at url: URL) throws {
    let documents: [UInt8] = [0xcf, 0xee, 0xc4, 0xbf, 47] // 项目/
    let firstName = documents + [0xcb, 0xb5, 0xc3, 0xf7] + Array(".txt".utf8) // 说明.txt
    let secondName: [UInt8] = [0xc2, 0xa9] + Array(".txt".utf8) // ©.txt in UTF-8, 漏.txt in GBK
    let thirdName = Array("漏.txt".utf8) // forces collision under automatic UTF-8? Wait: check distinct GBK pair
    let archive = try Archive(url: url, accessMode: .create)
    for (index, bytes) in [firstName, secondName, thirdName].enumerated() {
        let placeholder = String(repeating: "x", count: bytes.count)
        let data = Data([UInt8(index + 1), 2, 3])
        try archive.addEntry(with: placeholder, type: .file, uncompressedSize: Int64(data.count)) { _, _ in data }
    }
    var data = try Data(contentsOf: url)
    var offset = Int(data.dword(data.count - 6))
    for (index, bytes) in [firstName, secondName, thirdName].enumerated() {
        let length = data.word(offset + 28)
        try #require(length == bytes.count)
        let local = Int(data.dword(offset + 42))
        if index != 2 {
            data[local + 7] &= ~8
            data[offset + 9] &= ~8
        }
        data.replaceSubrange((local + 30)..<(local + 30 + length), with: bytes)
        data.replaceSubrange((offset + 46)..<(offset + 46 + length), with: bytes)
        offset += 46 + length + data.word(offset + 30) + data.word(offset + 32)
    }
    try data.write(to: url)
}

@Test func quickLookInspectsPlainZIPWithImplicitFoldersAndGBK() throws {
    try withTempDir { dir in
        let zipURL = dir.appendingPathComponent("sample.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        try archive.addEntry(with: "docs/guide.md", type: .file, uncompressedSize: Int64(10)) { _, _ in Data("0123456789".utf8) }
        try archive.addEntry(with: "src/app.swift", type: .file, uncompressedSize: Int64(5)) { _, _ in Data("hello".utf8) }
        try archive.addEntry(with: "empty/", type: .directory, uncompressedSize: Int64(0)) { _, _ in Data() }

        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let report = ArchivePreviewInspector.inspect(zipURL)
        let after = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(before == after)
        #expect(report.fileName == "sample.zip")
        #expect(report.format == .zip)
        #expect(report.formatBadge == "ZIP")
        #expect(report.archiveSize != nil)

        guard case .loaded(let contents) = report.state else {
            Issue.record("Expected loaded ZIP state, got \(report.state)")
            return
        }
        #expect(contents.fileCount == 2)
        #expect(contents.folderCount == 3) // docs, empty, src
        #expect(contents.totalRowCount == 5)
        #expect(contents.totalUncompressedSize == 15)
        #expect(contents.truncatedRowCount == 0)
        #expect(contents.detectedEncoding == nil)
        #expect(contents.visibleRows.map(\.path) == ["docs", "docs/guide.md", "empty", "src", "src/app.swift"])
        #expect(contents.visibleRows.map(\.isDirectory) == [true, false, true, true, false])

        // Unmarked GBK ZIP reports detectedEncoding == .automatic (UTF-8 wins for ©.txt, GBK decodes 项目/说明.txt).
        let gbkURL = dir.appendingPathComponent("legacy.zip")
        try makeLegacyGBKZip(at: gbkURL)
        let gbkReport = ArchivePreviewInspector.inspect(gbkURL)
        guard case .loaded(let gbkContents) = gbkReport.state else {
            Issue.record("Expected loaded GBK/UTF-8 zip under automatic encoding, got \(gbkReport.state)")
            return
        }
        #expect(gbkContents.detectedEncoding == .automatic)
        #expect(gbkContents.visibleRows.map(\.path) == ["项目", "项目/说明.txt", "©.txt", "漏.txt"])

        // Valid GBK recovery without conflict: two unmarked entries whose automatic decode collides, GBK separates.
        let recoverableURL = dir.appendingPathComponent("recoverable-gbk.zip")
        let left: [UInt8] = [0xc3, 0xa9, 47] + Array("one.txt".utf8) // é/one.txt vs 茅/one.txt
        let right: [UInt8] = [0xa8, 0xa6, 47] + Array("two.txt".utf8) // é/two.txt in GBK
        let recoverable = try Archive(url: recoverableURL, accessMode: .create)
        for bytes in [left, right] {
            let name = String(repeating: "x", count: bytes.count)
            try recoverable.addEntry(with: name, type: .file, uncompressedSize: Int64(1)) { _, _ in Data([42]) }
        }
        var raw = try Data(contentsOf: recoverableURL)
        var off = Int(raw.dword(raw.count - 6))
        for bytes in [left, right] {
            let len = raw.word(off + 28)
            let local = Int(raw.dword(off + 42))
            raw[local + 7] &= ~8
            raw[off + 9] &= ~8
            raw.replaceSubrange((local + 30)..<(local + 30 + len), with: bytes)
            raw.replaceSubrange((off + 46)..<(off + 46 + len), with: bytes)
            off += 46 + len + raw.word(off + 30) + raw.word(off + 32)
        }
        try raw.write(to: recoverableURL)
        let recovered = ArchivePreviewInspector.inspect(recoverableURL)
        guard case .loaded(let recoveredContents) = recovered.state else {
            Issue.record("Expected GBK recovery, got \(recovered.state)")
            return
        }
        #expect(recoveredContents.detectedEncoding == .gbk)
        #expect(recoveredContents.visibleRows.map(\.path).contains("茅/one.txt"))
        #expect(recoveredContents.visibleRows.map(\.path).contains("é/two.txt"))
    }
}

@Test(arguments: ["7z", "rar"], ["ordinary", "solid", "stored"])
func quickLookInspectsSevenZipAndRARFixtures(_ ext: String, _ kind: String) throws {
    let url = try fixture(kind, ext)
    let report = ArchivePreviewInspector.inspect(url)
    #expect(report.format == (ext == "7z" ? .sevenZip : .rar))
    #expect(report.formatBadge == (ext == "7z" ? "7Z" : "RAR"))
    #expect(report.archiveSize != nil)
    guard case .loaded(let contents) = report.state else {
        Issue.record("Expected loaded state for \(kind).\(ext), got \(report.state)")
        return
    }
    if kind == "stored" {
        #expect(contents.fileCount == 1)
        #expect(contents.folderCount == 1)
        #expect(contents.totalRowCount == 2)
        #expect(contents.truncatedRowCount == 0)
        #expect(contents.visibleRows.contains { $0.path == "项目/First.txt" })
    } else {
        #expect(contents.fileCount == 7)
        #expect(contents.folderCount == 4)
        #expect(contents.totalRowCount == 11)
        #expect(contents.truncatedRowCount == 0)
        #expect(contents.visibleRows.contains { $0.path == "项目/文档/样本.txt" })
    }
}

@Test func quickLookInspectsLegacyRAR() throws {
    let report = ArchivePreviewInspector.inspect(try fixture("legacy-stored", "rar"))
    #expect(report.format == .rar)
    #expect(report.formatBadge == "RAR")
    guard case .loaded(let contents) = report.state else {
        Issue.record("Expected loaded legacy RAR state, got \(report.state)")
        return
    }
    #expect(contents.fileCount == 1)
    #expect(contents.visibleRows.first?.path == "First.txt")
}

@Test func quickLookInspectsTarTarGzTgzAndGzip() throws {
    try withTempDir { dir in
        let tarData = makeTarArchive([
            ("project/", Data(), UInt8(ascii: "5"), ""),
            ("project/README.md", Data("hello tar\n".utf8), UInt8(ascii: "0"), ""),
            ("project/notes/说明.txt", Data("hi".utf8), UInt8(ascii: "0"), ""),
        ])
        let gzTar = try gzipBytes(tarData)

        let cases: [(String, Data, ArchiveFormat, String)] = [
            ("bundle.tar", tarData, .tar, "TAR"),
            ("bundle.tar.gz", gzTar, .tarGzip, "TAR.GZ"),
            ("bundle.tgz", gzTar, .tarGzip, "TGZ"),
        ]
        for (name, bytes, expectedFormat, expectedBadge) in cases {
            let url = dir.appendingPathComponent(name)
            try bytes.write(to: url)
            let report = ArchivePreviewInspector.inspect(url)
            #expect(report.format == expectedFormat)
            #expect(report.formatBadge == expectedBadge)
            guard case .loaded(let contents) = report.state else {
                Issue.record("Expected loaded state for \(name), got \(report.state)")
                return
            }
            #expect(contents.fileCount == 2)
            #expect(contents.folderCount == 2) // project, project/notes
            #expect(contents.totalUncompressedSize == 12)
        }

        // Plain concatenated gzip streams merge into one logical file.
        let part1 = try gzipBytes(Data("hello ".utf8))
        let part2 = try gzipBytes(Data("gzip!".utf8))
        let gzURL = dir.appendingPathComponent("export.json.gz")
        try (part1 + part2).write(to: gzURL)
        let gzReport = ArchivePreviewInspector.inspect(gzURL)
        #expect(gzReport.format == .gzip)
        #expect(gzReport.formatBadge == "GZ")
        guard case .loaded(let gzContents) = gzReport.state else {
            Issue.record("Expected loaded plain gzip state, got \(gzReport.state)")
            return
        }
        #expect(gzContents.fileCount == 1)
        #expect(gzContents.folderCount == 0)
        #expect(gzContents.totalUncompressedSize == 11)
        #expect(gzContents.visibleRows.first?.name == "export.json")
    }
}

@Test func quickLookHandlesEncryptedArchives() throws {
    try withTempDir { dir in
        // AES-256 ZIP created via PackagePlan
        let sample = dir.appendingPathComponent("secret.txt")
        try Data("top-secret".utf8).write(to: sample)
        var plan = try PackagePlan([sample])
        plan.format = .zip
        plan.encrypt = true
        let aesURL = dir.appendingPathComponent("aes.zip")
        _ = try plan.write(to: aesURL, password: ArchivePassword("TestPass123!"))
        let aesReport = ArchivePreviewInspector.inspect(aesURL)
        #expect(aesReport.format == .zip)
        #expect(aesReport.state == .failure(.passwordRequired))

        // Synthetic ZipCrypto flag (bit 0 set, method != 99) -> .encrypted
        let zipCryptoURL = dir.appendingPathComponent("zipcrypto.zip")
        let plain = try Archive(url: zipCryptoURL, accessMode: .create)
        try plain.addEntry(with: "a.txt", type: .file, uncompressedSize: Int64(3)) { _, _ in Data("abc".utf8) }
        var bytes = try Data(contentsOf: zipCryptoURL)
        let cdOffset = Int(bytes.dword(bytes.count - 6))
        let localOffset = Int(bytes.dword(cdOffset + 42))
        bytes[localOffset + 6] |= 0x01
        bytes[cdOffset + 8] |= 0x01
        try bytes.write(to: zipCryptoURL)
        let cryptoReport = ArchivePreviewInspector.inspect(zipCryptoURL)
        #expect(cryptoReport.format == .zip)
        #expect(cryptoReport.state == .failure(.encrypted))

        // 7z encrypted & header-encrypted
        for name in ["encrypted", "private"] {
            let report = ArchivePreviewInspector.inspect(try fixture(name, "7z"))
            #expect(report.format == .sevenZip)
            #expect(report.state == .failure(.passwordRequired))
        }

        // RAR encrypted & header-encrypted
        for name in ["encrypted", "private"] {
            let report = ArchivePreviewInspector.inspect(try fixture(name, "rar"))
            #expect(report.format == .rar)
            #expect(report.state == .failure(.encrypted))
        }
    }
}

@Test func quickLookRejectsUnsafeCorruptSplitMissingAndEmptyArchives() throws {
    try withTempDir { dir in
        for ext in ["7z", "rar"] {
            for name in ["link", "collision"] {
                let report = ArchivePreviewInspector.inspect(try fixture(name, ext))
                guard case .failure = report.state else {
                    Issue.record("Expected failure for \(name).\(ext), got \(report.state)")
                    return
                }
            }
        }

        // RAR5 BLAKE2sp-only checksum missing CRC32
        #expect(ArchivePreviewInspector.inspect(try fixture("blake-only", "rar")).state == .failure(.missingRARChecksum))

        // Split RAR and split 7z volume filename
        #expect(ArchivePreviewInspector.inspect(try fixture("split", "rar")).state == .failure(.multipart))
        let volumeURL = dir.appendingPathComponent("part.7z.001")
        try Data("stub".utf8).write(to: volumeURL)
        #expect(ArchivePreviewInspector.inspect(volumeURL).state == .failure(.multipart))

        // ZIP traversal and symlink
        for bad in ["../escape.txt", "symlink"] {
            let url = dir.appendingPathComponent("\(UUID().uuidString).zip")
            let archive = try Archive(url: url, accessMode: .create)
            try archive.addEntry(with: bad, type: bad == "symlink" ? .symlink : .file, uncompressedSize: Int64(1)) { _, _ in Data([65]) }
            let report = ArchivePreviewInspector.inspect(url)
            guard case .failure(.unsafePath) = report.state else {
                Issue.record("Expected unsafePath for ZIP \(bad), got \(report.state)")
                return
            }
        }

        // TAR symlink and traversal
        for (name, flag, link) in [("badlink", UInt8(ascii: "2"), "/etc/passwd"), ("../escape", UInt8(ascii: "0"), "")] {
            let url = dir.appendingPathComponent("\(UUID().uuidString).tar")
            try makeTarArchive([(name, Data(), flag, link)]).write(to: url)
            let report = ArchivePreviewInspector.inspect(url)
            guard case .failure(.unsafePath) = report.state else {
                Issue.record("Expected unsafePath for TAR \(name), got \(report.state)")
                return
            }
        }

        // Truncated / corrupt file
        let corruptURL = dir.appendingPathComponent("corrupt.7z")
        let truncated = try Data(contentsOf: fixture("solid", "7z")).dropLast()
        try truncated.write(to: corruptURL)
        #expect(ArchivePreviewInspector.inspect(corruptURL).state == .failure(.invalid))

        // Missing file
        let missingURL = dir.appendingPathComponent("missing.zip")
        let missingReport = ArchivePreviewInspector.inspect(missingURL)
        #expect(missingReport.archiveSize == nil)
        guard case .failure(.changed) = missingReport.state else {
            Issue.record("Expected .changed for missing file, got \(missingReport.state)")
            return
        }

        // Empty plain ZIP
        let emptyURL = dir.appendingPathComponent("empty.zip")
        _ = try Archive(url: emptyURL, accessMode: .create)
        let emptyReport = ArchivePreviewInspector.inspect(emptyURL)
        guard case .loaded(let emptyContents) = emptyReport.state else {
            Issue.record("Expected loaded empty ZIP, got \(emptyReport.state)")
            return
        }
        #expect(emptyContents.isEmpty)
        #expect(emptyContents.fileCount == 0)
        #expect(emptyContents.folderCount == 0)
    }
}

@Test func quickLookEnforcesStreamingCapAndTruncationAfterFullValidation() throws {
    try withTempDir { dir in
        // Streaming cap rejects oversized gzip and tar.gz decompression bombs.
        let largePayload = Data(repeating: 0x41, count: 128 * 1024)
        let gzURL = dir.appendingPathComponent("bomb.bin.gz")
        try gzipBytes(largePayload).write(to: gzURL)
        let strictLimits = ArchivePreviewLimits(maxVisibleRows: 10, maxStreamBytes: 64 * 1024)
        #expect(ArchivePreviewInspector.inspect(gzURL, limits: strictLimits).state == .failure(.limit))

        let bigTar = makeTarArchive([("payload.bin", largePayload, UInt8(ascii: "0"), "")])
        let tgzURL = dir.appendingPathComponent("bomb.tar.gz")
        try gzipBytes(bigTar).write(to: tgzURL)
        #expect(ArchivePreviewInspector.inspect(tgzURL, limits: strictLimits).state == .failure(.limit))

        // Truncation caps visibleRows while preserving exact counts.
        let manyURL = dir.appendingPathComponent("many.zip")
        let manyArchive = try Archive(url: manyURL, accessMode: .create)
        for index in 0..<25 {
            let name = String(format: "file-%02d.txt", index)
            try manyArchive.addEntry(with: name, type: .file, uncompressedSize: Int64(2)) { _, _ in Data("ok".utf8) }
        }
        let manyReport = ArchivePreviewInspector.inspect(manyURL, limits: ArchivePreviewLimits(maxVisibleRows: 10))
        guard case .loaded(let manyContents) = manyReport.state else {
            Issue.record("Expected loaded truncated ZIP, got \(manyReport.state)")
            return
        }
        #expect(manyContents.visibleRows.count == 10)
        #expect(manyContents.totalRowCount == 25)
        #expect(manyContents.fileCount == 25)
        #expect(manyContents.truncatedRowCount == 15)
        #expect(manyContents.totalUncompressedSize == 50)

        // Unsafe entry positioned AFTER the row cap must still be rejected.
        let sneakyURL = dir.appendingPathComponent("sneaky.zip")
        let sneaky = try Archive(url: sneakyURL, accessMode: .create)
        for index in 0..<15 {
            let name = String(format: "safe-%02d.txt", index)
            try sneaky.addEntry(with: name, type: .file, uncompressedSize: Int64(1)) { _, _ in Data([42]) }
        }
        try sneaky.addEntry(with: "../escape.txt", type: .file, uncompressedSize: Int64(1)) { _, _ in Data([42]) }
        let sneakyReport = ArchivePreviewInspector.inspect(sneakyURL, limits: ArchivePreviewLimits(maxVisibleRows: 5))
        guard case .failure(.unsafePath) = sneakyReport.state else {
            Issue.record("Expected unsafe entry past truncation cap to be rejected, got \(sneakyReport.state)")
            return
        }
    }
}

@Test func quickLookZeroDiskExtractionInReadOnlyDirectory() throws {
    try withTempDir { dir in
        let zipURL = dir.appendingPathComponent("readonly.zip")
        let archive = try Archive(url: zipURL, accessMode: .create)
        try archive.addEntry(with: "folder/hello.txt", type: .file, uncompressedSize: Int64(5)) { _, _ in Data("hello".utf8) }

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        let report = ArchivePreviewInspector.inspect(zipURL)
        guard case .loaded(let contents) = report.state else {
            Issue.record("Expected read-only preview to succeed, got \(report.state)")
            return
        }
        #expect(contents.fileCount == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["readonly.zip"])
    }
}

@MainActor
@Test func previewViewControllerLoadsWithoutNibAndUpdatesModel() async throws {
    let controller = PreviewViewController(languageOverride: .english)
    controller.loadView()
    #expect(controller.view.frame.width == 680)
    #expect(controller.view.frame.height == 500)
    #expect(controller.model.report == nil)

    let plainURL = try fixture("ordinary", "7z")
    let plainError: Error? = await withCheckedContinuation { continuation in
        controller.preparePreviewOfFile(at: plainURL) { continuation.resume(returning: $0) }
    }
    #expect(plainError == nil)
    guard case .loaded(let contents) = controller.model.report?.state else {
        Issue.record("Expected loaded state in PreviewViewController, got \(String(describing: controller.model.report))")
        return
    }
    #expect(contents.fileCount == 7)

    let encryptedURL = try fixture("encrypted", "7z")
    let encError: Error? = await withCheckedContinuation { continuation in
        controller.preparePreviewOfFile(at: encryptedURL) { continuation.resume(returning: $0) }
    }
    #expect(encError == nil)
    #expect(controller.model.report?.state == .failure(.passwordRequired))
}

@Test func quickLookInfoPlistAndEntitlementsMatchMainApp() throws {
    let root = repoRoot()
    let mainPlistData = try Data(contentsOf: root.appending(path: "Resources/Info.plist"))
    let mainPlist = try #require(try PropertyListSerialization.propertyList(from: mainPlistData, format: nil) as? [String: Any])
    let mainDocTypes = try #require(mainPlist["CFBundleDocumentTypes"] as? [[String: Any]])
    let mainUTTypes = Set(mainDocTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })

    let qlPlistData = try Data(contentsOf: root.appending(path: "Resources/QuickLook-Info.plist"))
    let qlPlist = try #require(try PropertyListSerialization.propertyList(from: qlPlistData, format: nil) as? [String: Any])
    #expect(qlPlist["CFBundleIdentifier"] as? String == "com.modainnovation.modazip.quicklook")
    #expect(qlPlist["CFBundleExecutable"] as? String == "modaZipQuickLook")
    #expect(qlPlist["CFBundlePackageType"] as? String == "XPC!")
    #expect(qlPlist["LSMinimumSystemVersion"] as? String == "15.0")

    let nsExt = try #require(qlPlist["NSExtension"] as? [String: Any])
    #expect(nsExt["NSExtensionPointIdentifier"] as? String == "com.apple.quicklook.preview")
    #expect(nsExt["NSExtensionPrincipalClass"] as? String == "ModaZipQuickLookPreviewViewController")

    let attrs = try #require(nsExt["NSExtensionAttributes"] as? [String: Any])
    #expect(attrs["QLSupportsSearchableItems"] as? Bool == false)
    let qlTypes = Set(attrs["QLSupportedContentTypes"] as? [String] ?? [])
    #expect(qlTypes == mainUTTypes)
    #expect(qlTypes == [
        "public.zip-archive",
        "com.pkware.zip-archive",
        "org.7-zip.7-zip-archive",
        "com.rarlab.rar-archive",
        "public.tar-archive",
        "org.gnu.gnu-zip-archive",
        "org.gnu.gnu-zip-tar-archive",
    ])

    let entData = try Data(contentsOf: root.appending(path: "Resources/QuickLook.entitlements"))
    let entitlements = try #require(try PropertyListSerialization.propertyList(from: entData, format: nil) as? [String: Any])
    #expect(entitlements.count == 1)
    #expect(entitlements["com.apple.security.app-sandbox"] as? Bool == true)

    let bundleScript = try String(contentsOf: root.appending(path: "Scripts/bundle.sh"), encoding: .utf8)
    #expect(bundleScript.contains("PlugIns/modaZipQuickLook.appex"))
    #expect(bundleScript.contains("$contents/PlugIns/modaZipQuickLook.appex"))
    #expect(bundleScript.contains("QuickLook.entitlements"))
    #expect(bundleScript.contains("com.apple.security.app-sandbox") == false)
    #expect(bundleScript.contains("--entitlements"))
    #expect(bundleScript.contains(".quicklook"))
}
