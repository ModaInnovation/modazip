import AppKit
import UniformTypeIdentifiers

struct ExportPlan: Sendable {
    struct Item: Sendable {
        let path: String
        let directory: Bool
        var name: String { (path as NSString).lastPathComponent }
    }

    let selection: Set<String>
    private(set) var items = [Int: Item]()

    // 每个顶层文件或目录只承诺一次。以共同父目录为基准，保留分支路径和同名文件。
    init(rows: [Member], indexes: IndexSet) {
        selection = Set(indexes.map { rows[$0].path })
        guard let first = indexes.first else { return }
        var parent = rows[first].components.dropLast()
        for index in indexes.dropFirst() where !parent.isEmpty {
            let other = rows[index].components.dropLast()
            while !other.starts(with: parent) { parent = parent.dropLast() }
        }
        var seen = Set<String>()
        for index in indexes {
            let member = rows[index]
            let parts = member.components
            let path = parts.prefix(parent.count + 1).joined(separator: "/")
            if seen.insert(path).inserted {
                items[index] = Item(path: path, directory: member.directory || parts.count > parent.count + 1)
            }
        }
    }
}

// Finder 可能逐个或并发请求文件承诺。整批只读取一次，在所有选中内容验证通过后才发布。
actor ExportWriter {
    private let zip: ArchiveFile
    private let selection: Set<String>
    private var pending: Set<String>
    private var stage: Staging?

    init(zip: ArchiveFile, plan: ExportPlan) {
        self.zip = zip
        selection = plan.selection
        pending = Set(plan.items.values.map(\.path))
    }

    func write(_ item: ExportPlan.Item, to destination: URL) throws {
        try Task.checkCancellation()
        guard pending.remove(item.path) != nil else { throw CancellationError() }
        defer { if pending.isEmpty { stage = nil } }
        if stage == nil {
            do {
                stage = try zip.prepare(selection, beside: destination)
            } catch {
                discard()
                throw error
            }
        }
        guard let stage else { throw ZipError.destination }
        try stage.publish(stage.root.appendingPathComponent(item.path), to: destination)
    }

    func discard() {
        pending.removeAll()
        stage = nil
    }
}

@MainActor
final class FileDrag {
    private weak var workspace: Workspace?
    private let document: UUID
    private let plan: ExportPlan
    private let writer: ExportWriter
    private var jobs = [UUID: Task<Void, Never>]()
    private var cancelled = false

    init(zip: ArchiveFile, workspace: Workspace, rows: [Member], indexes: IndexSet) {
        self.workspace = workspace
        document = workspace.document
        plan = ExportPlan(rows: rows, indexes: indexes)
        writer = ExportWriter(zip: zip, plan: plan)
    }

    func provider(for row: Int) -> NSFilePromiseProvider? {
        guard let item = plan.items[row] else { return nil }
        let promise = FilePromise(drag: self, item: item)
        let type: UTType = item.directory ? .folder : .data
        let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: promise)
        provider.userInfo = promise
        return provider
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        for job in jobs.values { job.cancel() }
        workspace?.track { [writer] in await writer.discard() }
    }

    func write(_ item: ExportPlan.Item, to url: URL, completion: @escaping (Error?) -> Void) {
        guard !cancelled, let workspace, workspace.document == document, workspace.job == nil,
              workspace.drag == nil || workspace.drag === self else {
            completion(CocoaError(.userCancelled))
            return
        }
        workspace.drag = self
        workspace.exporting = true
        let id = UUID()
        jobs[id] = workspace.track { [self] in
            var failure: Error?
            do {
                try await writer.write(item, to: url)
            } catch {
                failure = error is CancellationError ? CocoaError(.userCancelled) : error
                if !cancelled { workspace.report(error) }
            }
            jobs[id] = nil
            if jobs.isEmpty { workspace.exporting = false }
            completion(failure)
        }
    }
}

@MainActor
private final class FilePromise: NSObject, NSFilePromiseProviderDelegate {
    let drag: FileDrag
    let item: ExportPlan.Item

    init(drag: FileDrag, item: ExportPlan.Item) {
        self.drag = drag
        self.item = item
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        item.name
    }

    // 系统默认从主队列发起请求，所有解压、校验和提交均交给 ExportWriter。
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        nonisolated(unsafe) let completion = completionHandler
        MainActor.assumeIsolated { drag.write(item, to: url, completion: completion) }
    }
}
