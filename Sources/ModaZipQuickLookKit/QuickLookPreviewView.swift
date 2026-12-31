import ModaZipCore
import Observation
import SwiftUI

@Observable
@MainActor
public final class QuickLookPreviewModel {
    public var report: ArchivePreviewReport?
    public var language: QuickLookLanguage

    public init(report: ArchivePreviewReport? = nil, language: QuickLookLanguage = .resolved()) {
        self.report = report
        self.language = language
    }
}

public struct QuickLookPreviewView: View {
    public let model: QuickLookPreviewModel

    public init(model: QuickLookPreviewModel) {
        self.model = model
    }

    private var language: QuickLookLanguage { model.language }

    public var body: some View {
        VStack(spacing: 0) {
            if let report = model.report {
                header(for: report)
                Rectangle()
                    .fill(QuickLookTheme.separator)
                    .frame(height: 1)
                content(for: report)
            } else {
                loadingState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(QuickLookTheme.canvas)
        .tint(QuickLookTheme.accent)
        .environment(\.locale, language.locale)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text(language.tr("正在读取压缩包…", "Reading archive…"))
                .font(.system(size: 13))
                .foregroundStyle(QuickLookTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(for report: ArchivePreviewReport) -> some View {
        let isEncrypted = isEncryptedState(report.state)
        return HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isEncrypted ? QuickLookTheme.warning.opacity(0.14) : QuickLookTheme.accentSubtle)
                .frame(width: 36, height: 36)
                .overlay {
                    Image(systemName: isEncrypted ? "lock.fill" : "doc.zipper")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(isEncrypted ? QuickLookTheme.warning : QuickLookTheme.accentText)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(report.fileName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(QuickLookTheme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(report.fileName)

                    if let badge = report.formatBadge {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.3)
                            .foregroundStyle(QuickLookTheme.accentText)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(QuickLookTheme.accentSubtle)
                            )
                            .accessibilityLabel(language.tr("格式：\(badge)", "Format: \(badge)"))
                    }
                }

                metadataSubtitle(for: report)
            }

            Spacer(minLength: 8)

            HStack(spacing: 0) {
                Text(verbatim: "moda")
                    .foregroundStyle(QuickLookTheme.textPrimary)
                Text(verbatim: "Zip")
                    .foregroundStyle(QuickLookTheme.accentText)
            }
            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("modaZip")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(QuickLookTheme.card)
    }

    @ViewBuilder
    private func metadataSubtitle(for report: ArchivePreviewReport) -> some View {
        let separator = language.tr(" · ", " · ")
        let parts: [String] = {
            var items = [String]()
            if case .loaded(let contents) = report.state {
                items.append(language.formatCount(contents.fileCount, singular: "file", plural: "files", zhUnit: "个文件"))
                if contents.folderCount > 0 {
                    items.append(language.formatCount(contents.folderCount, singular: "folder", plural: "folders", zhUnit: "个文件夹"))
                }
                if contents.fileCount > 0 {
                    items.append(
                        language.tr(
                            "解压后 \(language.formatBytes(contents.totalUncompressedSize))",
                            "\(language.formatBytes(contents.totalUncompressedSize)) uncompressed"
                        )
                    )
                }
            }
            if let archiveSize = report.archiveSize {
                items.append(
                    language.tr(
                        "压缩包 \(language.formatBytes(archiveSize))",
                        "\(language.formatBytes(archiveSize)) archive"
                    )
                )
            }
            return items
        }()

        if !parts.isEmpty {
            let compactParts: [String] = {
                var items = [String]()
                if case .loaded(let contents) = report.state {
                    items.append(language.formatCount(contents.fileCount, singular: "file", plural: "files", zhUnit: "个文件"))
                }
                if let archiveSize = report.archiveSize {
                    items.append(language.formatBytes(archiveSize))
                }
                return items
            }()

            ViewThatFits(in: .horizontal) {
                Text(parts.joined(separator: separator))
                    .lineLimit(1)
                Text(compactParts.joined(separator: separator))
                    .lineLimit(1)
            }
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(QuickLookTheme.textSecondary)
        }
    }

    @ViewBuilder
    private func content(for report: ArchivePreviewReport) -> some View {
        switch report.state {
        case .loaded(let contents):
            if contents.isEmpty {
                statusCard(
                    symbol: "tray",
                    tint: QuickLookTheme.textSecondary,
                    title: language.tr("空压缩包", "Empty Archive"),
                    message: language.tr("此压缩包不包含任何文件或文件夹。", "This archive does not contain any files or folders."),
                    detail: nil
                )
            } else {
                entriesList(contents)
            }
        case .failure(let error):
            errorState(for: error)
        case .unreadable:
            statusCard(
                symbol: "exclamationmark.triangle.fill",
                tint: QuickLookTheme.danger,
                title: language.tr("无法读取压缩包", "Unable to Read Archive"),
                message: language.tr("请确认文件仍然存在且具有读取权限。", "Verify that the file exists and is readable."),
                detail: nil
            )
        }
    }

    private func entriesList(_ contents: ArchivePreviewContents) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(language.tr("名称", "Name"))
                Spacer()
                Text(language.tr("大小", "Size"))
                    .frame(width: 96, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(QuickLookTheme.textTertiary)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(QuickLookTheme.well)

            Rectangle()
                .fill(QuickLookTheme.separator)
                .frame(height: 1)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(contents.visibleRows.enumerated()), id: \.element.id) { index, row in
                        rowView(row)
                        if index < contents.visibleRows.count - 1 {
                            Rectangle()
                                .fill(QuickLookTheme.separator)
                                .frame(height: 1)
                                .padding(.leading, CGFloat(16 + min(row.depth, 8) * 16 + 22))
                        }
                    }
                }
            }
            .background(QuickLookTheme.card)

