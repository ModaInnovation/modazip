import ModaAppCore
import ModaDesign
import ModaDiagnostics
import ModaUpdate
import SwiftUI

enum ProductLinks {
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
        case .feedback: tr("诊断与反馈", "Diagnostics & Feedback")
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

    var body: some View {
        ModaSettingsContainer(productSuffix: "Zip", items: [
            .init(id: .general, title: SettingsPage.general.title, symbol: "gearshape"),
            .init(id: .updates, title: SettingsPage.updates.title, symbol: "arrow.triangle.2.circlepath",
                  group: .system, hasBadge: updates.hasPendingUpdate),
            .init(id: .feedback, title: tr("反馈", "Feedback"), symbol: "bubble.left", group: .system),
        ], selection: $page, pageTitle: page.title) {
            switch page {
            case .general:
                ModaSettingsSection(tr("外观与语言", "Appearance & Language")) {
                    ModaAppearanceRow()
                    ModaSettingsDivider()
                    ModaLanguageRow()
                }
            case .updates:
                ModaUpdateView(productSuffix: "Zip", downloadsURL: ProductLinks.website)
            case .feedback:
                FeedbackSection()
            }
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 860, minHeight: 480, idealHeight: 580)
    }
}

// ModaDiagnosticsSection 固定显示 GitHub Issue 入口。私有仓库改用官网，诊断仍由 ModaKit 脱敏和导出。
private struct FeedbackSection: View {
    @State private var exporting = false
    @State private var banner: (tone: ModaBannerTone, message: String)?

    var body: some View {
        ModaSettingsSection(tr("联系开发者", "Contact Support")) {
            ModaSettingRow(tr("反馈问题或提出建议", "Report a problem or suggest a change"), "bubble.left") {
                Link(tr("打开反馈页", "Send Feedback"), destination: ProductLinks.feedback)
            }
            ModaSettingsDivider(hasIcon: true)
            ModaSettingRow(tr("发送邮件", "Email Support"), "envelope") {
                Link(FeedbackConfig.defaultSupportEmail, destination: URL(string: "mailto:\(FeedbackConfig.defaultSupportEmail)")!)
            }
        }
        ModaSettingsSection(tr("诊断信息", "Diagnostics")) {
            ModaSettingRow(tr("环境信息", "System Information"), "info.circle") {
                Button(tr("复制", "Copy")) {
                    IssueReportBuilder.copyMarkdown(DiagnosticEnvironment.current().markdownSummary())
                    banner = (.success, tr("已复制环境信息", "System information copied"))
                }
            }
            ModaSettingsDivider(hasIcon: true)
            ModaSettingRow(tr("诊断包", "Diagnostic Bundle"), "doc.zipper",
                           detail: tr("导出到本机，检查后可随邮件发送。", "Review the exported files before attaching them to your email.")) {
                Button(tr("导出…", "Export…"), action: exportBundle)
                    .disabled(exporting)
            }
        }
        .buttonStyle(ActionStyle())
        if let banner {
            ModaInlineBanner(tone: banner.tone, message: banner.message, onDismiss: { self.banner = nil })
        }
    }

    private func exportBundle() {
        exporting = true
        banner = nil
        Task {
            defer { exporting = false }
            switch await DiagnosticBundleExporter.presentSavePanelAsync(appName: "modaZip") {
            case .success(.some):
                banner = (.success, tr("已导出诊断包", "Diagnostic bundle exported"))
            case .success(nil):
                break
            case .failure(let error):
                let message = (error as? DiagnosticExportError)?.localizedDescription(in: .shared)
                banner = (.error, message ?? error.localizedDescription)
            }
        }
    }
}
