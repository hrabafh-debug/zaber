import CoreGraphics
import Foundation
import NaturalLanguage

/// Co aplikace o snímku zjistila. Kromě ručně upravených štítků jde kdykoli vytvořit znovu.
public struct Insight: Codable, Hashable, Sendable {
    public struct Line: Codable, Hashable, Sendable {
        public var text: String
        /// Poloha v pixelech originálu, počátek vlevo nahoře.
        public var rect: CGRect

        public init(text: String, rect: CGRect) { self.text = text; self.rect = rect }
    }

    public var lines: [Line]
    public var tags: [String]
    /// Uživatel štítky upravil, nová analýza je nechá být.
    public var tagsEdited: Bool
    public var summary: String?

    public init(lines: [Line] = [], tags: [String] = [], tagsEdited: Bool = false, summary: String? = nil) {
        self.lines = lines; self.tags = tags; self.tagsEdited = tagsEdited; self.summary = summary
    }

    public var text: String { lines.map(\.text).joined(separator: "\n") }

    /// Text, který je vidět i v hotovém obrázku: bez rozostřených a oříznutých řádků, i částečně.
    public func visibleText(in document: EditDocument) -> String {
        lines.filter { isVisible($0, in: document) }.map(\.text).joined(separator: "\n")
    }

    private func isVisible(_ line: Line, in document: EditDocument) -> Bool {
        if let crop = document.crop {
            // Rámeček řádku bývá o kousek větší než písmo.
            let slack = line.rect.height * 0.15
            guard crop.insetBy(dx: -slack, dy: -slack).contains(line.rect) else { return false }
        }
        return !document.annotations.contains { $0.kind == .blur && $0.rect.intersects(line.rect) }
    }

    /// Obsahuje název slovo, které je v obrázku jen na skrytých místech?
    public func isRevealed(by name: String, in document: EditDocument) -> Bool {
        func words(_ text: String) -> Set<String> {
            Set(text.folded.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 3 })
        }
        let hidden = lines.filter { !isVisible($0, in: document) }.map(\.text).joined(separator: "\n")
        return !words(name).isDisjoint(with: words(hidden).subtracting(words(visibleText(in: document))))
    }
}

/// Názvy a štítky podle pravidel. Fungují vždy, i bez jazykového modelu.
public enum Heuristics {
    /// Nejvýraznější řádek: velké písmo, spíš nahoře, převážně z písmen.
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
        ("Faktura", ["faktura", "faktury", "fakturu", "invoice", "splatnost"]),
        ("Objednávka", ["objednavka", "objednavky", "objednavek", "objednavku", "order", "orders"]),
        ("Platba", ["platba", "platby", "platbu", "zaplatit", "zaplaceno", "payment", "iban"]),
        ("Chyba", ["chyba", "chyby", "chybu", "selhalo", "selhal", "error", "errors", "exception", "failed", "fatal", "traceback"]),
        ("Přihlášení", ["prihlaseni", "prihlasit", "heslo", "login", "password"]),
        ("Kalendář", ["kalendar", "kalendare", "schuzka", "schuzky", "calendar", "meeting"]),
    ]

    public static func tags(for lines: [Insight.Line]) -> [String] {
        let text = lines.map(\.text).joined(separator: "\n")
        let found = Set(text.folded.split { !$0.isLetter }.map(String.init))
        var tags = words.filter { !$0.words.isDisjoint(with: found) }.map(\.tag)
        if text.contains(/(?i)\bhttps?:\/\/|\bwww\.\w/) { tags.append("Web") }
        if text.contains(/[\w.+-]+@[\w-]+\.\w{2,}/) { tags.append("E-mail") }
        let codeLines = lines.count { $0.text.contains(/[{};]\s*$|=>|\b(func|const|let|var|import|def|class|return|public|private)\s+\w+.*[=(:{;]/) }
        if codeLines >= 3 { tags.append("Kód") }
        return tags
    }
}

extension String {
    /// Podoba pro hledání: malá písmena bez diakritiky.
    public var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "cs_CZ")) }

    /// Převládající jazyk, například „cs“.
    public var dominantLanguage: String? { NLLanguageRecognizer.dominantLanguage(for: self)?.rawValue }
}

/// Text každého snímku připravený k rychlému hledání.
public struct SearchIndex: Sendable {
    private var entries: [UUID: String] = [:]

    public init() {}

    public mutating func update(_ item: ShotItem, _ insight: Insight?) {
        entries[item.id] = ([item.name] + (insight?.tags ?? []) + [insight?.text ?? ""]).joined(separator: "\n").folded
    }

    /// Musí se najít všechna slova dotazu.
    public func filter(_ items: [ShotItem], query: String) -> [ShotItem] {
        let words = query.folded.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            guard let entry = entries[item.id] else { return false }
            return words.allSatisfy { entry.contains($0) }
        }
    }
}
