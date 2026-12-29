import Foundation
import zlib

extension ArchiveInput {
    // Gzip 可串接多段，最后一段的长度不能代表整个文件。逐段校验并累计实际输出。
    func readGzip(_ consume: (Data) throws -> Void) throws -> Int64 {
        var stream = z_stream()
        let status = inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw ZipError.unsupported }
        defer { inflateEnd(&stream) }

        let capacity = 64 * 1024
        var output = Data(count: capacity)
        var offset: Int64 = 0
        var total: Int64 = 0
        var ended = false
        while offset < info.st_size {
            try Task.checkCancellation()
            var input = try bytes(at: offset, count: min(capacity, Int(info.st_size - offset)))
            offset += Int64(input.count)
            try input.withUnsafeMutableBytes { (source: UnsafeMutableRawBufferPointer) in
                stream.next_in = source.bindMemory(to: Bytef.self).baseAddress
                stream.avail_in = uInt(source.count)
                while stream.avail_in > 0 {
                    try Task.checkCancellation()
                    if ended {
                        guard inflateReset(&stream) == Z_OK else { throw ZipError.invalid }
                    }
                    let result = output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                        stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(buffer.count)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    guard result == Z_OK || result == Z_STREAM_END else { throw ZipError.invalid }
                    ended = result == Z_STREAM_END
                    let count = capacity - Int(stream.avail_out)
                    total += Int64(count)
                    guard total <= Paths.maxBytes else { throw ZipError.limit }
                    if count > 0 { try consume(output.prefix(count)) }
                }
            }
        }
        try Task.checkCancellation()
        guard ended else { throw ZipError.invalid }
        return total
    }
}
