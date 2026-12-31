import Foundation

public enum QuickLookLanguage: String, Equatable, Sendable {
    case english = "en"
    case chinese = "zh-Hans"

    public static func resolved(preferences: [String] = Locale.preferredLanguages) -> QuickLookLanguage {
        for identifier in preferences {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "zh": return .chinese
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    public var locale: Locale {
        Locale(identifier: rawValue)
    }

    public func tr(_ zh: String, _ en: String) -> String {
        self == .chinese ? zh : en
    }

    public func formatBytes(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(locale))
    }

    public func formatCount(_ count: Int, singular: String, plural: String, zhUnit: String) -> String {
        if self == .chinese {
            return "\(count) \(zhUnit)"
        }
        return "\(count) \(count == 1 ? singular : plural)"
    }
}
