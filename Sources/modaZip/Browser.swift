import ModaAppCore
import ModaDesign
import SwiftUI

private struct Folder: Identifiable {
    let id: String
    let name: String
    let children: [Folder]?
}

struct BrowserIndex: Sendable {
    let zip: ArchiveFile
    let rows: [Member]
    fileprivate let folders: [Folder]

    // ZIP 可以只记录叶子文件。为列表和目录树补出可选、可拖出的父目录，校验仍用原始清单。
    init(_ zip: ArchiveFile) {
        self.zip = zip
        var entries = zip.members
        var directories = Set(entries.lazy.filter(\.directory).map(\.path))
        var paths = [String: Set<String>]()
        for member in zip.members {
            var components = member.components
            if !member.directory { components.removeLast() }
            var parent = ""
            for part in components {
                paths[parent, default: []].insert(part)
                if directories.insert(parent + part).inserted {
                    entries.append(Member(path: parent + part, directory: true, size: 0, crc: 0))
                }
                parent += part + "/"
            }
        }
        func children(_ parent: String) -> [Folder] {
            (paths[parent] ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
                let path = parent + name + "/"
                return Folder(id: path, name: name, children: paths[path] == nil ? nil : children(path))
            }
        }
        folders = children("")
        rows = entries.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

struct Browser: View {
    let index: BrowserIndex
    let workspace: Workspace
    @State private var folder: String? = ""
    @State private var search = ""
    @State private var selection = Set<String>()

    var body: some View {
        let prefix = folder ?? ""
        let visible = prefix.isEmpty && search.isEmpty ? index.rows : index.rows.filter {
            $0.path.utf8.starts(with: prefix.utf8) && (search.isEmpty || $0.path.localizedStandardContains(search))
        }
        HStack(spacing: 0) {
            List(selection: $folder) {
                Label(tr("所有文件", "All files"), systemImage: "archivebox").tag("")
                OutlineGroup(index.folders, children: \.children) { node in
                    Label(node.name, systemImage: "folder").lineLimit(1).help(node.id).tag(node.id)
                }
            }
            .listStyle(.sidebar).frame(width: 200)
            .scrollContentBackground(.hidden)
            .background { ModaVisualEffectView(material: .sidebar).overlay(ModaTheme.sidebarTint) }
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(folder == "" ? tr("压缩包内容", "Archive contents") : folder ?? "")
                        .font(ModaTypography.sectionTitle).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let encoding = index.zip.nameEncoding {
                        Text(tr("文件名编码", "Name encoding")).accessibilityHidden(true)
                        ModaMenuPicker(tr("文件名编码", "Name encoding"),
                                       selection: Binding(get: { encoding }, set: workspace.changeEncoding),
                                       options: ZIPNameEncoding.allCases) { $0.title }
                        .help(tr("仅更改此 ZIP 中没有 Unicode 标记的文件名。",
                                 "Applies only to names without Unicode metadata in this ZIP."))
                    }
                    ModaSearchField(text: $search, placeholder: tr("搜索路径", "Search paths"))
                        .frame(minWidth: 125, maxWidth: 210)
                }.padding(14)
                MemberList(zip: index.zip, workspace: workspace, members: visible, selection: $selection)
                    .overlay {
                        if visible.isEmpty { Text(tr("没有匹配的文件", "No matching files")).foregroundStyle(.secondary) }
                    }
                HStack {
                    Text(tr("共 \(visible.count) 项，已选 \(selection.count) 项",
                            "\(visible.count) shown · \(selection.count) selected")).foregroundStyle(.secondary)
                    Spacer()
                    if index.zip.zipOrigin != nil {
                        Button(tr("编辑 ZIP…", "Edit ZIP…"), systemImage: "square.and.pencil") {
                            workspace.edit(index.zip, selected: selection.count == 1 ? selection.first : nil, folder: prefix)
                        }
                        .buttonStyle(ActionStyle()).keyboardShortcut("e", modifiers: [.command, .shift])
                    }
                    if !selection.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(tr("空格预览文件 · 拖到访达导出", "Space to preview files · Drag to Finder"))
                            Text(tr("拖到访达导出", "Drag to Finder"))
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button(selection.isEmpty ? tr("解压所示项目…", "Extract shown…") : tr("解压所选项目…", "Extract selection…"),
                           systemImage: "arrow.down.to.line") {
                        workspace.extract(index.zip, paths: selection.isEmpty ? Set(visible.map(\.path)) : selection)
                    }.buttonStyle(ActionStyle(prominent: true)).disabled(visible.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }.padding(14)
            }
        }
        .onChange(of: folder) { selection.removeAll() }
        .onChange(of: search) { selection.removeAll() }
    }
}
