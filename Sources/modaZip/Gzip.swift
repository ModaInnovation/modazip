import Foundation
import ModaZipCore
import zlib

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
