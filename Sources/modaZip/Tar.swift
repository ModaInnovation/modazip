import Foundation

enum TarHeader {
    static let blockSize = 512
    static let maxPaxBytes = 1 * 1024 * 1024
    static let maxLongNameBytes = 64 * 1024
    static let maxMetadataRecords = Paths.maxCount * 4

    static func isZeroBlock(_ block: Data) -> Bool {
        block.count == blockSize && block.allSatisfy { $0 == 0 }
    }

    static func hasValidChecksum(_ block: Data) -> Bool {
        guard block.count == blockSize else { return false }
        return block.withUnsafeBytes { bytes in
            guard let stored = parseChecksum(bytes[148..<156]) else { return false }
            var unsignedSum = 0
            var signedSum = 0
            for index in 0..<blockSize {
                let value: UInt8 = (148..<156).contains(index) ? 0x20 : bytes[index]
                unsignedSum += Int(value)
                signedSum += Int(Int8(bitPattern: value))
            }
            return stored == unsignedSum || stored == signedSum
        }
    }

    static func hasUstarMagicAndValidChecksum(_ block: Data) -> Bool {
        guard block.count == blockSize else { return false }
        let matchesMagic = block.withUnsafeBytes { bytes in
            bytes[257..<263].elementsEqual("ustar\0".utf8)
                || bytes[257..<265].elementsEqual("ustar  \0".utf8)
        }
        return matchesMagic && hasValidChecksum(block)
    }

    private static func parseChecksum(_ slice: Slice<UnsafeRawBufferPointer>) -> Int? {
        var index = slice.startIndex
        while index < slice.endIndex && slice[index] == 0x20 { index += 1 }
        var value = 0
        var digits = 0
        while index < slice.endIndex {
            let byte = slice[index]
            if byte >= 0x30 && byte <= 0x37 {
                let (next, overflow) = value.multipliedReportingOverflow(by: 8)
                if overflow { return nil }
                let (added, addOverflow) = next.addingReportingOverflow(Int(byte - 0x30))
                if addOverflow { return nil }
                value = added
                digits += 1
                index += 1
            } else {
                break
            }
        }
        guard digits > 0 else { return nil }
        while index < slice.endIndex {
            let byte = slice[index]
            guard byte == 0x20 || byte == 0x00 else { return nil }
            index += 1
        }
        return value
    }

    static func parseSize(_ slice: Data, maxBytes: Int64) throws -> Int64 {
        guard !slice.isEmpty else { throw ZipError.invalid }
        return try slice.withUnsafeBytes { bytes in
            if bytes[0] & 0x80 != 0 {
                // Only non-negative base-256 values that fit in signed 64-bit are accepted.
                guard bytes[0] == 0x80, bytes.count == 12,
                      bytes[1] == 0, bytes[2] == 0, bytes[3] == 0,
                      bytes[4] & 0x80 == 0 else {
                    throw bytes[0] == 0x80 ? ZipError.limit : ZipError.invalid
                }
                var value: Int64 = 0
                for index in 4..<12 {
                    value = (value << 8) | Int64(bytes[index])
                }
                guard value <= maxBytes else { throw ZipError.limit }
                return value
            }

            var index = 0
            while index < bytes.count && bytes[index] == 0x20 { index += 1 }
            if index == bytes.count { return 0 }
            if bytes[index] == 0x00 {
                guard bytes[index...].allSatisfy({ $0 == 0x00 || $0 == 0x20 }) else { throw ZipError.invalid }
                return 0
            }
            var value: Int64 = 0
            var digits = 0
            while index < bytes.count {
                let byte = bytes[index]
                if byte >= 0x30 && byte <= 0x37 {
                    let (scaled, overflow) = value.multipliedReportingOverflow(by: 8)
                    if overflow { throw ZipError.limit }
                    let (added, addOverflow) = scaled.addingReportingOverflow(Int64(byte - 0x30))
                    if addOverflow { throw ZipError.limit }
                    value = added
                    digits += 1
                    index += 1
                } else {
                    break
                }
            }
            guard digits > 0 else { throw ZipError.invalid }
            while index < bytes.count {
                let byte = bytes[index]
                guard byte == 0x20 || byte == 0x00 else { throw ZipError.invalid }
                index += 1
            }
            guard value <= maxBytes else { throw ZipError.limit }
            return value
        }
    }

