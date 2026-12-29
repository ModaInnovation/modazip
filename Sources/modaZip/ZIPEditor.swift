import ModaAppCore
import ModaDesign
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class ZIPSession: Identifiable {
    var draft: ZIPDraft
    var selection: UUID?
    let folder: String

    init(_ zip: ArchiveFile, selected: String?, folder: String) {
        let initial = ZIPDraft(zip)
        draft = initial
        let item = initial.items.first { $0.path == selected }
        selection = item?.id
        if let selected, item?.directory != false {
            self.folder = selected + "/"
        } else {
            self.folder = folder
        }
    }

    var selected: ZIPDraft.Item? { draft.items.first { $0.id == selection } }

    var prefix: String {
        guard let selected else { return folder }
        if selected.directory { return selected.path + "/" }
        guard let slash = selected.path.lastIndex(of: "/") else { return "" }
        return String(selected.path.prefix(through: slash))
    }
}

extension Workspace {
    func edit(_ zip: ArchiveFile, selected: String?, folder: String) {
        guard job == nil, editor == nil, zip.zipOrigin != nil else { return }
        stopBrowserWork()
        result = nil
        issue = nil
        editor = ZIPSession(zip, selected: selected, folder: folder)
    }

    @discardableResult
    func endEditing() -> Bool {
        guard let editor else { return true }
        guard job == nil else { return false }
        if editor.draft.dirty {
            let alert = NSAlert()
            alert.messageText = tr("放弃未保存的更改？", "Discard unsaved changes?")
            alert.informativeText = editor.draft.zip.url.lastPathComponent
            alert.addButton(withTitle: tr("继续编辑", "Keep Editing"))
            alert.addButton(withTitle: tr("放弃更改", "Discard Changes")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        self.editor = nil
        issue = nil
        return true
    }

    func applyEdit(_ change: ZIPDraft.Change) {
        guard let editor else { return }
        let draft = editor.draft
        run({ worker in
            try await worker.perform {
                var updated = draft
                try updated.apply(change)
                return updated
            }
        }) { updated in
            editor.draft = updated
            if case .add = change { editor.selection = updated.items.last?.id }
        }
    }

    func saveEdits(as copy: URL? = nil) {
        guard let editor else { return }
        let draft = editor.draft
        run(committing: true, { worker in
            try await worker.perform { try BrowserIndex(draft.save(as: copy)) }
        }) { index in
            self.editor = nil
            self.show(index)
            self.result = index.zip.url
        }
    }
}

struct ZIPEditor: View {
    @Bindable var session: ZIPSession
    let workspace: Workspace
    @State private var changesOnly = false

    private var draft: ZIPDraft { session.draft }
    private var selected: ZIPDraft.Item? {
        guard let item = session.selected, !changesOnly || item.changed else { return nil }
        return item
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label(draft.zip.url.lastPathComponent, systemImage: draft.zip.password == nil ? "doc.zipper" : "lock.fill")
                    .font(ModaTypography.sectionTitle).lineLimit(1).truncationMode(.middle)
                Spacer()
                ModaCheckbox(tr("仅看更改", "Changes only"), isOn: $changesOnly)
            }
            actions
            List(selection: $session.selection) {
                ForEach(draft.items) { item in
                    if !changesOnly || item.changed {
                        HStack {
                            Label(item.path, systemImage: item.directory ? "folder" : "doc")
                                .strikethrough(item.removed)
                            Spacer()
                            if item.changed { Text(summary(item)).font(.callout).bold() }
                        }
                        .lineLimit(1).truncationMode(.middle).help(item.path).tag(item.id)
                    }
                }
            }.listStyle(.inset).scrollContentBackground(.hidden).background(ModaTheme.surfaceElevated)
            if let item = selected, item.changed {
                VStack(alignment: .leading) {
                    if let path = item.original?.path {
                        Text(tr("原路径：\(path)", "Original path: \(path)"))
                    }
                    if let source = item.input, !item.removed {
                        Text(tr("来源：\(source.url.path)", "Source: \(source.url.path)")).help(source.url.path)
                    }
                }
                .font(.callout).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let message = workspace.issue {
                ModaInlineBanner(tone: .error, message: message, onDismiss: { workspace.issue = nil })
            }
            if let task = workspace.job {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(tr("正在处理…", "Working…"))
                    Spacer()
                    Button(tr("取消", "Cancel")) { task.cancel() }
                }
            } else {
                footer
            }
        }
        .padding(18).frame(width: 740, height: 480).background(ModaTheme.canvas)
        .tint(ModaTheme.accentFill)
    }

