import ModaAppCore
import ModaDesign
import SwiftUI
import UniformTypeIdentifiers

extension ArchiveFormat {
    var contentType: UTType {
        switch self {
        case .zip: .zip
        case .sevenZip: UTType(importedAs: "org.7-zip.7-zip-archive", conformingTo: .archive)
        case .rar: UTType(importedAs: "com.rarlab.rar-archive", conformingTo: .archive)
        case .gzip: .gzip
        }
    }

    var title: String {
        switch self {
        case .zip: "ZIP"
        case .sevenZip: "7z"
        case .rar: "RAR"
        case .gzip: tr("Gzip（.gz）", "Gzip (.gz)")
        }
    }
}

@MainActor @Observable
final class ArchiveDefaults {
    private let application: URL
    private let lookup: (UTType) -> URL?
    private let request: @MainActor (URL, UTType) async throws -> Void
    private(set) var handlers = [ArchiveFormat: URL]()
    private(set) var pending: ArchiveFormat?
    var failed: ArchiveFormat?

    init(application: URL = Bundle.main.bundleURL,
         lookup: @escaping (UTType) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
         request: @escaping @MainActor (URL, UTType) async throws -> Void = {
             try await NSWorkspace.shared.setDefaultApplication(at: $0, toOpen: $1)
         }) {
        self.application = application
        self.lookup = lookup
        self.request = request
    }

    func isDefault(_ format: ArchiveFormat) -> Bool {
        handlers[format]?.resolvingSymlinksInPath().path == application.resolvingSymlinksInPath().path
    }

    func refresh() {
        for format in ArchiveFormat.allCases {
            handlers[format] = lookup(format.contentType)
        }
        if let failed, isDefault(failed) { self.failed = nil }
    }

    func makeDefault(_ format: ArchiveFormat) async {
        guard pending == nil else { return }
        failed = nil
        refresh()
        guard !isDefault(format) else { return }
        pending = format
        defer { pending = nil }
        // 以系统回读为准，用户取消或在访达里另选应用后也能显示真实状态。
        try? await request(application, format.contentType)
        refresh()
        if !isDefault(format) { failed = format }
    }
}

struct ArchiveDefaultsSection: View {
    let defaults: ArchiveDefaults
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ModaSettingsSection(tr("默认打开方式", "Default App for Archives")) {
            ForEach(ArchiveFormat.allCases, id: \.self) { format in
                if format != ArchiveFormat.allCases.first { ModaSettingsDivider() }
                ModaSettingRow(format.title) {
                    if defaults.pending == format {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(tr("正在更改打开方式", "Changing default app"))
                    } else if defaults.isDefault(format) {
                        Label("modaZip", systemImage: "checkmark").foregroundStyle(ModaTheme.accentText)
                    } else {
                        HStack(spacing: 12) {
                            Text(defaults.handlers[format]?.deletingPathExtension().lastPathComponent
                                 ?? tr("未设置", "None"))
                                .foregroundStyle(ModaTheme.textSecondary)
                                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160, alignment: .trailing)
                            Button(tr("使用 modaZip", "Use modaZip")) {
                                Task { await defaults.makeDefault(format) }
                            }
                            .buttonStyle(ActionStyle(size: .small))
                            .disabled(defaults.pending != nil)
                            .accessibilityLabel(tr("默认使用 modaZip 打开 \(format.title)",
                                                   "Make modaZip the default for \(format.title)"))
                        }
                    }
                }
            }
        }
        .onChange(of: phase, initial: true) { defaults.refresh() }
        if let format = defaults.failed {
            ModaInlineBanner(tone: .info, message: tr(
                "\(format.title) 的默认应用未更改。也可以在访达中选中文件，点「显示简介」→「打开方式」，选取 modaZip 后点「全部更改」。",
                "The default for \(format.title) didn’t change. In Finder, select a file, choose Get Info → Open with, select modaZip and click Change All."
            ), onDismiss: { defaults.failed = nil })
        }
    }
}
