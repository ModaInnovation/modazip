import AppKit
import ModaZipCore
import Quartz
import SwiftUI
import Synchronization

open class PreviewViewController: NSViewController {
    public let model: QuickLookPreviewModel
    private let activeTask = Mutex<Task<Void, Never>?>(nil)

    public override init(nibName nibNameOrNil: NSNib.Name?, bundle nibBundleOrNil: Bundle?) {
        self.model = QuickLookPreviewModel(language: .resolved())
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    public convenience init(languageOverride: QuickLookLanguage?) {
        self.init(nibName: nil, bundle: nil)
        if let languageOverride {
            self.model.language = languageOverride
        }
    }

    public required init?(coder: NSCoder) {
        self.model = QuickLookPreviewModel(language: .resolved())
        super.init(coder: coder)
    }

    deinit {
        activeTask.withLock { task in
            task?.cancel()
            task = nil
        }
    }

    open override func loadView() {
        let hostingView = NSHostingView(rootView: QuickLookPreviewView(model: model))
        hostingView.frame = NSRect(x: 0, y: 0, width: 680, height: 500)
        self.view = hostingView
        self.preferredContentSize = NSSize(width: 680, height: 500)
    }

    public func preparePreview(of url: URL, limits: ArchivePreviewLimits = .quickLook, completionHandler handler: @escaping (Error?) -> Void) {
        let previous = activeTask.withLock { slot -> Task<Void, Never>? in
            let existing = slot
            slot = nil
            return existing
        }
        previous?.cancel()

        nonisolated(unsafe) let completion = handler
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let report = ArchivePreviewInspector.inspect(url, limits: limits)
            if Task.isCancelled {
                await MainActor.run { completion(nil) }
                return
            }
            await MainActor.run {
                self?.model.report = report
                completion(nil)
            }
        }
        activeTask.withLock { $0 = task }
    }
}

extension PreviewViewController: @preconcurrency QLPreviewingController {
    public func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        preparePreview(of: url, limits: .quickLook, completionHandler: handler)
    }
}
