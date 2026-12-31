import Foundation

public enum ZIPNameEncoding: CaseIterable, Sendable {
    case automatic, gbk, utf8, cp437

    public func title(isChinese: Bool) -> String {
        switch self {
        case .automatic: isChinese ? "自动" : "Automatic"
        case .gbk: isChinese ? "简体中文（GBK）" : "Chinese (GBK)"
        case .utf8: "UTF-8"
        case .cp437: "CP437"
        }
    }

    private static let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private static let dos = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))

    // 仅处理没有明确 Unicode 信息的名称。逐段判断，确保同一父目录在各条目里名称一致。
    public func decode(_ name: Data) throws -> String {
        switch self {
        case .automatic:
            let parts = name.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            return try parts.map { bytes in
                if let utf8 = String(validating: bytes, as: UTF8.self) { return utf8 }
                // 单个带重音的 DOS 字母和后面的 ASCII 也可能组成汉字。0x5C 则可能是 GBK 双字节的尾字节。
                if bytes.contains(0x5C) || bytes.lazy.filter({ $0 >= 128 }).prefix(2).count == 2,
                   let chinese = String(data: bytes, encoding: Self.chinese) {
                    return chinese
                }
                return try Self.cp437.decode(bytes)
            }.joined(separator: "/")
        case .gbk:
            guard let path = String(data: name, encoding: Self.chinese) else { throw ZipError.nameEncoding(self) }
            return path
        case .utf8:
            guard let path = String(validating: name, as: UTF8.self) else { throw ZipError.nameEncoding(self) }
            return path
        case .cp437:
            guard let path = String(data: name, encoding: Self.dos) else { throw ZipError.nameEncoding(self) }
            return path
        }
    }
}