    static func parseHeaderString(_ slice: Data, rejectGarbageAfterNul: Bool = true) throws -> String {
        try slice.withUnsafeBytes { bytes in
            let end: Int
            if let nul = bytes.firstIndex(of: 0) {
                if rejectGarbageAfterNul && bytes[nul...].contains(where: { $0 != 0 }) {
                    throw ZipError.unsafePath(String(decoding: bytes, as: UTF8.self))
                }
                end = nul
            } else {
                end = bytes.count
            }
            guard let text = String(validating: bytes[..<end], as: UTF8.self) else {
                throw ZipError.invalid
            }
            return text
        }
    }
}

private enum PaxValue<T> {
    case set(T)
    case deleted
}

private struct PaxOverrides {
    var path: PaxValue<String>?
    var size: PaxValue<Int64>?
    var linkPath: PaxValue<Bool>?
    var hasSparse = false

    static func parse(_ data: Data, maxBytes: Int64) throws -> PaxOverrides {
        var result = PaxOverrides()
        try data.withUnsafeBytes { bytes in
            var pos = 0
            while pos < bytes.count {
                try Task.checkCancellation()
                var space = pos
                let digitLimit = min(bytes.count, pos + 10)
                while space < digitLimit && bytes[space] != 0x20 { space += 1 }
                guard space > pos, space < digitLimit, bytes[space] == 0x20 else { throw ZipError.invalid }
                guard bytes[pos] >= 0x31 && bytes[pos] <= 0x39 else { throw ZipError.invalid }
                var recordLength = 0
                for idx in pos..<space {
                    let digit = bytes[idx]
                    guard digit >= 0x30 && digit <= 0x39 else { throw ZipError.invalid }
                    let (scaled, overflow) = recordLength.multipliedReportingOverflow(by: 10)
                    if overflow { throw ZipError.invalid }
                    let (added, addOverflow) = scaled.addingReportingOverflow(Int(digit - 0x30))
                    if addOverflow { throw ZipError.invalid }
                    recordLength = added
                }
                guard recordLength > (space - pos + 2), recordLength <= bytes.count - pos else {
                    throw ZipError.invalid
                }
                let recordEnd = pos + recordLength
                guard bytes[recordEnd - 1] == UInt8(ascii: "\n") else { throw ZipError.invalid }
                let bodyStart = space + 1
                let bodyEnd = recordEnd - 1
                guard let eq = bytes[bodyStart..<bodyEnd].firstIndex(of: UInt8(ascii: "=")),
                      eq > bodyStart,
                      let key = String(validating: bytes[bodyStart..<eq], as: UTF8.self) else {
                    throw ZipError.invalid
                }
                let value = bytes[(eq + 1)..<bodyEnd]
                switch key {
                case "path":
                    if value.isEmpty {
                        result.path = .deleted
                    } else {
                        guard !value.contains(0) else {
                            throw ZipError.unsafePath(String(decoding: value, as: UTF8.self))
                        }
                        guard let text = String(validating: value, as: UTF8.self) else {
                            throw ZipError.invalid
                        }
                        result.path = .set(text)
                    }
                case "linkpath":
                    result.linkPath = value.isEmpty ? .deleted : .set(true)
                case "size":
                    if value.isEmpty {
                        result.size = .deleted
                    } else {
                        var parsed: Int64 = 0
                        for digit in value {
                            guard digit >= 0x30 && digit <= 0x39 else { throw ZipError.invalid }
                            let (scaled, overflow) = parsed.multipliedReportingOverflow(by: 10)
                            if overflow { throw ZipError.limit }
                            let (added, addOverflow) = scaled.addingReportingOverflow(Int64(digit - 0x30))
                            if addOverflow { throw ZipError.limit }
                            parsed = added
                        }
                        guard parsed <= maxBytes else { throw ZipError.limit }
                        result.size = .set(parsed)
                    }
                default:
                    if key.hasPrefix("GNU.sparse.") { result.hasSparse = true }
                }
                pos = recordEnd
            }
        }
        return result
    }

