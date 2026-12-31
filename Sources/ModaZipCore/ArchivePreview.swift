import Foundation

public struct ArchivePreviewLimits: Equatable, Sendable {
    public let maxVisibleRows: Int
    public let maxStreamBytes: Int64

    public init(maxVisibleRows: Int = 500, maxStreamBytes: Int64 = 256 << 20) {
        self.maxVisibleRows = max(1, maxVisibleRows)
        self.maxStreamBytes = max(1, min(maxStreamBytes, Paths.maxBytes))
    }

    public static let quickLook = Self()
}

public struct ArchivePreviewRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let path: String
    public let name: String
    public let depth: Int
    public let isDirectory: Bool
    public let size: Int64
    public let childCount: Int

    public init(path: String, name: String, depth: Int, isDirectory: Bool, size: Int64, childCount: Int) {
        self.id = path
        self.path = path
        self.name = name
        self.depth = depth
        self.isDirectory = isDirectory
        self.size = size
        self.childCount = childCount
    }
}

public struct ArchivePreviewContents: Equatable, Sendable {
    public let visibleRows: [ArchivePreviewRow]
    public let totalRowCount: Int
    public let fileCount: Int
    public let folderCount: Int
    public let totalUncompressedSize: Int64
    public let detectedEncoding: ZIPNameEncoding?

    public var truncatedRowCount: Int { max(0, totalRowCount - visibleRows.count) }
    public var isEmpty: Bool { totalRowCount == 0 }

    public init(
        visibleRows: [ArchivePreviewRow],
        totalRowCount: Int,
        fileCount: Int,
        folderCount: Int,
        totalUncompressedSize: Int64,
        detectedEncoding: ZIPNameEncoding?
    ) {
        self.visibleRows = visibleRows
        self.totalRowCount = totalRowCount
        self.fileCount = fileCount
        self.folderCount = folderCount
        self.totalUncompressedSize = totalUncompressedSize
        self.detectedEncoding = detectedEncoding
    }
}

public enum ArchivePreviewState: Equatable, Sendable {
    case loaded(ArchivePreviewContents)
    case failure(ZipError)
    case unreadable
}

public struct ArchivePreviewReport: Equatable, Sendable {
    public let fileName: String
    public let format: ArchiveFormat?
    public let formatBadge: String?
    public let archiveSize: Int64?
    public let state: ArchivePreviewState

    public init(
        fileName: String,
        format: ArchiveFormat?,
        formatBadge: String?,
        archiveSize: Int64?,
        state: ArchivePreviewState
    ) {
        self.fileName = fileName
        self.format = format
        self.formatBadge = formatBadge
        self.archiveSize = archiveSize
        self.state = state
    }
}

public enum ArchivePreviewInspector {
    public static func badgeLabel(for format: ArchiveFormat?, url: URL) -> String? {
        guard let format else { return nil }
        switch format {
        case .zip: return "ZIP"
        case .sevenZip: return "7Z"
        case .rar: return "RAR"
        case .tar: return "TAR"
        case .gzip: return "GZ"
        case .tarGzip: return url.pathExtension.lowercased() == "tgz" ? "TGZ" : "TAR.GZ"
        }
    }

    public static func inspect(_ url: URL, limits: ArchivePreviewLimits = .quickLook) -> ArchivePreviewReport {
        let fileName = url.lastPathComponent
        var fileInfo = stat()
        let archiveSize: Int64? = lstat(url.path, &fileInfo) == 0 && (fileInfo.st_mode & S_IFMT == S_IFREG)
            ? fileInfo.st_size
            : nil

        let sniffedFormat = sniffFormat(url)
        if ArchiveFormat.isVolume(url) {
            return ArchivePreviewReport(
                fileName: fileName,
                format: sniffedFormat,
                formatBadge: badgeLabel(for: sniffedFormat, url: url),
                archiveSize: archiveSize,
                state: .failure(.multipart)
            )
        }

        do {
            let native = try NativeArchive(url, maxStreamBytes: limits.maxStreamBytes)
            let resolvedFormat = native?.format ?? sniffedFormat ?? .zip
            let resolvedSize = native?.archiveSize ?? archiveSize
            let members: [Member]
            let detectedEncoding: ZIPNameEncoding?

            if let native {
                if native.usesAES {
                    return ArchivePreviewReport(
                        fileName: fileName,
                        format: resolvedFormat,
                        formatBadge: badgeLabel(for: resolvedFormat, url: url),
                        archiveSize: resolvedSize,
                        state: .failure(.passwordRequired)
                    )
                }
                members = try native.read(password: nil, maxStreamBytes: limits.maxStreamBytes) { _, _ in }
                detectedEncoding = nil
            } else {
                let listing = try ZIPArchiveReader.readPlainZIP(url, encoding: .automatic, offerGBK: true) { _, _ in }
                members = listing.members
                detectedEncoding = listing.unmarkedZIP == nil ? nil : listing.encoding
            }

            let contents = buildContents(from: members, detectedEncoding: detectedEncoding, maxVisibleRows: limits.maxVisibleRows)
            return ArchivePreviewReport(
                fileName: fileName,
                format: resolvedFormat,
                formatBadge: badgeLabel(for: resolvedFormat, url: url),
                archiveSize: resolvedSize,
                state: .loaded(contents)
            )
        } catch let error as ZipError {
            return ArchivePreviewReport(
                fileName: fileName,
                format: sniffedFormat,
                formatBadge: badgeLabel(for: sniffedFormat, url: url),
                archiveSize: archiveSize,
                state: .failure(error)
            )
        } catch {
            return ArchivePreviewReport(
                fileName: fileName,
                format: sniffedFormat,
                formatBadge: badgeLabel(for: sniffedFormat, url: url),
                archiveSize: archiveSize,
                state: .unreadable
            )
        }
    }

