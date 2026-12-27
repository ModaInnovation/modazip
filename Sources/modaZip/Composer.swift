import ModaAppCore
import ModaDesign
import SwiftUI

struct Composer: View {
    @State var plan: PackagePlan
    let save: (PackagePlan) -> Void
    @State private var search = ""
    @State private var scope: Bool?

    private func option(_ title: String, value: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: value).labelsHidden().accessibilityLabel(title)
        }
    }

    private var options: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(tr("开发者打包", "Developer options")).font(ModaTypography.sectionTitle)
                Picker(tr("预设", "Preset"), selection: Binding(get: { plan.preset }, set: { plan.apply($0) })) {
                    ForEach(Preset.allCases, id: \.self) { preset in Text(preset.title).tag(preset) }
                }.pickerStyle(.radioGroup).labelsHidden()
                option(tr("保留敏感文件", "Keep sensitive files"), value: $plan.keepSensitive)
                Text(tr("按文件名识别 .env、证书和私钥等。保留时优先于排除规则。",
                        "Matches names such as .env, certificates and keys. Keeping them overrides exclusions."))
                    .font(ModaTypography.caption).foregroundStyle(.secondary)
                Divider()
                Text(tr("排除", "Exclude")).font(ModaTypography.sectionTitle)
                ForEach(Filter.allCases, id: \.self) { filter in
                    option(filter.title, value: Binding(get: { plan.excluded.contains(filter) }, set: { exclude in
                        if exclude { plan.excluded.insert(filter) } else { plan.excluded.remove(filter) }
                    }))
                }
                Divider()
                Text(tr("手动选择优先。切换预设会清除手动选择。", "Manual choices take priority and reset when you switch presets."))
                    .font(ModaTypography.caption).foregroundStyle(.secondary)
                Button(tr("清除手动选择", "Reset manual choices")) { plan.choices.removeAll() }
                    .buttonStyle(ActionStyle()).disabled(plan.choices.isEmpty)
            }
            .toggleStyle(ModaSwitchStyle()).padding(16)
        }.frame(width: 240).background(.ultraThinMaterial)
    }

    private func reason(_ source: Source) -> String {
        if source.blocked { return tr("链接或特殊文件", "Link or special file") }
        if source.sensitive { return tr("敏感文件", "Sensitive file") }
        if plan.choices[source.path] != nil { return tr("手动选择", "Manual") }
        return Filter.allCases.first { source.filters.contains($0) && plan.excluded.contains($0) }?.title
            ?? tr("已包含", "Included")
    }

    var body: some View {
        let files = plan.included
        let secrets = files.filter(\.sensitive).count
        let visible = plan.sources.filter {
            (scope == nil || plan.includes($0) == scope) && (search.isEmpty || $0.path.localizedStandardContains(search))
        }
        HStack(spacing: 0) {
            options
            Divider()
            VStack(spacing: 0) {
                HStack {
                    Picker(tr("清单", "Manifest"), selection: $scope) {
                        Text(tr("全部", "All")).tag(Bool?.none)
                        Text(tr("包含", "Included")).tag(true as Bool?)
                        Text(tr("排除", "Excluded")).tag(false as Bool?)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    TextField(tr("搜索路径", "Search paths"), text: $search).frame(maxWidth: 200)
                }.padding(14)
                Table(visible) {
                    TableColumn(tr("相对路径", "Relative path")) { source in
                        Toggle(isOn: Binding(get: { plan.includes(source) }, set: { plan.choices[source.path] = $0 })) {
                            Text(source.path + (source.directory ? "/" : "")).lineLimit(1).truncationMode(.middle)
                        }
                        .toggleStyle(.checkbox).disabled(source.blocked).help(source.path)
                    }
                    TableColumn(tr("规则", "Rule")) { source in
                        Text(reason(source)).foregroundStyle(source.sensitive ? ModaTheme.warning : ModaTheme.quiet)
                    }.width(140)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 16) {
                        Picker(tr("格式", "Format"), selection: $plan.format) {
                            Text("ZIP").tag(OutputFormat.zip)
                            Text("7z").tag(OutputFormat.sevenZip)
                        }.pickerStyle(.segmented).frame(width: 150)
                        Toggle(tr("加密内容", "Encrypt contents"), isOn: $plan.encrypt)
                            .accessibilityLabel(tr("加密内容", "Encrypt contents"))
                        if plan.format == .sevenZip && plan.encrypt {
                            Toggle(tr("加密文件名", "Encrypt file names"), isOn: $plan.hideNames)
                                .accessibilityLabel(tr("加密文件名", "Encrypt file names"))
                        }
                        Spacer()
                    }.toggleStyle(ModaSwitchStyle())
                    Text(plan.protectionDescription).font(ModaTypography.caption).foregroundStyle(.secondary)
                }.padding(.horizontal, 14).padding(.top, 10)
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr("包含 \(files.count) 项，排除 \(plan.sources.count - files.count) 项",
                                "\(files.count) included · \(plan.sources.count - files.count) excluded"))
                        if secrets > 0 {
                            Label(tr("将包含 \(secrets) 个敏感文件", secrets == 1 ? "Includes 1 sensitive file" : "Includes \(secrets) sensitive files"),
                                  systemImage: "exclamationmark.triangle").foregroundStyle(ModaTheme.warning)
                        }
                    }
                    Spacer()
                    Button(plan.createTitle + "…", systemImage: plan.encrypt ? "lock.fill" : "doc.zipper") { save(plan) }
                        .buttonStyle(ActionStyle(prominent: true)).disabled(files.isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                }.padding(14)
            }
        }
    }
}