    mutating func merge(_ other: PaxOverrides) {
        if let value = other.path { path = value }
        if let value = other.size { size = value }
        if let value = other.linkPath { linkPath = value }
        if other.hasSparse { hasSparse = true }
    }

    var effectivePath: String? {
        if case .set(let value) = path { return value }
        return nil
    }

    var effectiveSize: Int64? {
        if case .set(let value) = size { return value }
        return nil
    }

    var hasLinkPath: Bool {
        if case .set(true) = linkPath { return true }
        return false
    }
}

final class TarReader {
    private enum Source {
        case raw(input: ArchiveInput, maxBytes: Int64)
        case gzip(GzipReader)
    }

    private let source: Source
    private let maxBytes: Int64
    private var offset: Int64 = 0
    private var pending = Data()
    private var pendingOffset = 0

    private init(source: Source, maxBytes: Int64) {
        self.source = source
        self.maxBytes = maxBytes
    }

    static func read(input: ArchiveInput, compressed: Bool, maxBytes: Int64 = Paths.maxBytes,
                     visit: MemberVisitor) throws -> [Member] {
        let reader: TarReader
        if compressed {
            reader = TarReader(source: .gzip(try GzipReader(input: input, maxBytes: maxBytes)), maxBytes: maxBytes)
        } else {
            reader = TarReader(source: .raw(input: input, maxBytes: maxBytes), maxBytes: maxBytes)
        }
        return try reader.parse(visit: visit)
    }

    private func ensurePending(_ gzip: GzipReader) throws -> Bool {
        if pendingOffset < pending.endIndex { return true }
        pending = try gzip.nextChunk()
        pendingOffset = pending.startIndex
        return !pending.isEmpty
    }

    private func readExact(_ count: Int) throws -> Data? {
        if count == 0 { return Data() }
        switch source {
        case .raw(let input, let limit):
            let remaining = input.info.st_size - offset
            if remaining == 0 { return nil }
            guard Int64(count) <= remaining else { throw ZipError.invalid }
            guard Int64(count) <= limit - offset else { throw ZipError.limit }
            let data = try input.bytes(at: offset, count: count)
            offset += Int64(count)
            return data
        case .gzip(let gzip):
            var result = Data()
            result.reserveCapacity(count)
            while result.count < count {
                guard try ensurePending(gzip) else {
                    if result.isEmpty { return nil }
                    throw ZipError.invalid
                }
                let take = min(count - result.count, pending.endIndex - pendingOffset)
                result.append(pending[pendingOffset..<(pendingOffset + take)])
                pendingOffset += take
            }
            return result
        }
    }