    private static func sniffFormat(_ url: URL) -> ArchiveFormat? {
        guard let input = try? ArchiveInput(url) else {
            return ArchiveFormat.sniffFormat(url: url, prefix: nil)
        }
        let count = min(32, Int(input.info.st_size))
        let prefix = count > 0 ? try? input.bytes(at: 0, count: count) : nil
        return ArchiveFormat.sniffFormat(url: url, prefix: prefix)
    }

    private static func buildContents(
        from members: [Member],
        detectedEncoding: ZIPNameEncoding?,
        maxVisibleRows: Int
    ) -> ArchivePreviewContents {
        struct EntryMeta {
            let path: String
            let name: String
            let isDirectory: Bool
            let size: Int64
        }

        var entriesByPath = [String: EntryMeta]()
        var childrenByParent = [String: [String]]()
        var childSetsByParent = [String: Set<String>]()
        var fileCount = 0
        var totalUncompressedSize: Int64 = 0

        func register(_ path: String, name: String, isDirectory: Bool, size: Int64, parent: String) {
            if entriesByPath[path] == nil {
                entriesByPath[path] = EntryMeta(path: path, name: name, isDirectory: isDirectory, size: size)
            }
            if childSetsByParent[parent, default: []].insert(path).inserted {
                childrenByParent[parent, default: []].append(path)
            }
        }

        for member in members {
            let parts = member.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var currentPath = ""
            for (index, part) in parts.enumerated() {
                let parent = currentPath
                currentPath = currentPath.isEmpty ? part : currentPath + "/" + part
                let isLeaf = index == parts.count - 1
                let isDirectory = isLeaf ? member.directory : true
                register(currentPath, name: part, isDirectory: isDirectory, size: isLeaf ? member.size : 0, parent: parent)
            }
            if !member.directory {
                fileCount += 1
                totalUncompressedSize += member.size
            }
        }

        let folderCount = entriesByPath.values.reduce(0) { $0 + ($1.isDirectory ? 1 : 0) }
        let totalRowCount = entriesByPath.count

        for parent in Array(childrenByParent.keys) {
            childrenByParent[parent]?.sort { lhs, rhs in
                guard let left = entriesByPath[lhs], let right = entriesByPath[rhs] else { return false }
                if left.isDirectory != right.isDirectory { return left.isDirectory }
                let comparison = left.name.localizedStandardCompare(right.name)
                if comparison != .orderedSame { return comparison == .orderedAscending }
                return left.path < right.path
            }
        }

        var visibleRows = [ArchivePreviewRow]()
        visibleRows.reserveCapacity(min(totalRowCount, maxVisibleRows))

        func flatten(parent: String, depth: Int) {
            guard visibleRows.count < maxVisibleRows, let children = childrenByParent[parent] else { return }
            for path in children {
                guard visibleRows.count < maxVisibleRows, let meta = entriesByPath[path] else { return }
                let childCount = meta.isDirectory ? (childrenByParent[path]?.count ?? 0) : 0
                visibleRows.append(
                    ArchivePreviewRow(
                        path: meta.path,
                        name: meta.name,
                        depth: depth,
                        isDirectory: meta.isDirectory,
                        size: meta.size,
                        childCount: childCount
                    )
                )
                if meta.isDirectory {
                    flatten(parent: path, depth: depth + 1)
                }
            }
        }

        flatten(parent: "", depth: 0)

        return ArchivePreviewContents(
            visibleRows: visibleRows,
            totalRowCount: totalRowCount,
            fileCount: fileCount,
            folderCount: folderCount,
            totalUncompressedSize: totalUncompressedSize,
            detectedEncoding: detectedEncoding
        )
    }
}
