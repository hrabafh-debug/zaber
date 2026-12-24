import CoreGraphics
import Foundation
import NaturalLanguage

/// What the app found out about a screenshot. Apart from manually edited tags, it can be recreated at any time.
public struct Insight: Codable, Hashable, Sendable {
    public struct Line: Codable, Hashable, Sendable {
        public var text: String
        /// Position in pixels of the original, origin at the top left.
        public var rect: CGRect

        public init(text: String, rect: CGRect) { self.text = text; self.rect = rect }
    }

    public var lines: [Line]
    public var tags: [String]
    /// The user edited the tags, a new analysis leaves them alone.
    public var tagsEdited: Bool
    public var summary: String?

    public init(lines: [Line] = [], tags: [String] = [], tagsEdited: Bool = false, summary: String? = nil) {
        self.lines = lines; self.tags = tags; self.tagsEdited = tagsEdited; self.summary = summary
    }

    public var text: String { lines.map(\.text).joined(separator: "\n") }

    /// Text visible in the finished image too: without lines that are blurred or cropped, even partially.
    public func visibleText(in document: EditDocument) -> String {
        lines.filter { isVisible($0, in: document) }.map(\.text).joined(separator: "\n")
    }

    private func isVisible(_ line: Line, in document: EditDocument) -> Bool {
        if let crop = document.crop {
            // A line's box tends to be slightly larger than the type.
            let slack = line.rect.height * 0.15
            guard crop.insetBy(dx: -slack, dy: -slack).contains(line.rect) else { return false }
        }
        return !document.annotations.contains { $0.kind == .blur && $0.rect.intersects(line.rect) }
    }

    /// Does the name contain a word that appears only in hidden parts of the image?
    public func isRevealed(by name: String, in document: EditDocument) -> Bool {
        func words(_ text: String) -> Set<String> {
            Set(text.folded.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 })
        }
        let hidden = lines.filter { !isVisible($0, in: document) }.map(\.text).joined(separator: "\n")
        return !words(name).isDisjoint(with: words(hidden).subtracting(words(visibleText(in: document))))
    }
}

/// Names and tags based on rules. They always work, even without a language model.
public enum Heuristics {
    /// The most prominent line: large type, rather near the top, mostly letters.
    public static func name(for lines: [Insight.Line], imageSize: CGSize) -> String? {
        let candidates = lines.compactMap { line -> (text: String, score: CGFloat)? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "•·|>-–—*#:;,…")))
            let letters = text.unicodeScalars.count { CharacterSet.letters.contains($0) }
            guard letters >= 3, letters * 2 >= text.count else { return nil }
            let position = imageSize.height > 0 ? line.rect.midY / imageSize.height : 0
            return (text, line.rect.height * (1.3 - 0.3 * position))
        }
        return candidates.max { $0.score < $1.score }.map { shortened($0.text) }
    }

    static func shortened(_ text: String, limit: Int = 60) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit)
        let cut = head.lastIndex(of: " ") ?? head.endIndex
        return head[..<cut] + "…"
    }

    private static let words: [(tag: String, words: Set<String>)] = [
        (L("Invoice"), ["faktura", "faktury", "fakturu", "invoice", "splatnost"]),
        (L("Order"), ["objednavka", "objednavky", "objednavek", "objednavku", "order", "orders"]),
        (L("Payment"), ["platba", "platby", "platbu", "zaplatit", "zaplaceno", "payment", "iban"]),
        (L("Error"), ["chyba", "chyby", "chybu", "selhalo", "selhal", "error", "errors", "exception", "failed", "fatal", "traceback"]),
        (L("Login"), ["prihlaseni", "prihlasit", "heslo", "login", "password"]),
        (L("Calendar"), ["kalendar", "kalendare", "schuzka", "schuzky", "calendar", "meeting"]),
    ]

    public static func tags(for lines: [Insight.Line]) -> [String] {
        let text = lines.map(\.text).joined(separator: "\n")
        let found = Set(text.folded.split { !$0.isLetter }.map(String.init))
        var tags = words.filter { !$0.words.isDisjoint(with: found) }.map(\.tag)
        if text.contains(/(?i)\bhttps?:\/\/|\bwww\.\w/) { tags.append("Web") }
        if text.contains(/[\w.+-]+@[\w-]+\.\w{2,}/) { tags.append(L("Email")) }
        let codeLines = lines.count { $0.text.contains(/[{};]\s*$|=>|\b(func|const|let|var|import|def|class|return|public|private)\s+\w+.*[=(:{;]/) }
        if codeLines >= 3 { tags.append(L("Code")) }
        return tags
    }
}

extension String {
    /// Form used for searching: lowercase without diacritics.
    public var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "cs_CZ")) }

    /// The dominant language, for example “cs”.
    public var dominantLanguage: String? { NLLanguageRecognizer.dominantLanguage(for: self)?.rawValue }
}

/// The text of every screenshot prepared for quick searching.
public struct SearchIndex: Sendable {
    private var entries: [UUID: String] = [:]

    public init() {}

    public mutating func update(_ item: ShotItem, _ insight: Insight?) {
        entries[item.id] = ([item.name] + (insight?.tags ?? []) + [insight?.text ?? ""]).joined(separator: "\n").folded
    }

    /// All words of the query have to be found.
    public func filter(_ items: [ShotItem], query: String) -> [ShotItem] {
        let words = query.folded.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            guard let entry = entries[item.id] else { return false }
            return words.allSatisfy { entry.contains($0) }
        }
    }
}
