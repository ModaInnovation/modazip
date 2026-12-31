import Foundation
import zlib

// Pull-based streaming Gzip reader. Concatenated streams are validated sequentially
// and total decompressed output is strictly bounded before returning chunks.
final class GzipReader {
    private let input: ArchiveInput
    private let maxBytes: Int64
    private var stream = z_stream()
    private var streamActive = true
    private var inputOffset: Int64 = 0
    private var inputBuffer = Data()
    private var inputPos = 0
    private var outputBuffer = Data(count: 64 * 1024)
    private var remainder = Data()
    private var remainderOffset = 0
    private var total: Int64 = 0
    private var ended = false
    private var hasPendingOutput = false
    private var finished = false

    init(input: ArchiveInput, maxBytes: Int64 = Paths.maxBytes) throws {
        self.input = input
        self.maxBytes = maxBytes
        let status = inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else {
            streamActive = false
            throw ZipError.unsupported
        }
    }

    deinit {
        if streamActive { inflateEnd(&stream) }
    }

    func nextChunk() throws -> Data {
        if remainderOffset < remainder.count {
            let chunk = Data(remainder[remainderOffset...])
            remainder.removeAll(keepingCapacity: false)
            remainderOffset = 0
            return chunk
        }
        if finished { return Data() }

        let capacity = outputBuffer.count
        while true {
            try Task.checkCancellation()
            if inputPos == inputBuffer.count && !hasPendingOutput {
                if inputOffset >= input.info.st_size {
                    guard ended else { throw ZipError.invalid }
                    finished = true
                    return Data()
                }
                let readSize = min(capacity, Int(input.info.st_size - inputOffset))
                inputBuffer = try input.bytes(at: inputOffset, count: readSize)
                inputOffset += Int64(inputBuffer.count)
                inputPos = 0
            }
            if ended {
                guard inflateReset(&stream) == Z_OK else { throw ZipError.invalid }
                ended = false
            }

            let availableIn = inputBuffer.count - inputPos
            var result: Int32 = Z_OK
            var produced = 0
            inputBuffer.withUnsafeBytes { source in
                if availableIn > 0, let base = source.baseAddress {
                    stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: inputPos).assumingMemoryBound(to: Bytef.self))
                    stream.avail_in = uInt(availableIn)
                } else {
                    stream.next_in = nil
                    stream.avail_in = 0
                }
                result = outputBuffer.withUnsafeMutableBytes { buffer in
                    stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(buffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                inputPos = inputBuffer.count - Int(stream.avail_in)
                produced = capacity - Int(stream.avail_out)
            }

            if result == Z_BUF_ERROR && hasPendingOutput && inputPos == inputBuffer.count {
                hasPendingOutput = false
                continue
            }
            guard result == Z_OK || result == Z_STREAM_END else { throw ZipError.invalid }
            ended = (result == Z_STREAM_END)
            hasPendingOutput = (result == Z_OK && stream.avail_out == 0)
            if produced > 0 {
                guard Int64(produced) <= maxBytes - total else { throw ZipError.limit }
                total += Int64(produced)
                return Data(outputBuffer.prefix(produced))
            }
        }
    }

    func readUpTo(_ count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            let chunk = try nextChunk()
            if chunk.isEmpty { break }
            let needed = count - result.count
            if chunk.count <= needed {
                result.append(chunk)
            } else {
                result.append(chunk.prefix(needed))
                remainder = chunk
                remainderOffset = chunk.startIndex + needed
            }
        }
        return result
    }

    func drain(_ consume: (Data) throws -> Void) throws -> Int64 {
        while true {
            let chunk = try nextChunk()
            if chunk.isEmpty { return total }
            try consume(chunk)
        }
    }
}

extension ArchiveInput {
    // Gzip 可串接多段，最后一段的长度不能代表整个文件。逐段校验并累计实际输出。
    func readGzip(maxBytes: Int64 = Paths.maxBytes, _ consume: (Data) throws -> Void) throws -> Int64 {
        try GzipReader(input: self, maxBytes: maxBytes).drain(consume)
    }
}

final class GzipWriter {
    private let file: FileHandle
    private var stream = z_stream()
    private var streamActive = true
    private var closed = false
    private var outputBuffer = Data(count: 64 * 1024)

    init(url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
        guard fd >= 0 else { throw ZipError.destination }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let status = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else {
            streamActive = false
            try? file.close()
            throw ZipError.destination
        }
    }

    deinit {
        if streamActive { deflateEnd(&stream) }
    }

    func write(_ data: Data) throws {
        guard !closed, !data.isEmpty else { return }
        let capacity = outputBuffer.count
        var offset = 0
        try data.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            while offset < data.count {
                try Task.checkCancellation()
                let chunkSize = min(capacity, data.count - offset)
                stream.next_in = UnsafeMutablePointer(mutating: base.advanced(by: offset).assumingMemoryBound(to: Bytef.self))
                stream.avail_in = uInt(chunkSize)
                while stream.avail_in > 0 {
                    try Task.checkCancellation()
                    var produced = 0
                    let status = outputBuffer.withUnsafeMutableBytes { buffer in
                        stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(buffer.count)
                        let result = deflate(&stream, Z_NO_FLUSH)
                        produced = capacity - Int(stream.avail_out)
                        return result
                    }
                    guard status == Z_OK else { throw ZipError.destination }
                    if produced > 0 { try file.write(contentsOf: outputBuffer.prefix(produced)) }
                }
                offset += chunkSize
            }
        }
    }

    func finish() throws {
        guard !closed else { return }
        closed = true
        defer {
            if streamActive {
                deflateEnd(&stream)
                streamActive = false
            }
        }
        let capacity = outputBuffer.count
        stream.next_in = nil
        stream.avail_in = 0
        while true {
            try Task.checkCancellation()
            var produced = 0
            let status = outputBuffer.withUnsafeMutableBytes { buffer in
                stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(buffer.count)
                let result = deflate(&stream, Z_FINISH)
                produced = capacity - Int(stream.avail_out)
                return result
            }
            guard status == Z_OK || status == Z_STREAM_END else { throw ZipError.destination }
            if produced > 0 { try file.write(contentsOf: outputBuffer.prefix(produced)) }
            if status == Z_STREAM_END { break }
        }
        try file.close()
    }
}