    private func stream(_ count: Int64, _ consume: (Data) throws -> Void) throws {
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            switch source {
            case .raw(let input, let limit):
                let available = input.info.st_size - offset
                guard available > 0 else { throw ZipError.invalid }
                let step = min(Int64(64 * 1024), min(remaining, available))
                guard step <= limit - offset else { throw ZipError.limit }
                let chunk = try input.bytes(at: offset, count: Int(step))
                offset += step
                try consume(chunk)
                remaining -= step
            case .gzip(let gzip):
                guard try ensurePending(gzip) else { throw ZipError.invalid }
                let take = Int(min(remaining, Int64(pending.endIndex - pendingOffset)))
                try consume(Data(pending[pendingOffset..<(pendingOffset + take)]))
                pendingOffset += take
                remaining -= Int64(take)
            }
        }
    }

    private func skip(_ count: Int64) throws {
        guard count > 0 else { return }
        switch source {
        case .raw(let input, let limit):
            guard count <= input.info.st_size - offset else { throw ZipError.invalid }
            guard count <= limit - offset else { throw ZipError.limit }
            offset += count
        case .gzip(let gzip):
            var remaining = count
            while remaining > 0 {
                try Task.checkCancellation()
                guard try ensurePending(gzip) else { throw ZipError.invalid }
                let take = Int(min(remaining, Int64(pending.endIndex - pendingOffset)))
                pendingOffset += take
                remaining -= Int64(take)
            }
        }
    }

    private static func isAllZero(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset + 8 <= raw.count {
                if raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self) != 0 { return false }
                offset += 8
            }
            while offset < raw.count {
                if raw[offset] != 0 { return false }
                offset += 1
            }
            return true
        }
    }

    // Consume all trailing bytes after the first zero block so gzip CRC/ISIZE trailers
    // are verified and trailing non-zero smuggled data or truncated trailers are rejected.
    private func verifyZeroTrailer() throws {
        var trailingBytes: Int64 = 0
        switch source {
        case .raw(let input, let limit):
            while offset < input.info.st_size {
                try Task.checkCancellation()
                let count = min(64 * 1024, Int(input.info.st_size - offset))
                guard Int64(count) <= limit - offset else { throw ZipError.limit }
                let chunk = try input.bytes(at: offset, count: count)
                offset += Int64(chunk.count)
                guard Self.isAllZero(chunk) else { throw ZipError.invalid }
                trailingBytes += Int64(chunk.count)
            }
        case .gzip(let gzip):
            while try ensurePending(gzip) {
                try Task.checkCancellation()
                let slice = pending[pendingOffset..<pending.endIndex]
                guard Self.isAllZero(slice) else { throw ZipError.invalid }
                trailingBytes += Int64(slice.count)
                pendingOffset = pending.endIndex
            }
        }
        guard trailingBytes >= Int64(TarHeader.blockSize),
              trailingBytes % Int64(TarHeader.blockSize) == 0 else {
            throw ZipError.invalid
        }
    }

    private func readMetadata(size: Int64, cap: Int, count: inout Int) throws -> Data {
        guard count < TarHeader.maxMetadataRecords else { throw ZipError.limit }
        count += 1
        guard size >= 0, size <= Int64(cap) else { throw ZipError.limit }
        guard let data = try readExact(Int(size)) else { throw ZipError.invalid }
        let pad = (Int64(TarHeader.blockSize) - (size % Int64(TarHeader.blockSize))) % Int64(TarHeader.blockSize)
        try skip(pad)
        return data
    }

    private func parse(visit: MemberVisitor) throws -> [Member] {
        var catalog = ArchiveCatalog()
        var globalPax = PaxOverrides()
        var nextPax: PaxOverrides?
        var nextLongName: String?
        var nextLongLink: String?
        var metadataCount = 0
        var sawRootDir = false

        while true {
            try Task.checkCancellation()
            guard let block = try readExact(TarHeader.blockSize) else { throw ZipError.invalid }
            if TarHeader.isZeroBlock(block) {
                guard nextPax == nil, nextLongName == nil, nextLongLink == nil else { throw ZipError.invalid }
                try verifyZeroTrailer()
                return catalog.members
            }
            guard TarHeader.hasValidChecksum(block) else { throw ZipError.invalid }
            let headerSize = try TarHeader.parseSize(block[124..<136], maxBytes: maxBytes)
            let typeflag = block[156]
            let isUstar = block[257..<263].elementsEqual("ustar\0".utf8)

            switch typeflag {
            case UInt8(ascii: "x"):
                let payload = try readMetadata(size: headerSize, cap: TarHeader.maxPaxBytes, count: &metadataCount)
                let parsed = try PaxOverrides.parse(payload, maxBytes: maxBytes)
                if nextPax != nil {
                    nextPax?.merge(parsed)
                } else {
                    nextPax = parsed
                }
                continue
            case UInt8(ascii: "g"):
                let payload = try readMetadata(size: headerSize, cap: TarHeader.maxPaxBytes, count: &metadataCount)
                let parsed = try PaxOverrides.parse(payload, maxBytes: maxBytes)
                globalPax.merge(parsed)
                continue
            case UInt8(ascii: "L"):
                guard headerSize > 0 else { throw ZipError.invalid }
                var bytes = try readMetadata(size: headerSize, cap: TarHeader.maxLongNameBytes, count: &metadataCount)
                if bytes.last == 0 { bytes.removeLast() }
                guard !bytes.contains(0) else {
                    throw ZipError.unsafePath(String(decoding: bytes, as: UTF8.self))
                }
                guard let name = String(validating: bytes, as: UTF8.self), !name.isEmpty else {
                    throw ZipError.invalid
                }
                nextLongName = name
                continue
            case UInt8(ascii: "K"):
                guard headerSize > 0 else { throw ZipError.invalid }
                var bytes = try readMetadata(size: headerSize, cap: TarHeader.maxLongNameBytes, count: &metadataCount)
                if bytes.last == 0 { bytes.removeLast() }
                guard !bytes.contains(0) else {
                    throw ZipError.unsafePath(String(decoding: bytes, as: UTF8.self))
                }
                guard let target = String(validating: bytes, as: UTF8.self), !target.isEmpty else {
                    throw ZipError.invalid
                }
                nextLongLink = target
                continue
            default:
                break
            }

            var pax = globalPax
            if let entryPax = nextPax { pax.merge(entryPax) }
            let longName = nextLongName
            let longLink = nextLongLink
            nextPax = nil
            nextLongName = nil
            nextLongLink = nil

            let rawPath: String
            if let path = pax.effectivePath {
                rawPath = path
            } else if let longName {
                rawPath = longName
            } else {
                let name = try TarHeader.parseHeaderString(block[0..<100])
                if isUstar {
                    let prefix = try TarHeader.parseHeaderString(block[345..<500])
                    rawPath = prefix.isEmpty ? name : prefix + "/" + name
                } else {
                    rawPath = name
                }
            }

            guard typeflag == UInt8(ascii: "0") || typeflag == 0 || typeflag == UInt8(ascii: "5") else {
                throw ZipError.unsafePath(rawPath)
            }
            let headerLink = try TarHeader.parseHeaderString(block[157..<257])
            if longLink != nil || pax.hasLinkPath || !headerLink.isEmpty || pax.hasSparse {
                throw ZipError.unsafePath(rawPath)
            }

            let entrySize = pax.effectiveSize ?? headerSize
            guard entrySize >= 0, entrySize <= maxBytes else { throw ZipError.limit }

            let directory: Bool
            if typeflag == UInt8(ascii: "5") {
                guard entrySize == 0 else { throw ZipError.invalid }
                directory = true
            } else if rawPath.hasSuffix("/") {
                guard entrySize == 0 else { throw ZipError.invalid }
                directory = true
            } else {
                directory = false
            }

            guard !rawPath.isEmpty else { throw ZipError.unsafePath(rawPath) }
            var normalized = rawPath
            while normalized.hasPrefix("./") { normalized.removeFirst(2) }
            if directory && (normalized.isEmpty || normalized == ".") {
                guard !sawRootDir else { throw ZipError.unsafePath(rawPath) }
                sawRootDir = true
                continue
            }

            let member = try catalog.add(normalized, directory: directory, size: entrySize, crc: nil)
            var consumed = false
            try visit(member) { consume in
                consumed = true
                try stream(member.size, consume)
            }
            if !consumed && member.size > 0 { try skip(member.size) }
            let pad = (Int64(TarHeader.blockSize) - (member.size % Int64(TarHeader.blockSize))) % Int64(TarHeader.blockSize)
            if pad > 0 { try skip(pad) }
        }
    }
}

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
