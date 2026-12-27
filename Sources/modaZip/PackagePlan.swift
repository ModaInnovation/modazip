import Foundation
import ModaAppCore
import ZIPFoundation

enum Preset: CaseIterable {
    case share, backup, full

    var title: String {
        switch self {
        case .share: tr("源码分享", "Share source")
        case .backup: tr("项目备份", "Back up project")
        case .full: tr("完整归档", "Full archive")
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
        case .junk: tr("系统垃圾", "System files")
        case .ignored: ".gitignore"
        }
    }

    func matches(_ part: String) -> Bool {
        switch self {
        case .dependencies: ["node_modules", "pods", "vendor", ".venv", "venv", ".yarn"].contains(part)
        case .builds: [".build", "build", "dist", "out", "target", "deriveddata", ".next"].contains(part)
        case .history: part == ".git"
        case .junk: [".ds_store", "__macosx", "thumbs.db", "desktop.ini"].contains(part) || part.hasPrefix("._")
        case .ignored: false
        }
    }
}

struct PackagePlan: Sendable {
    let sources: [Source]
    private(set) var preset: Preset = .share
    var keepSensitive = false
    var encrypt = false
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

    func write(to destination: URL, password: ZIPPassword? = nil) throws -> ArchiveFile {
        let files = included
        guard !files.isEmpty else { throw ZipError.invalid }
        guard encrypt == (password != nil) else { throw ZipError.passwordRequired }
        var remaining = Paths.maxBytes
        for source in files {
            guard source.size <= remaining else { throw ZipError.limit }
            remaining -= source.size
        }
        var archive = try staged(at: destination) { payload in
            if let password {
                try writeEncrypted(files, to: payload, password: password)
            } else {
                let zip = try Archive(url: payload, accessMode: .create)
                for source in files {
                    try Task.checkCancellation()
                    try source.append(to: zip)
                }
            }
            guard chmod(payload.path, 0o600) == 0 else { throw ZipError.destination }
            let verified = try ArchiveFile(payload, password: password, verifyAll: encrypt)
            guard verified.members.count == files.count, zip(verified.members, files).allSatisfy({
                $0.path == $1.path && $0.directory == $1.directory && $0.size == $1.size
            }) else { throw ZipError.invalid }
            return verified
        }
        try archive.published(at: destination)
        return archive
    }
}
