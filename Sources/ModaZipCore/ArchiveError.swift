import Foundation

public enum ZipError: Error, Equatable, Sendable {
    case unsafePath(String), limit, changed, invalid, destination, ignore
    case nameEncoding(ZIPNameEncoding)
    case editUnsupported, recovery(String)
    case encrypted, multipart, unsupported, legacySolid, missingRARChecksum, redirection
    case passwordRequired, wrongPassword, passwordFormat, filesRequired, noSevenData
    case missingVolume(String), shortVolume(String, String?), volumeGroup, volumeData, volumeLimit, volumeSize

    public func localizedMessage(isChinese: Bool) -> String {
        func text(_ zh: String, _ en: String) -> String { isChinese ? zh : en }
        switch self {
        case .unsafePath(let path):
            return text("路径不安全、重名或包含链接：\(path)", "Unsafe path, collision or link: \(path)")
        case .limit:
            return text("最多扫描 20,000 项，文件内容和压缩包各限 2 GiB。", "Limit: 20,000 items, 2 GiB of content and a 2 GiB archive.")
        case .changed:
            return text("文件已更改或无法读取，请重新选择。", "A file changed or is unreadable. Select it again.")
        case .editUnsupported:
            return text("无法保留此 ZIP 的附加内容，请使用原工具编辑。", "This ZIP contains additional data. Edit it with the original tool to preserve it.")
        case .recovery(let path):
            return text("保存时文件再次被更改。已保留冲突文件：\(path)", "The file changed again during save. Conflicting file preserved at \(path)")
        case .invalid:
            return text("压缩包损坏或压缩方式不受支持。", "Damaged archive or unsupported compression method.")
        case .nameEncoding(let encoding):
            return text("部分文件名无法用\(encoding.title(isChinese: isChinese))读取。请尝试其他文件名编码。",
                        "Some file names can’t be read using \(encoding.title(isChinese: isChinese)). Try another file name encoding.")
        case .encrypted:
            return text("暂不支持此加密方式。请选择使用同一密码的 AES-256 ZIP 或 7z 压缩包。",
                        "Unsupported encryption. Choose an AES-256 ZIP or 7z archive with one password.")
        case .passwordRequired:
            return text("请输入压缩包密码。", "Enter the archive password.")
        case .wrongPassword:
            return text("密码错误或文件已损坏，请重试。", "Incorrect password or damaged file. Try again.")
        case .passwordFormat:
            return text("请输入 1 至 128 个 UTF-8 字节的密码，不能包含空字符。", "Use 1–128 UTF-8 bytes without null characters.")
        case .filesRequired:
            return text("请至少选择一个文件进行加密。", "Select at least one file to encrypt.")
        case .noSevenData:
            return text("请选择至少一个非空文件，或开启文件名加密。", "Select a nonempty file or encrypt file names.")
        case .multipart:
            return text("仅支持 7z 分卷，请选择单卷 ZIP 或 RAR。", "Only 7z volumes are supported. Choose a single-volume ZIP or RAR.")
        case .volumeGroup:
            return text("请选择同一文件夹中同组且编号连续的 7z 分卷。", "Choose consecutive volumes of one 7z archive in the same folder.")
        case .missingVolume(let name):
            return text("缺少分卷「\(name)」，请将它放回同一文件夹。", "Missing volume “\(name)”. Put it in the same folder.")
        case .shortVolume(let name, let next):
            if let next {
                return text("分卷不完整，请检查「\(name)」是否被截断，或是否缺少「\(next)」。",
                            "Incomplete set. Check for a truncated “\(name)” or missing “\(next)”.")
            } else {
                return text("分卷「\(name)」为空，请重新获取。", "Volume “\(name)” is empty. Replace it and try again.")
            }
        case .volumeData:
            return text("7z 分卷已损坏、混入其他压缩包的分卷或压缩方式不受支持。",
                        "Damaged or mismatched 7z volumes, or unsupported compression method.")
        case .volumeLimit:
            return text("最多支持 4096 卷。创建时请增大每卷容量。", "Up to 4,096 volumes are supported. Increase the volume size when creating.")
        case .volumeSize:
            return text("请输入整数，每卷容量为 1 KiB 至 2 GiB。", "Enter a whole number from 1 KiB to 2 GiB.")
        case .unsupported:
            return text("请选择 ZIP、7z、RAR、TAR、Gzip 或 7z 分卷。", "Choose a ZIP, 7z, RAR, TAR, Gzip or numbered 7z volume.")
        case .legacySolid:
            return text("暂不支持旧版固实 RAR，请使用 RAR5 或非固实包。", "Legacy solid RAR archives are unsupported. Use RAR5 or a non-solid archive.")
        case .missingRARChecksum:
            return text("无法打开此 RAR5 压缩包。每个文件都需要 CRC32 校验值，仅有 BLAKE2sp 时无法验证。",
                        "Cannot open this RAR5 archive. Each file needs a CRC32 checksum. BLAKE2sp alone is unsupported.")
        case .redirection:
            return text("压缩包包含链接或文件重定向，无法安全解压。", "This archive contains links or file redirections and cannot be safely extracted.")
        case .destination:
            return text("请选用新的名称和可写的位置。", "Choose a new name in a writable location.")
        case .ignore:
            return text("无法读取 .gitignore 规则，请检查 Git 是否可用。", "Could not evaluate .gitignore. Check that Git is available.")
        }
    }
}
