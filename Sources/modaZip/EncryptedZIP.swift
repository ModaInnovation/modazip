import CZipWriter
import Foundation
import ModaZipCore
import ZIPFoundation

// 编辑和加密打包共用分块写入。读出明文后直接交给 ZIP 写入器。
final class ZIPStream {
    private let payload: URL
    private let password: ArchivePassword?
    private let writer: UnsafeMutableRawPointer
    private var closed = false

    init(_ payload: URL, password: ArchivePassword?) throws {
        guard let writer = mzCreateZIP(payload.path) else { throw ZipError.destination }
        self.writer = writer
        self.payload = payload
        self.password = password
    }

    deinit { if !closed { mzFinishZIP(writer) } }

    func finish() throws {
        closed = true
        guard mzFinishZIP(writer) == 0 else { throw ZipError.destination }
    }

    func append(_ source: Source) throws -> Member {
        try append(path: source.path, directory: source.directory, size: source.size) { consume in
            try source.withValidatedFile(beside: payload) { file in
                var remaining = source.size
                while remaining > 0 {
                    let count = Int(min(remaining, 65536))
                    guard let data = try file.read(upToCount: count), data.count == count else { throw ZipError.changed }
                    try consume(data)
                    remaining -= Int64(count)
                }
            }
        }
    }

    func append(path: String, directory: Bool, size: Int64,
                read: ((Data) throws -> Void) throws -> Void) throws -> Member {
        try Task.checkCancellation()
        let name = directory ? path + "/" : path
        let status: Int32
        if let password {
            status = try password.withCString { mzBeginEntry(writer, name, size, directory, true, $0) }
        } else {
            status = mzBeginEntry(writer, name, size, directory, false, nil)
        }
        guard status == 0 else { throw ZipError.destination }
        var remaining = size
        var crc: UInt32 = 0
        try read { data in
            try Task.checkCancellation()
            guard data.count <= remaining else { throw ZipError.invalid }
            crc = data.crc32(checksum: crc)
            let written = data.withUnsafeBytes { mzWriteBytes(writer, $0.baseAddress, UInt32(data.count)) }
            guard written == 0 else { throw ZipError.destination }
            remaining -= Int64(data.count)
        }
        guard remaining == 0 else { throw ZipError.invalid }
        guard mzEndEntry(writer) == 0 else { throw ZipError.destination }
        return Member(path: path, directory: directory, size: size, crc: directory && password != nil ? nil : crc)
    }
}

func writeEncrypted(_ files: [Source], to payload: URL, password: ArchivePassword) throws {
    guard files.contains(where: { !$0.directory }) else { throw ZipError.filesRequired }
    let stream = try ZIPStream(payload, password: password)
    for source in files { _ = try stream.append(source) }
    try stream.finish()
}
