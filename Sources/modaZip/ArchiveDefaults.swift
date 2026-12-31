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
        case .tar: UTType("public.tar-archive") ?? UTType(importedAs: "public.tar-archive", conformingTo: .archive)
        case .gzip: .gzip
        case .tarGzip: UTType(importedAs: "org.gnu.gnu-zip-tar-archive", conformingTo: .gzip)
        }
    }

    var secondaryContentTypes: [UTType] {
        self == .zip ? [UTType("com.pkware.zip-archive")].compactMap { $0 } : []
    }

    var declaredContentTypes: [UTType] {
        [contentType] + secondaryContentTypes
    }

    var suffixes: String {
        // macOS 对同一内容类型的后缀共用一个默认应用。
        self == .gzip ? tr(".gz、.gzip、.tar.gz", ".gz, .gzip, .tar.gz") : "." + rawValue
    }
}

@MainActor @Observable
final class ArchiveDefaults {
    private let application: URL
    private let lookup: (UTType) -> URL?
    private let request: @MainActor (URL, UTType) async throws -> Void
    private(set) var handlers = [ArchiveFormat: URL]()
    private(set) var selected = Set<ArchiveFormat>()
    private(set) var pending: ArchiveFormat?
    var failed = [ArchiveFormat]()

    init(application: URL = Bundle.main.bundleURL,
         lookup: @escaping (UTType) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
         request: @escaping @MainActor (URL, UTType) async throws -> Void = {
             try await NSWorkspace.shared.setDefaultApplication(at: $0, toOpen: $1)
         }) {
        self.application = application
        self.lookup = lookup
        self.request = request
    }

    private func matchesApplication(_ url: URL?) -> Bool {
        url?.resolvingSymlinksInPath().path == application.resolvingSymlinksInPath().path
    }

    func isDefault(_ format: ArchiveFormat) -> Bool {
        matchesApplication(handlers[format])
    }

    var available: Set<ArchiveFormat> {
        Set(ArchiveFormat.allCases.filter { !isDefault($0) })
    }

    func setSelected(_ formats: Set<ArchiveFormat>, isOn: Bool) {
        guard pending == nil else { return }
        if isOn {
            selected.formUnion(formats.intersection(available))
        } else {
            selected.subtract(formats)
            failed.removeAll { formats.contains($0) }
        }
    }

    func refresh() {
        for format in ArchiveFormat.allCases {
            let primary = lookup(format.contentType)
            if matchesApplication(primary),
               let fallback = format.secondaryContentTypes.compactMap(lookup).first(where: { !matchesApplication($0) }) {
                handlers[format] = fallback
            } else {
                handlers[format] = primary
            }
        }
        selected.formIntersection(available)
        failed.removeAll { !selected.contains($0) }
    }

    func applySelection() async {
        guard pending == nil, !selected.isEmpty else { return }
        failed.removeAll()
        refresh()
        defer { pending = nil }
        // 按界面顺序逐个等待系统确认。每次回读，跳过已生效的关联，保留可重试的选择。
        for format in ArchiveFormat.allCases where selected.contains(format) {
            guard !Task.isCancelled else { break }
            pending = format
            if !matchesApplication(lookup(format.contentType)) {
                try? await request(application, format.contentType)
            }
            if matchesApplication(lookup(format.contentType)) {
                for extra in format.secondaryContentTypes {
                    if let current = lookup(extra), !matchesApplication(current) {
                        try? await request(application, extra)
                    }
                }
            }
            refresh()
            if !isDefault(format) { failed.append(format) }
        }
    }
}

struct ArchiveDefaultsSection: View {
    let defaults: ArchiveDefaults
    @Environment(\.scenePhase) private var phase

    private func selection(for formats: Set<ArchiveFormat>) -> Binding<Bool> {
        Binding(get: { defaults.selected.isSuperset(of: formats) },
                set: { defaults.setSelected(formats, isOn: $0) })
    }

    private func row(_ format: ArchiveFormat) -> some View {
        HStack {
            if defaults.isDefault(format) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(ModaTheme.accentText)
                    .frame(width: 20).accessibilityHidden(true)
                Text(format.suffixes)
                Spacer()
                Text("modaZip").foregroundStyle(ModaTheme.accentText)
            } else {
                ModaCheckbox(format.suffixes, isOn: selection(for: [format]))
                    .disabled(defaults.pending != nil)
                Spacer()
                if defaults.pending == format {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(tr("正在更改打开方式", "Changing default app"))
                } else {
                    Text(defaults.handlers[format]?.deletingPathExtension().lastPathComponent ?? tr("未设置", "None"))
                        .foregroundStyle(ModaTheme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .font(ModaTypography.body)
        .frame(minHeight: ModaSettingsLayout.rowMinHeight)
    }

    var body: some View {
        let available = defaults.available
        ModaSettingsSection(tr("默认打开方式", "Default App for Archives")) {
            ForEach(ArchiveFormat.allCases, id: \.self) { format in
                if format != ArchiveFormat.allCases.first { ModaSettingsDivider() }
                row(format)
            }
            if !available.isEmpty {
                ModaSettingsDivider()
                HStack {
                    ModaCheckbox(tr("全选", "Select All"), isOn: selection(for: available),
                                 isIndeterminate: !defaults.selected.isEmpty && defaults.selected != available)
                    Spacer()
                    Button(tr("使用 modaZip", "Use modaZip")) {
                        Task { await defaults.applySelection() }
                    }
                    .buttonStyle(ActionStyle(prominent: true))
                    .disabled(defaults.selected.isEmpty)
                    .accessibilityLabel(tr("默认使用 modaZip 打开所选格式", "Set modaZip as the default for selected formats"))
                }
                .frame(minHeight: ModaSettingsLayout.rowMinHeight)
                .disabled(defaults.pending != nil)
            }
        }
        .onChange(of: phase, initial: true) { defaults.refresh() }
        if defaults.pending == nil, !defaults.failed.isEmpty {
            let names = defaults.failed.map(\.suffixes).joined(separator: tr("、", ", "))
            ModaInlineBanner(tone: .info, message: tr(
                "\(names) 的默认应用未更改。可以重试，或在访达的「显示简介」→「打开方式」中选取 modaZip，点「全部更改」。",
                "The default app didn’t change for \(names). Retry or use Finder → Get Info → Open with → modaZip → Change All."
            ), onDismiss: { defaults.failed.removeAll() })
        }
    }
}