            if contents.truncatedRowCount > 0 {
                Rectangle()
                    .fill(QuickLookTheme.separator)
                    .frame(height: 1)
                HStack(spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(QuickLookTheme.accentText)
                        .accessibilityHidden(true)
                    Text(
                        language.tr(
                            "已显示前 \(contents.visibleRows.count) 项，另有 \(contents.truncatedRowCount) 项未显示。请在 modaZip 中打开以浏览全部内容。",
                            "Showing the first \(contents.visibleRows.count) entries; \(contents.truncatedRowCount) more omitted. Open in modaZip to browse all contents."
                        )
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(QuickLookTheme.textSecondary)
                    .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(QuickLookTheme.well)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rowView(_ row: ArchivePreviewRow) -> some View {
        let trailingText = row.isDirectory
            ? (row.childCount == 0
                ? language.tr("空", "Empty")
                : language.formatCount(row.childCount, singular: "item", plural: "items", zhUnit: "项"))
            : language.formatBytes(row.size)

        return HStack(spacing: 8) {
            Image(systemName: symbolName(for: row))
                .font(.system(size: 13))
                .foregroundStyle(row.isDirectory ? QuickLookTheme.accentText : QuickLookTheme.textSecondary)
                .frame(width: 16, alignment: .center)
                .accessibilityHidden(true)

            Text(row.name)
                .font(.system(size: 12.5, weight: row.isDirectory ? .medium : .regular))
                .foregroundStyle(QuickLookTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            Text(trailingText)
                .font(.system(size: 11.5))
                .monospacedDigit()
                .foregroundStyle(row.isDirectory ? QuickLookTheme.textTertiary : QuickLookTheme.textSecondary)
                .frame(width: 96, alignment: .trailing)
        }
        .padding(.leading, CGFloat(16 + min(row.depth, 8) * 16))
        .padding(.trailing, 16)
        .frame(height: 27)
        .contentShape(Rectangle())
        .help(row.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            row.isDirectory
                ? language.tr("文件夹 \(row.name)，\(trailingText)", "Folder \(row.name), \(trailingText)")
                : language.tr("文件 \(row.name)，\(trailingText)", "File \(row.name), \(trailingText)")
        )
    }

    private func isEncryptedState(_ state: ArchivePreviewState) -> Bool {
        if case .failure(let error) = state {
            return error == .passwordRequired || error == .encrypted
        }
        return false
    }

    private func errorState(for error: ZipError) -> some View {
        let info: (symbol: String, tint: Color, title: String, message: String, detail: String?) = {
            switch error {
            case .passwordRequired:
                return (
                    "lock.fill",
                    QuickLookTheme.warning,
                    language.tr("受密码保护的压缩包", "Password-Protected Archive"),
                    language.tr("出于隐私与安全考虑，快速查看不会在未解锁时读取加密内容。请在 modaZip 中打开并输入密码。",
                                "Quick Look does not decrypt protected contents. Open this archive in modaZip to unlock and browse it."),
                    nil
                )
            case .encrypted:
                return (
                    "lock.slash",
                    QuickLookTheme.warning,
                    language.tr("不支持的加密方式", "Unsupported Encryption"),
                    error.localizedMessage(isChinese: language == .chinese),
                    nil
                )
            case .unsafePath(let path):
                return (
                    "exclamationmark.shield.fill",
                    QuickLookTheme.danger,
                    language.tr("已阻止不安全的压缩包", "Unsafe Archive Blocked"),
                    language.tr("此压缩包包含链接、重名项或不安全路径，快速查看已拒绝展示内容。",
                                "This archive contains links, name collisions, or unsafe paths and cannot be previewed."),
                    path
                )
            case .redirection:
                return (
                    "exclamationmark.shield.fill",
                    QuickLookTheme.danger,
                    language.tr("已阻止不安全的压缩包", "Unsafe Archive Blocked"),
                    error.localizedMessage(isChinese: language == .chinese),
                    nil
                )
            case .limit:
                return (
                    "gauge.with.dots.needle.100percent",
                    QuickLookTheme.warning,
                    language.tr("超出快速查看限制", "Archive Exceeds Preview Limits"),
                    language.tr("此压缩包体积过大、条目过多，或解压流超过快速查看安全上限。请在 modaZip 中打开查看。",
                                "This archive has too many entries or exceeds the safe preview size limit. Open it in modaZip instead."),
                    nil
                )
            case .multipart:
                return (
                    "square.stack.3d.up",
                    QuickLookTheme.accentText,
                    language.tr("分卷压缩包", "Multi-Volume Archive"),
                    language.tr("快速查看仅支持预览单文件压缩包。请在 modaZip 中打开任一 7z 分卷以跨卷浏览。",
                                "Quick Look previews single-file archives only. Open any numbered 7z volume in modaZip to browse the set."),
                    nil
                )
            case .legacySolid, .missingRARChecksum, .unsupported:
                return (
                    "questionmark.folder",
                    QuickLookTheme.textSecondary,
                    language.tr("暂不支持预览此格式", "Preview Not Supported"),
                    error.localizedMessage(isChinese: language == .chinese),
                    nil
                )
            case .changed:
                return (
                    "exclamationmark.triangle.fill",
                    QuickLookTheme.danger,
                    language.tr("无法读取压缩包", "Unable to Read Archive"),
                    error.localizedMessage(isChinese: language == .chinese),
                    nil
                )
            default:
                return (
                    "exclamationmark.circle.fill",
                    QuickLookTheme.danger,
                    language.tr("无法预览压缩包", "Cannot Preview Archive"),
                    error.localizedMessage(isChinese: language == .chinese),
                    nil
                )
            }
        }()

        return statusCard(
            symbol: info.symbol,
            tint: info.tint,
            title: info.title,
            message: info.message,
            detail: info.detail
        )
    }

    private func statusCard(symbol: String, tint: Color, title: String, message: String, detail: String?) -> some View {
        VStack {
            Spacer(minLength: 20)
            VStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 48, height: 48)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(QuickLookTheme.textPrimary)
                    .multilineTextAlignment(.center)

                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(QuickLookTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(QuickLookTheme.textTertiary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(QuickLookTheme.well)
                        )
                }
            }
            .padding(24)
            .frame(maxWidth: 440)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(QuickLookTheme.card)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(QuickLookTheme.separator, lineWidth: 1)
                    }
            )
            .padding(.horizontal, 24)
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func symbolName(for row: ArchivePreviewRow) -> String {
        if row.isDirectory { return "folder.fill" }
        let ext = (row.name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "c", "h", "cpp", "hpp", "m", "mm", "py", "js", "ts", "jsx", "tsx", "rs", "go", "java", "kt", "rb", "sh", "zsh", "html", "css", "sql":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "yaml", "yml", "toml", "xml", "plist", "ini", "cfg", "conf", "csv":
            return "curlybraces"
        case "md", "markdown", "txt", "rtf", "log", "license":
            return "doc.text"
        case "pdf", "doc", "docx", "pages":
            return "doc.richtext"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "svg", "icns", "bmp":
            return "photo"
        case "mp4", "mov", "m4v", "mkv", "avi", "webm":
            return "film"
        case "mp3", "m4a", "wav", "flac", "aac", "ogg", "opus":
            return "waveform"
        case "zip", "7z", "rar", "tar", "gz", "gzip", "tgz", "bz2", "xz", "dmg":
            return "doc.zipper"
        case "ttf", "otf", "woff", "woff2":
            return "textformat"
        default:
            return "doc"
        }
    }
}
