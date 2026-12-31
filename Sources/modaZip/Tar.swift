import Foundation
import ModaZipCore

private func writeOctal(_ value: UInt64, into block: inout Data, range: Range<Int>) {
    let digits = range.count - 1
    let encoded = String(value, radix: 8)
    let padded = String(repeating: "0", count: max(0, digits - encoded.count)) + encoded
    let bytes = Array(padded.utf8.suffix(digits))
    for (offset, byte) in bytes.enumerated() {
        block[range.lowerBound + offset] = byte
    }
    block[range.upperBound - 1] = 0
}

private func splitUstarPath(_ path: String) -> (prefix: String, name: String)? {
    guard path.utf8.allSatisfy({ $0 < 128 }) else { return nil }
    if path.utf8.count <= 100 { return ("", path) }
    let bytes = Array(path.utf8)
    let limit = path.hasSuffix("/") ? bytes.count - 1 : bytes.count
    var best: Int?
    for index in 0..<limit where bytes[index] == UInt8(ascii: "/") {
        let prefixLen = index
        let nameLen = bytes.count - index - 1
        if prefixLen > 0 && prefixLen <= 155 && nameLen > 0 && nameLen <= 100 {
            best = index
        }
    }
    guard let split = best else { return nil }
    let prefix = String(decoding: bytes[..<split], as: UTF8.self)
    let name = String(decoding: bytes[(split + 1)...], as: UTF8.self)
    return (prefix, name)
}

private func paxRecord(key: String, value: String) -> Data {
    let suffix = " \(key)=\(value)\n"
    let suffixLen = suffix.utf8.count
    var length = suffixLen + 1
    while true {
        let total = String(length).utf8.count + suffixLen
        if total == length { break }
        length = total
    }
    return Data("\(length)\(suffix)".utf8)
}

func makeUstarHeader(name: String, prefix: String, mode: UInt64, size: Int64,
                     mtime: UInt64, typeflag: UInt8) throws -> Data {
    guard size >= 0, UInt64(size) <= 0o77_777_777_777 else { throw ZipError.limit }
    var block = Data(count: TarHeader.blockSize)
    let nameBytes = Array(name.utf8)
    let prefixBytes = Array(prefix.utf8)
    guard nameBytes.count <= 100, prefixBytes.count <= 155 else { throw ZipError.invalid }
    block.replaceSubrange(0..<nameBytes.count, with: nameBytes)
    writeOctal(mode, into: &block, range: 100..<108)
    writeOctal(0, into: &block, range: 108..<116)
    writeOctal(0, into: &block, range: 116..<124)
    writeOctal(UInt64(size), into: &block, range: 124..<136)
    writeOctal(mtime, into: &block, range: 136..<148)
    block.replaceSubrange(148..<156, with: repeatElement(UInt8(0x20), count: 8))
    block[156] = typeflag
    block.replaceSubrange(257..<263, with: "ustar\0".utf8)
    block.replaceSubrange(263..<265, with: "00".utf8)
    if !prefixBytes.isEmpty {
        block.replaceSubrange(345..<(345 + prefixBytes.count), with: prefixBytes)
    }
    let checksum = block.reduce(0) { $0 + Int($1) }
    let encoded = String(format: "%06o", checksum)
    block.replaceSubrange(148..<154, with: encoded.utf8)
    block[154] = 0
    block[155] = 0x20
    return block
}

func writeTarGzip(_ files: [Source], to url: URL) throws {
    let gzip = try GzipWriter(url: url)
    let mtime = UInt64(max(0, Int64(Date().timeIntervalSince1970)))
    let zeroPad = Data(count: TarHeader.blockSize)
    for source in files {
        try Task.checkCancellation()
        let entryPath = source.directory ? source.path + "/" : source.path
        let name: String
        let prefix: String
        if let parts = splitUstarPath(entryPath) {
            prefix = parts.prefix
            name = parts.name
        } else {
            let paxData = paxRecord(key: "path", value: entryPath)
            let paxHeader = try makeUstarHeader(
                name: "PaxHeaders.0/entry",
                prefix: "",
                mode: 0o644,
                size: Int64(paxData.count),
                mtime: mtime,
                typeflag: UInt8(ascii: "x")
            )
            try gzip.write(paxHeader)
            try gzip.write(paxData)
            let paxPad = (TarHeader.blockSize - (paxData.count % TarHeader.blockSize)) % TarHeader.blockSize
            if paxPad > 0 { try gzip.write(zeroPad.prefix(paxPad)) }
            prefix = ""
            name = source.directory ? "entry/" : "entry"
        }

        let header = try makeUstarHeader(
            name: name,
            prefix: prefix,
            mode: source.directory ? 0o700 : 0o600,
            size: source.size,
            mtime: mtime,
            typeflag: UInt8(ascii: source.directory ? "5" : "0")
        )
        try gzip.write(header)
        try source.withValidatedFile(beside: url) { file in
            if !source.directory {
                var remaining = source.size
                while remaining > 0 {
                    try Task.checkCancellation()
                    let count = Int(min(remaining, 64 * 1024))
                    guard let data = try file.read(upToCount: count), data.count == count else {
                        throw ZipError.changed
                    }
                    try gzip.write(data)
                    remaining -= Int64(count)
                }
            }
        }
        let pad = (Int64(TarHeader.blockSize) - (source.size % Int64(TarHeader.blockSize))) % Int64(TarHeader.blockSize)
        if pad > 0 { try gzip.write(zeroPad.prefix(Int(pad))) }
    }
    try gzip.write(Data(count: TarHeader.blockSize * 2))
    try gzip.finish()
}
