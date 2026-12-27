import ModaAppCore
import ModaDesign
import SwiftUI

private struct Folder: Identifiable {
    let id: String
    let name: String
    let children: [Folder]?

    static func tree(_ members: [Member]) -> [Folder] {
        var paths = [String: Set<String>]()
        for member in members {
            var components = member.path.split(separator: "/")
            if !member.directory { components.removeLast() }
            var parent = ""
            for part in components {
                paths[parent, default: []].insert(String(part))
                parent += part + "/"
            }
        }
        func children(_ parent: String) -> [Folder] {
            (paths[parent] ?? []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
                let path = parent + name + "/"
                return Folder(id: path, name: name, children: paths[path] == nil ? nil : children(path))
            }
        }
        return children("")
    }
}

struct Browser: View {
    let zip: ZipFile
    let extract: (Set<String>) -> Void
    @State private var folder: String? = ""
    @State private var search = ""
    @State private var selection = Set<String>()
    @State private var order = [KeyPathComparator(\Member.path, comparator: .localizedStandard)]

    var body: some View {
        let visible = zip.members.filter {
            $0.path.hasPrefix(folder ?? "") && (search.isEmpty || $0.path.localizedStandardContains(search))
        }.sorted(using: order)
        HStack(spacing: 0) {
            List(selection: $folder) {
                Label(tr("所有文件", "All files"), systemImage: "archivebox").tag("")
                OutlineGroup(Folder.tree(zip.members), children: \.children) { node in
                    Label(node.name, systemImage: "folder").lineLimit(1).help(node.id).tag(node.id)
                }
            }
            .listStyle(.sidebar).frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Text(folder == "" ? tr("压缩包内容", "Archive contents") : folder ?? "")
                        .font(ModaTypography.sectionTitle).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    TextField(tr("搜索路径", "Search paths"), text: $search).frame(width: 210)
                }.padding(14)
                Table(visible, selection: $selection, sortOrder: $order) {
                    TableColumn(tr("相对路径", "Relative path"), value: \.path) { member in
                        Label(member.path, systemImage: member.directory ? "folder" : "doc")
                            .lineLimit(1).truncationMode(.middle).help(member.path)
                    }
                    TableColumn(tr("大小", "Size"), value: \.size) { member in
                        Text(member.directory ? "—" : member.size.formatted(.byteCount(style: .file).locale(ModaLocale.shared.locale)))
                    }.width(100)
                }
                .overlay {
                    if visible.isEmpty { Text(tr("没有匹配的文件", "No matching files")).foregroundStyle(.secondary) }
                }
                HStack {
                    Text(tr("共 \(visible.count) 项，已选 \(selection.count) 项",
                            "\(visible.count) shown · \(selection.count) selected")).foregroundStyle(.secondary)
                    Spacer()
                    Button(selection.isEmpty ? tr("解压所示项目…", "Extract shown…") : tr("解压所选项目…", "Extract selection…"),
                           systemImage: "arrow.down.to.line") {
                        extract(selection.isEmpty ? Set(visible.map(\.path)) : selection)
                    }.buttonStyle(ActionStyle(prominent: true)).disabled(visible.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }.padding(14)
            }
        }
        .onChange(of: folder) { selection.removeAll() }
        .onChange(of: search) { selection.removeAll() }
    }
}
