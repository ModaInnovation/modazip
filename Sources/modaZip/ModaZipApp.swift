import ModaAppCore
import ModaDesign
import ModaDiagnostics
import ModaUpdate
import SwiftUI
import UniformTypeIdentifiers

@main
struct ModaZipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var settingsPage = SettingsPage.general

    var body: some Scene {
        Window("modaZip", id: "archive") {
            WorkspaceView(model: delegate.model, settingsPage: $settingsPage)
                .frame(minWidth: 820, minHeight: 530)
                .appLocale().modaAppearance()
        }
        .defaultSize(width: 1000, height: 630)
        .commands {
            CommandGroup(after: .appInfo) {
                UpdateCommand(page: $settingsPage)
            }
            CommandGroup(replacing: .help) {
                Link(tr("访问 modaZip 官网", "Visit the modaZip Website"), destination: ProductLinks.website)
                Link(tr("反馈问题…", "Send Feedback…"), destination: ProductLinks.feedback)
            }
            CommandGroup(replacing: .newItem) {
                Button(tr("打开压缩包…", "Open Archive…")) { delegate.model.choose(create: false) }
                    .keyboardShortcut("o")
                Button(tr("新建压缩包…", "New Archive…")) { delegate.model.choose(create: true) }
                    .keyboardShortcut("n")
            }
        }
        Settings { Preferences(page: $settingsPage).appLocale().modaAppearance() }
            .defaultSize(width: 780, height: 580)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Workspace()

    func applicationDidFinishLaunching(_ notification: Notification) {
        ModaAppearancePreference.shared.applyToApplication()
        let updates = UpdateCenter.shared
        updates.onEvent = DiagnosticCenter.shared.updateEventHandler()
        updates.updateBlocker = { [weak self] in self?.model.updateBlocker }
        updates.start()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        model.receive(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.endEditing() else { return .terminateCancel }
        let tasks = model.closeDocument()
        guard !tasks.isEmpty else { return .terminateNow }
        Task {
            for task in tasks { await task.value }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@MainActor
private final class ArchiveFilter: NSObject, NSOpenSavePanelDelegate {
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || ArchiveFormat.shouldOpen(url)
    }
}

@MainActor
final class TarGzipSaveDelegate: NSObject, NSOpenSavePanelDelegate {
    nonisolated static func normalize(_ filename: String) -> String {
        guard !filename.isEmpty, filename != ".", filename != ".." else { return filename }
        let lower = filename.lowercased()
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar.gzip") {
            return filename
        }
        if lower.hasSuffix(".tar") {
            return filename + ".gz"
        }
        if lower.hasSuffix(".gz"), filename.count > 3 {
            return String(filename.dropLast(3)) + ".tar.gz"
        }
        if lower.hasSuffix(".gzip"), filename.count > 5 {
            return String(filename.dropLast(5)) + ".tar.gz"
        }
        return filename + ".tar.gz"
    }

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        okFlag ? Self.normalize(filename) : filename
    }
}

actor FileWorker {
    func perform<T: Sendable>(_ operation: @Sendable () throws -> T) rethrows -> T { try operation() }
}

@Observable @MainActor
final class Workspace {
    let worker = FileWorker()
    private let archiveFilter = ArchiveFilter()
    private let tarGzipSaveDelegate = TarGzipSaveDelegate()
    @ObservationIgnored private var browserTasks = [UUID: Task<Void, Never>]()
    @ObservationIgnored var closePreview: (() -> Void)?
    var exporting = false
    @ObservationIgnored weak var drag: FileDrag?
    var job: Task<Void, Never>?
    var document = UUID()
    var editor: ZIPSession?
    var archive: BrowserIndex? {
        didSet {
            if oldValue?.zip.password !== archive?.zip.password { oldValue?.zip.password?.clear() }
        }
    }
    var plan: PackagePlan?
    var result: URL?
    var issue: String?

    var updateBlocker: String? {
        if job != nil || exporting || !browserTasks.isEmpty {
            return tr("请等当前操作完成后再更新。", "Wait for the current operation to finish before updating.")
        }
        if editor?.draft.dirty == true {
            return tr("请先保存或放弃 ZIP 更改。", "Save or discard your ZIP changes before updating.")
        }
        return nil
    }

    @discardableResult
    func track(_ action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task {
            await action()
            browserTasks[id] = nil
        }
        browserTasks[id] = task
        return task
    }

    @discardableResult
    func stopBrowserWork() -> [Task<Void, Never>] {
        closePreview?()
        drag?.cancel()
        let tasks = Array(browserTasks.values)
        for task in tasks { task.cancel() }
        return tasks
    }

    @discardableResult
    func closeDocument(window: NSWindow? = nil) -> [Task<Void, Never>] {
        let tasks = stopBrowserWork() + [job].compactMap { $0 }
        job?.cancel()
        if let window {
            // Finder 打开文件时，SwiftUI 会在同一事件中关闭并重开原窗口。
            // 立即取消读写，确认窗口已关闭后再丢弃会话，以便用户取消解锁。
            Task { @MainActor in
                if !window.isVisible && !window.isMiniaturized { clearSession() }
            }
        } else {
            clearSession()
        }
        return tasks
    }

    private func clearSession() {
        if archive?.zip.password != nil {
            archive = nil
            document = UUID()
        }
    }

    func report(_ error: Error) {
        if error is CancellationError { return }
        issue = (error as? ZipError)?.errorDescription ?? tr("无法完成操作，请检查文件格式、权限和可用空间。",
                                                            "Check the file format, permissions and available space.")
    }

    func run<T: Sendable>(committing: Bool = false,
                          _ operation: @escaping @MainActor (FileWorker) async throws -> T,
                          finish: @escaping (T) -> Void) {
        guard job == nil else { return }
        stopBrowserWork()
        result = nil
        issue = nil
        job = Task {
            defer { job = nil }
            do {
                let value = try await operation(worker)
                if !committing { try Task.checkCancellation() }
                finish(value)
            } catch {
                report(error)
            }
        }
    }

    func choose(create: Bool) {
        guard job == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = create
        panel.allowsMultipleSelection = create
        panel.showsHiddenFiles = create
        if !create {
            panel.delegate = archiveFilter
            panel.message = tr("打开 ZIP、7z、RAR、TAR、Gzip 或任一 7z 分卷。", "Open a ZIP, 7z, RAR, TAR, Gzip or any numbered 7z volume.")
        }
        panel.prompt = create ? tr("查看清单", "Review") : tr("打开", "Open")
        guard panel.runModal() == .OK, let url = panel.urls.first else { return }
        if create { review(panel.urls) } else { open(url) }
    }

    @discardableResult
    func receive(_ urls: [URL]) -> Bool {
        guard job == nil, let first = urls.first, urls.allSatisfy(\.isFileURL) else { return false }
        do {
            if let volume = try SevenVolumes.entry(urls) { open(volume) }
            else if urls.count == 1 && ArchiveFormat.shouldOpen(first) { open(first) }
            else { review(urls) }
        } catch {
            report(error)
            return false
        }
        return true
    }

    func review(_ urls: [URL]) {
        guard endEditing() else { return }
        run({ worker in try await worker.perform { try PackagePlan(urls) } }) { plan in
            self.document = UUID()
            self.archive = nil
            self.plan = plan
        }
    }

    private static func confirmGBK(_ url: URL) -> Bool {
        let alert = NSAlert()
        alert.messageText = tr("使用简体中文（GBK）打开？", "Open with Chinese (GBK)?")
        alert.informativeText = tr("自动识别时「\(url.lastPathComponent)」中的文件或文件夹出现重名。使用 GBK 可区分这些名称，打开后请核对路径。",
                                   "Automatic detection found conflicting names in “\(url.lastPathComponent)”. GBK separates them. Check the paths after opening.")
        alert.addButton(withTitle: tr("使用 GBK 打开", "Open with GBK"))
        alert.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    func open(_ url: URL, confirmGBK: @escaping @MainActor (URL) -> Bool = Workspace.confirmGBK) {
        guard endEditing() else { return }
        run({ worker in
            let volumes = try await worker.perform { SevenVolumes.matches(url) ? try SevenVolumes(url) : nil }
            var password: ArchivePassword?
            while true {
                try Task.checkCancellation()
                do {
                    let index = try await worker.perform { [password] in
                        try BrowserIndex(ArchiveFile(url, password: password, volumes: volumes, offerGBK: true))
                    }
                    if index.zip.nameEncoding == .gbk {
                        try Task.checkCancellation()
                        guard confirmGBK(url) else { throw CancellationError() }
                        try await worker.perform { try index.zip.verifyZIPSource() }
                    }
                    return index
                } catch let error as ZipError where error == .passwordRequired || error == .wrongPassword {
                    try Task.checkCancellation()
                    password?.clear()
                    password = try ArchivePassword.request(for: url, retry: error == .wrongPassword)
                }
            }
        }) { self.show($0) }
    }

    func changeEncoding(_ encoding: ZIPNameEncoding) {
        guard editor == nil, let zip = archive?.zip, let previous = zip.nameEncoding, previous != encoding else { return }
        run({ worker in
            do {
                return try await worker.perform { try BrowserIndex(zip.changingEncoding(to: encoding)) }
            } catch {
                // 保留上一次验证通过的列表和编码，丢弃选择、旧表格和未完成的文件承诺。
                self.document = UUID()
                throw error
            }
        }) { self.show($0) }
    }

    func show(_ archive: BrowserIndex) {
        document = UUID()
        plan = nil
        self.archive = archive
    }

    func save(_ plan: PackagePlan) {
        let panel = NSSavePanel()
        if plan.split {
            panel.nameFieldLabel = tr("新文件夹：", "New folder:")
            panel.nameFieldStringValue = "Archive"
            panel.message = tr("将在新文件夹内保存同名分卷，例如 Archive/Archive.7z.001。",
                               "Saves the volumes in a new folder, for example Archive/Archive.7z.001.")
        } else if plan.format == .tarGzip {
            panel.delegate = tarGzipSaveDelegate
            panel.nameFieldStringValue = "Archive.tar.gz"
        } else {
            guard let type = UTType(filenameExtension: plan.format.rawValue) else { return report(ZipError.unsupported) }
            panel.allowedContentTypes = [type]
            panel.nameFieldStringValue = "Archive." + plan.format.rawValue
        }
        if let source = plan.sources.first {
            var parent = source.url
            for _ in source.path.split(separator: "/") { parent.deleteLastPathComponent() }
            panel.directoryURL = parent
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run({ worker in
            let password = plan.shouldEncrypt ? try ArchivePassword.request(for: url, creating: plan) : nil
            return try await worker.perform { try BrowserIndex(plan.write(to: url, password: password)) }
        }) { index in
            self.show(index)
            self.result = index.zip.url
        }
    }

    func extract(_ zip: ArchiveFile, paths: Set<String>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = zip.url.deletingLastPathComponent()
        let stem = zip.extractionName
        let name = ["", ".", ".."].contains(stem) ? "Archive" : stem
        panel.message = tr("将在所选位置新建「\(name)」文件夹。", "Creates a new folder named “\(name)” here.")
        panel.prompt = tr("解压", "Extract")
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let target = parent.appendingPathComponent(name)
        run({ worker in try await worker.perform { try zip.extract(paths, to: target) } }) { self.result = target }
    }
}

private struct WorkspaceView: View {
    let model: Workspace
    @Binding var settingsPage: SettingsPage
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                BrandName("Zip", size: 22).padding(.trailing, 8)
                Button(tr("打开压缩包…", "Open Archive…"), systemImage: "folder") { model.choose(create: false) }
                Button(tr("新建压缩包…", "New Archive…"), systemImage: "plus") { model.choose(create: true) }
                Spacer()
                if let archive = model.archive {
                    Label(archive.zip.url.lastPathComponent, systemImage: archive.zip.password == nil ? "doc.zipper" : "lock.fill")
                        .lineLimit(1).truncationMode(.middle).help(archive.zip.url.path)
                }
                ModaUpdatePill {
                    settingsPage = .updates
                    openSettings()
                }
                SettingsLink { Image(systemName: "gearshape") }
                    .accessibilityLabel(tr("设置", "Settings"))
                    .help(tr("设置", "Settings"))
            }
            .buttonStyle(ActionStyle()).padding(14).disabled(model.job != nil)
            Divider()
            if let task = model.job {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(tr("正在处理…", "Working…"))
                    Spacer()
                    Button(tr("取消", "Cancel")) { task.cancel() }
                }.padding(12)
            } else if model.exporting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(tr("正在导出…", "Exporting…"))
                    Spacer()
                    Button(tr("取消", "Cancel")) { model.drag?.cancel() }
                }.padding(12)
            } else if let error = model.issue {
                ModaInlineBanner(tone: .error, message: error, onDismiss: { model.issue = nil }).padding(12)
            } else if let output = model.result {
                ModaInlineBanner(tone: .success, message: tr("已保存 \(output.lastPathComponent)", "Saved \(output.lastPathComponent)"),
                                 actionTitle: tr("在访达中显示", "Show in Finder"),
                                 onAction: { NSWorkspace.shared.activateFileViewerSelecting([output]) },
                                 onDismiss: { model.result = nil }).padding(12)
            }
            Group {
                if let index = model.archive {
                    Browser(index: index, workspace: model)
                } else if let plan = model.plan {
                    Composer(plan: plan, save: model.save)
                } else {
                    ContentUnavailableView {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable().scaledToFit().frame(width: 88, height: 88)
                            .accessibilityHidden(true)
                        Text(tr("拖入压缩包或项目文件夹", "Drop an archive or project folder"))
                    } description: {
                        Text(tr("浏览 ZIP、7z、RAR、TAR 和 Gzip，或检查打包清单后创建 ZIP、7z、tar.gz。",
                                "Browse ZIP, 7z, RAR, TAR and Gzip archives or review files to create a ZIP, 7z or tar.gz archive."))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
            }
            .id(model.document)
            .disabled(model.job != nil)
        }
        .background(ModaTheme.canvas).tint(ModaTheme.accentFill)
        .background(WorkspaceWindow(model: model))
        .sheet(item: Bindable(model).editor) { session in
            ZIPEditor(session: session, workspace: model).interactiveDismissDisabled()
        }
        .dropDestination(for: URL.self) { urls, _ in model.receive(urls) }
    }
}

private struct WorkspaceWindow: NSViewRepresentable {
    let model: Workspace

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) { view.model = model }

    final class Observer: NSView {
        weak var model: Workspace?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            if let newWindow {
                center.addObserver(self, selector: #selector(windowWillClose),
                                   name: NSWindow.willCloseNotification, object: newWindow)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func windowWillClose(_ notification: Notification) {
            model?.closeDocument(window: notification.object as? NSWindow)
        }
    }
}
