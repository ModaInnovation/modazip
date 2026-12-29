import Foundation
import ModaAppCore
import ZIPFoundation

enum Preset: CaseIterable {
    case share, backup, full

    func title(compact: Bool = false) -> String {
        switch self {
        case .share: tr("源码分享", compact ? "Share" : "Share source")
        case .backup: tr("项目备份", compact ? "Backup" : "Back up project")
        case .full: tr("完整归档", compact ? "Full" : "Full archive")
        }
    }
}

enum Filter: CaseIterable {
    case dependencies, builds, history, junk, ignored

    var title: String {
        switch self {
        case .dependencies: tr("依赖", "Dependencies")
        case .builds: tr("构建产物", "Build output")
        case .history: tr("Git 历史", "Git history")
        case .junk: tr("系统文件", "System files")
        case .ignored: ".gitignore"
        }
    }

    func matches(_ part: String, directory: Bool) -> Bool {
        switch self {
        case .dependencies: ["node_modules", "pods", "vendor", ".venv", "venv", ".yarn"].contains(part)
        case .builds: [".build", "build", "dist", "out", "target", "deriveddata", ".next"].contains(part)
        case .history: part == ".git"
        case .junk: directory ? part == "__macosx" : [".ds_store", "thumbs.db", "desktop.ini"].contains(part)
        case .ignored: false
        }
    }
}

enum OutputFormat: String, Sendable {
    case zip, sevenZip = "7z"
    var title: String { self == .zip ? "ZIP" : "7z" }
}

struct PackagePlan: Sendable {
    let sources: [Source]
    private(set) var preset: Preset = .share
    var keepSensitive = false
    var format: OutputFormat = .zip
    var volumeSize: Int64?
    var split: Bool { format == .sevenZip && volumeSize != nil }
    var encrypt = false
    var hideNames = false
    var encryptNames: Bool { format == .sevenZip && encrypt && hideNames }
    var excluded = Set(Filter.allCases)
    var choices = [String: Bool]()

    init(_ urls: [URL]) throws {
        sources = try Source.scan(urls)
        for source in sources where source.explicit && !source.blocked { choices[source.path] = true }
    }

    mutating func apply(_ preset: Preset) {
        self.preset = preset
        choices.removeAll()
        keepSensitive = preset != .share
        switch preset {
        case .share: excluded = Set(Filter.allCases)
        case .backup: excluded = [.dependencies, .builds, .junk]
        case .full: excluded = []
        }
    }

    func includes(_ source: Source) -> Bool {
        if source.blocked { return false }
        if let choice = choices[source.path] { return choice }
        if source.sensitive { return keepSensitive }
        return source.filters.isDisjoint(with: excluded)
    }

    var included: [Source] { sources.filter(includes) }
    var createTitle: String { tr("创建 \(format.title)", "Create \(format.title)") }

    var protectionDescription: String {
        if !encrypt { return tr("文件内容未加密。", "File contents are unencrypted.") }
        if encryptNames {
            return tr("使用 AES-256 加密，查看文件名和目录名需要密码。",
                      "AES-256 protects contents. A password is required to see file and folder names.")
        }
        return tr("使用 AES-256 加密内容，文件名和目录名仍然可见。",
                  "AES-256 protects contents. File and folder names remain visible.")
    }

    func write(to destination: URL, password: ArchivePassword? = nil) throws -> ArchiveFile {
        let files = included
        guard !files.isEmpty else { throw ZipError.invalid }
        guard encrypt == (password != nil) else { throw ZipError.passwordRequired }
        var remaining = Paths.maxBytes
        for source in files {
            guard source.size <= remaining else { throw ZipError.limit }
            remaining -= source.size
        }
        // SDK 需要回填首部。先写完整压缩包，再把整组分卷作为一个新目录发布。
        var scratch: Staging?
        var target = destination
        if format == .sevenZip, let volumeSize {
            guard (SevenVolumes.minimumSize...Paths.maxBytes).contains(volumeSize) else { throw ZipError.volumeSize }
            let stage = try Staging(beside: destination)
            target = stage.parent.url.appendingPathComponent(destination.lastPathComponent)
            try writeSeven(files, to: stage.root, password: password, hideNames: encryptNames)
            scratch = stage
        }
        var archive = try staged(at: destination, parent: scratch?.parent) { payload in
            var entry = payload
            if let stage = scratch, let volumeSize {
                entry = try withExtendedLifetime(stage) {
                    try SevenVolumes.split(stage.root, into: payload, destination: target, size: volumeSize)
                }
                scratch = nil
            } else if format == .sevenZip {
                try writeSeven(files, to: payload, password: password, hideNames: encryptNames)
            } else if let password {
                try writeEncrypted(files, to: payload, password: password)
            } else {
                let zip = try Archive(url: payload, accessMode: .create)
                for source in files {
                    try Task.checkCancellation()
                    try source.append(to: zip)
                }
            }
            if !split && chmod(payload.path, 0o600) != 0 { throw ZipError.destination }
            let verified = try ArchiveFile(entry, password: password, verifyAll: encrypt || format == .sevenZip)
            let ordered = verified.members.sorted { $0.path < $1.path }
            guard verified.namesHidden == encryptNames, ordered.count == files.count,
                  zip(ordered, files.sorted { $0.path < $1.path }).allSatisfy({
                $0.path == $1.path && $0.directory == $1.directory && $0.size == $1.size
            }) else { throw ZipError.invalid }
            return verified
        }
        try archive.published(at: target)
        return archive
    }
}
