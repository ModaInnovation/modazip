import AppKit
import ModaAppCore

extension ZIPPassword {
    @MainActor
    static func request(for url: URL, creating: Bool, retry: Bool = false) throws -> ZIPPassword {
        let alert = NSAlert()
        alert.messageText = creating ? tr("设置 ZIP 密码", "Set ZIP password") : tr("解锁 ZIP", "Unlock ZIP")
        let message = creating
            ? tr("文件内容将使用 AES-256 加密，文件名仍然可见。请妥善保管密码。",
                 "AES-256 protects file contents. File names remain visible. Keep your password safe.")
            : tr("密码仅用于当前打开的压缩包。", "The password is used only while this archive is open.")
        alert.addButton(withTitle: creating ? tr("创建 ZIP", "Create ZIP") : tr("解锁", "Unlock"))
        alert.addButton(withTitle: tr("取消", "Cancel")).keyEquivalent = "\u{1b}"

        func field(_ label: String) -> NSSecureTextField {
            let input = NSSecureTextField()
            input.placeholderString = label
            input.setAccessibilityLabel(label)
            input.allowsEditingTextAttributes = false
            input.isAutomaticTextCompletionEnabled = false
            return input
        }
        let first = field(tr("密码", "Password"))
        let second = field(tr("确认密码", "Confirm password"))
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: creating ? 60 : 26))
        first.frame = NSRect(x: 0, y: creating ? 34 : 0, width: 300, height: 26)
        fields.addSubview(first)
        if creating {
            second.frame = NSRect(x: 0, y: 0, width: 300, height: 26)
            fields.addSubview(second)
        }
        alert.accessoryView = fields
        alert.window.initialFirstResponder = first
        first.nextKeyView = creating ? second : alert.buttons[0]
        second.nextKeyView = alert.buttons[0]
        defer {
            first.stringValue = ""
            second.stringValue = ""
        }

        var error = retry ? ZipError.wrongPassword.errorDescription : nil
        while true {
            alert.informativeText = [url.lastPathComponent, error ?? message].joined(separator: "\n")
            guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
            if creating && !first.stringValue.utf8.elementsEqual(second.stringValue.utf8) {
                error = tr("两次输入的密码不一致，请重新输入。", "Passwords do not match. Try again.")
            } else if let password = try? ZIPPassword(first.stringValue) {
                return password
            } else {
                error = ZipError.passwordFormat.errorDescription
            }
            first.stringValue = ""
            second.stringValue = ""
            alert.window.makeFirstResponder(first)
        }
    }
}
