import ModaAppCore
import QuickLookUI
import SwiftUI

struct MemberList: NSViewRepresentable {
    let zip: ArchiveFile
    let workspace: Workspace
    let members: [Member]
    @Binding var selection: Set<String>

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let table = MemberTable(zip: zip, workspace: workspace)
        scroll.documentView = table
        workspace.closePreview = { [weak table] in table?.closePreview() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? MemberTable else { return }
        table.isEnabled = context.environment.isEnabled
        table.update(members, selection: $selection, locale: ModaLocale.shared.locale)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: ()) {
        (scroll.documentView as? MemberTable)?.closePreview()
    }
}

private final class MemberTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    let zip: ArchiveFile
    let workspace: Workspace
    private var input = [Member]()
    private var rows = [Member]()
    private var locale = Locale.current
    private var selection: Binding<Set<String>>?
    private var updating = false
    private var drag: FileDrag?
    private var loading: Task<Void, Never>?
    private var preview: (stage: Staging, url: URL)?

    init(zip: ArchiveFile, workspace: Workspace) {
        self.zip = zip
        self.workspace = workspace
        super.init(frame: .zero)
        allowsMultipleSelection = true
        allowsColumnReordering = false
        usesAlternatingRowBackgroundColors = true
        rowHeight = 26
        style = .inset
        let path = NSTableColumn(identifier: .init("path"))
        let byPath = NSSortDescriptor(key: "path", ascending: true)
        path.sortDescriptorPrototype = byPath
        path.resizingMask = .autoresizingMask
        addTableColumn(path)
        let size = NSTableColumn(identifier: .init("size"))
        size.sortDescriptorPrototype = NSSortDescriptor(key: "size", ascending: true)
        size.width = 104
        size.resizingMask = []
        addTableColumn(size)
        sortDescriptors = [byPath]
        setDraggingSourceOperationMask(.copy, forLocal: false)
        setDraggingSourceOperationMask([], forLocal: true)
        delegate = self
        dataSource = self
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        if let newWindow {
            center.addObserver(self, selector: #selector(browserWillClose(_:)),
                               name: NSWindow.willCloseNotification, object: newWindow)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func browserWillClose(_ notification: Notification) {
        workspace.stopBrowserWork()
    }

    func update(_ members: [Member], selection: Binding<Set<String>>, locale: Locale) {
        self.selection = selection
        tableColumns[0].title = tr("相对路径", "Relative path")
        tableColumns[1].title = tr("大小", "Size")
        if input != members || self.locale != locale {
            input = members
            self.locale = locale
            sortRows()
        } else if selection.wrappedValue.isEmpty && selectedRow != -1 {
            deselectAll(nil)
        }
    }

    private func sortRows() {
        updating = true
        defer { updating = false }
        let order: SortOrder = sortDescriptors.first?.ascending == false ? .reverse : .forward
        if sortDescriptors.first?.key == "size" {
            rows = input.sorted(using: KeyPathComparator(\Member.size, order: order))
        } else {
            rows = order == .forward ? input : Array(input.reversed())
        }
        reloadData()
        let selected = selection?.wrappedValue ?? []
        let indexes = rows.indices.filter { selected.contains(rows[$0].path) }
        selectRowIndexes(IndexSet(indexes), byExtendingSelection: false)
        if indexes.isEmpty { closePreview() }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        sortRows()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column else { return nil }
        let member = rows[row]
        let cell = makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView
            ?? makeCell(column.identifier)
        if let icon = cell.imageView {
            let kind = member.directory ? tr("文件夹", "Folder") : tr("文件", "File")
            icon.image = NSImage(systemSymbolName: member.directory ? "folder" : "doc", accessibilityDescription: kind)
            cell.textField?.stringValue = member.path
            cell.toolTip = member.path
        } else {
            cell.textField?.stringValue = member.directory ? "—" : member.size.formatted(.byteCount(style: .file).locale(locale))
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        var leading = cell.leadingAnchor
        if id == tableColumns[0].identifier {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leading),
                icon.widthAnchor.constraint(equalToConstant: 18),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            leading = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leading, constant: 4),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        let paths = Set(selectedRowIndexes.map { rows[$0].path })
        if selection?.wrappedValue != paths { selection?.wrappedValue = paths }
        if preview != nil || loading != nil { showSelection() }
    }

    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        guard isEnabled, !workspace.exporting, !rowIndexes.isEmpty else { return false }
        workspace.drag?.cancel()
        drag = FileDrag(zip: zip, workspace: workspace, rows: rows, indexes: rowIndexes)
        workspace.drag = drag
        return true
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        drag?.provider(for: row)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation.isEmpty { drag?.cancel() }
        drag = nil
    }

    override func keyDown(with event: NSEvent) {
        if !handlePreviewKey(event) { super.keyDown(with: event) }
    }

    private func handlePreviewKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else { return false }
        if event.keyCode == 49 {
            if !event.isARepeat {
                if preview != nil || loading != nil { closePreview() } else { showSelection() }
            }
            return true
        }
        if event.keyCode == 53, preview != nil || loading != nil {
            closePreview()
            return true
        }
        return false
    }

    private func showSelection() {
        loading?.cancel()
        guard isEnabled, selectedRow >= 0, !rows[selectedRow].directory else {
            closePreview()
            return
        }
        let path = rows[selectedRow].path
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("preview")
        loading = workspace.track { [weak self, zip, workspace] in
            do {
                let stage = try await workspace.worker.perform { try zip.prepare([path], beside: destination) }
                try Task.checkCancellation()
                guard let self, self.window?.firstResponder === self, let panel = QLPreviewPanel.shared() else {
                    self?.closePreview()
                    return
                }
                self.loading = nil
                self.preview = (stage, stage.root.appendingPathComponent(path))
                panel.updateController()
                if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
            } catch {
                guard !Task.isCancelled else { return }
                self?.closePreview()
                workspace.report(error)
            }
        }
    }

    func closePreview() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        clearPreview()
    }

    private func clearPreview() {
        loading?.cancel()
        loading = nil
        preview = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { preview != nil }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = self
            panel.delegate = self
        }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
            clearPreview()
        }
    }
}

extension MemberTable: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        preview == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        preview?.url as NSURL?
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown && [125, 126].contains(event.keyCode) {
            keyDown(with: event)
            return true
        }
        return handlePreviewKey(event)
    }

    func windowWillClose(_ notification: Notification) {
        clearPreview()
    }
}