    // 快捷键的闭包可能早于列表选中项更新。执行时再取目标，避免操作上一行。
    private var file: ZIPDraft.Item? {
        guard let selected, !selected.directory, !selected.removed else { return nil }
        return selected
    }

    private var actions: some View {
        HStack {
            Button(tr("添加…", "Add…"), systemImage: "plus") {
                if let url = pick(), let path = pathPrompt(session.prefix + url.lastPathComponent) {
                    workspace.applyEdit(.add(url, path))
                }
            }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button(tr("重命名…", "Rename…"), systemImage: "pencil") {
                if let file, let path = pathPrompt(file.path), stillSelected(file) {
                    workspace.applyEdit(.rename(file.id, path))
                }
            }.disabled(file == nil).keyboardShortcut("r", modifiers: [.command, .shift])
            Button(tr("替换…", "Replace…"), systemImage: "arrow.triangle.2.circlepath") {
                if let file, let url = pick(replacing: file.path), stillSelected(file) {
                    workspace.applyEdit(.replace(file.id, url))
                }
            }.disabled(file == nil).keyboardShortcut("r")
            Button(tr("删除", "Delete"), systemImage: "trash") {
                if let file { workspace.applyEdit(.remove(file.id)) }
            }.disabled(file == nil).keyboardShortcut(.delete, modifiers: .command)
            Spacer()
            Button(tr("还原所选", "Revert Selected"), systemImage: "arrow.uturn.backward") {
                if let selected { workspace.applyEdit(.undo(selected.id)) }
            }.disabled(selected?.changed != true)
        }.buttonStyle(ActionStyle()).disabled(workspace.job != nil)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.zip.password == nil
                 ? tr("保存将替换原 ZIP。文件名写为 UTF-8，时间、权限和扩展字段将重建。",
                      "Save replaces the original ZIP. Names use UTF-8. Timestamps, permissions and extra fields are rebuilt.")
                 : tr("保存将替换原 ZIP，沿用 AES-256 和当前密码。时间、权限和扩展字段将重建。",
                      "Save replaces the ZIP using AES-256 and the same password. Timestamps, permissions and extra fields are rebuilt."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(tr("取消", "Cancel")) { workspace.endEditing() }
                    .buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
                Spacer()
                Button(tr("另存为…", "Save As…")) {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.zip]
                    panel.directoryURL = draft.zip.url.deletingLastPathComponent()
                    panel.nameFieldStringValue = draft.zip.extractionName + tr(" 副本.zip", " copy.zip")
                    panel.message = tr("请选择新名称，已有文件将保留。", "Choose a new name. Existing files are protected.")
                    if panel.runModal() == .OK, let url = panel.url { workspace.saveEdits(as: url) }
                }.buttonStyle(ActionStyle()).keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!draft.dirty)
                Button(tr("保存", "Save")) { workspace.saveEdits() }
                    .buttonStyle(ActionStyle(prominent: true)).keyboardShortcut("s").disabled(!draft.dirty)
            }
        }
    }

    private func summary(_ item: ZIPDraft.Item) -> String {
        if item.removed { return tr("待删除", "Delete") }
        if item.original == nil { return tr("新增", "Added") }
        if item.input == nil { return tr("已重命名", "Renamed") }
        if !item.renamed { return tr("已替换", "Replaced") }
        return tr("重命名并替换", "Renamed and replaced")
    }

    private func stillSelected(_ item: ZIPDraft.Item) -> Bool {
        guard workspace.editor === session else { return false }
        guard file?.id == item.id else {
            workspace.issue = tr("所选项目已改变，请重新选择。", "The selection changed. Select the file again.")
            return false
        }
        return true
    }

    private func pick(replacing path: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        if let path {
            panel.message = tr("选择用于替换「\(path)」的文件。", "Choose a replacement for “\(path)”.")
        }
        panel.showsHiddenFiles = true
        panel.resolvesAliases = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func pathPrompt(_ path: String) -> String? {
        let alert = NSAlert()
        alert.messageText = tr("ZIP 内的相对路径", "Relative path in ZIP")
        alert.informativeText = tr("用 / 分隔目录和文件名。", "Use / between folders and the file name.")
        let field = NSTextField(string: path)
        field.frame.size = NSSize(width: 360, height: 24)
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: tr("确认", "Apply"))
        alert.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}
