import ModaAppCore
import ModaDesign
import ModaDiagnostics
import ModaUpdate
import SwiftUI

enum ProductLinks {
    static let repository = URL(string: "https://github.com/ModaInnovation/modazip")!
    static let diagnostics = FeedbackConfig(
        appName: "modaZip",
        issueURL: repository.appending(path: "issues/new"),
        supportEmail: FeedbackConfig.defaultSupportEmail
    )

    private static let site = URL(string: "https://modainnovation.com")!

    static var website: URL { site.appending(path: tr("modazip/zh", "modazip")) }

    static var feedback: URL {
        site.appending(path: tr("feedback/zh", "feedback"))
            .appending(queryItems: [URLQueryItem(name: "app", value: "modazip")])
    }
}

enum SettingsPage {
    case general, updates, feedback

    var title: String {
        switch self {
        case .general: tr("通用", "General")
        case .updates: tr("更新", "Updates")
        case .feedback: tr("反馈", "Feedback")
        }
    }
}

struct UpdateCommand: View {
    @Binding var page: SettingsPage
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(tr("检测更新…", "Check for Updates…")) {
            page = .updates
            openSettings()
            UpdateCenter.shared.check()
        }
    }
}

struct Preferences: View {
    @Binding var page: SettingsPage
    @ObservedObject private var updates = UpdateCenter.shared
    @State private var archiveDefaults = ArchiveDefaults()

    var body: some View {
        ModaSettingsContainer(productSuffix: "Zip", items: [
            .init(id: .general, title: SettingsPage.general.title, symbol: "gearshape"),
            .init(id: .updates, title: SettingsPage.updates.title, symbol: "arrow.triangle.2.circlepath",
                  group: .system, hasBadge: updates.hasPendingUpdate),
            .init(id: .feedback, title: SettingsPage.feedback.title, symbol: "bubble.left", group: .system),
        ], selection: $page, pageTitle: page.title) {
            switch page {
            case .general:
                ModaSettingsSection(tr("外观与语言", "Appearance & Language")) {
                    ModaAppearanceRow()
                    ModaSettingsDivider()
                    ModaLanguageRow()
                }
                ArchiveDefaultsSection(defaults: archiveDefaults)
            case .updates:
                ModaUpdateView(
                    productSuffix: "Zip",
                    repositoryURL: ProductLinks.repository,
                    releasesURL: ProductLinks.repository.appending(path: "releases"),
                    downloadsURL: ProductLinks.website
                )
            case .feedback:
                ModaDiagnosticsSection(config: ProductLinks.diagnostics)
                ModaSettingsSection(tr("官网", "Website")) {
                    ModaSettingRow(tr("在线反馈", "Web Feedback"), "globe") {
                        Link(tr("打开反馈页", "Open Feedback Page"), destination: ProductLinks.feedback)
                    }
                }
            }
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 860, minHeight: 480, idealHeight: 580)
    }
}
