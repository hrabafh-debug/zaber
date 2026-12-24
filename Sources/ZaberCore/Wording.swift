import Foundation

/// Interface text in the language of the app. The English text is the key, Czech is in Support/cs.lproj.
public func L(_ text: String.LocalizationValue) -> String { String(localized: text, bundle: .main) }

public enum Wording {
    /// The app's language: Czech when macOS picks it, otherwise English.
    public static let isCzech = Bundle.main.preferredLocalizations.first == "cs"

    /// Dates and numbers in the language of the app, in English with the conventions of the user's region.
    public static let locale: Locale = {
        if isCzech { return Locale(identifier: "cs_CZ") }
        let current = Locale.current
        return current.language.languageCode == .english ? current : Locale(identifier: "en_\(current.region?.identifier ?? "US")")
    }()

    /// 1 screenshot, 2 screenshots; in Czech 1 snímek, 2 snímky, 5 snímků.
    public static func snapshots(_ count: Int, czech: Bool = isCzech) -> String {
        counted(count, czech ? ("snímek", "snímky", "snímků") : ("screenshot", "screenshots", "screenshots"))
    }

    /// In Czech in the accusative: 1 nahrávku, 2 nahrávky, 5 nahrávek.
    public static func recordings(_ count: Int, czech: Bool = isCzech) -> String {
        counted(count, czech ? ("nahrávku", "nahrávky", "nahrávek") : ("recording", "recordings", "recordings"))
    }

    private static func counted(_ count: Int, _ words: (one: String, few: String, many: String)) -> String {
        let word = switch count {
        case 1: words.one
        case 2...4: words.few
        default: words.many
        }
        return "\(count)\u{00A0}\(word)"
    }

    /// Length of a recording, for example 1:05.
    public static func time(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }
}
