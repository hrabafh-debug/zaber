import CryptoKit
import Foundation
import Security

public struct ShareComment: Codable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let author: String
    public let text: String
    public let createdAt: Date
}

public struct Share: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case png, mp4 }

    /// The random part of the link, 192 bits.
    public let token: String
    public let itemID: UUID
    public let title: String
    public let kind: Kind
    public let createdAt: Date
    public let expiresAt: Date
    public let allowsComments: Bool
    /// Missing in shares from versions that couldn't encrypt.
    private let encrypted: Bool?
    public var comments: [ShareComment] = []
    public var isEncrypted: Bool { encrypted ?? false }
    public var id: String { token }

    init(token: String, itemID: UUID, title: String, kind: Kind, createdAt: Date, expiresAt: Date, allowsComments: Bool, isEncrypted: Bool) {
        self.token = token; self.itemID = itemID; self.title = title; self.kind = kind; self.createdAt = createdAt; self.expiresAt = expiresAt
        self.allowsComments = allowsComments; encrypted = isEncrypted
    }

    public func isActive(at date: Date = Date()) -> Bool { date < expiresAt }
}

/// Shared files on disk. Each share has its own folder with a copy of the content; neither the original nor the library is ever sent.
public actor ShareStore {
    public nonisolated let root: URL
    private var shares: [String: Share] = [:]
    private var recentComments: [String: [Date]] = [:]
    private var isLoaded = false

    public static let maximumComments = 200, maximumAuthor = 60, maximumText = 1000
    static let commentsPerMinute = 10

    public init(root: URL) { self.root = root }

    private func folder(_ token: String) -> URL { root.appending(path: token, directoryHint: .isDirectory) }
    private func metadata(_ token: String) -> URL { folder(token).appending(path: "share.json") }

    private static let encoder: JSONEncoder = { let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys]; return encoder }()
    private static let decoder: JSONDecoder = { let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder }()

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: folder.appending(path: "share.json")), let share = try? Self.decoder.decode(Share.self, from: data),
                  share.token == folder.lastPathComponent else { continue }
            shares[share.token] = share
        }
    }

    /// Valid shares, newest first.
    public func active(at date: Date = Date()) -> [Share] {
        load()
        return shares.values.filter { $0.isActive(at: date) }.sorted { $0.createdAt > $1.createdAt }
    }

    static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw CocoaError(.featureUnsupported) }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    /// Moves the prepared file into the share.
    public func create(itemID: UUID, title: String, kind: Share.Kind, file: URL, lifetime: TimeInterval, allowsComments: Bool, isEncrypted: Bool = false, now: Date = Date()) throws -> Share {
        load()
        let share = Share(token: try Self.makeToken(), itemID: itemID, title: String(title.prefix(200)), kind: kind, createdAt: now, expiresAt: now + lifetime, allowsComments: allowsComments, isEncrypted: isEncrypted)
        try FileManager.default.createDirectory(at: folder(share.token), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            try FileManager.default.moveItem(at: file, to: content(share))
            try Self.encoder.encode(share).write(to: metadata(share.token), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder(share.token))
            throw error
        }
        shares[share.token] = share
        return share
    }

    /// File names on disk stay as they were, so that links created by earlier versions keep working.
    private func content(_ share: Share) -> URL { folder(share.token).appending(path: "obsah.\(share.kind.rawValue)") }

    /// The only way for the server to get to the content. An unknown, revoked and expired link all end the same.
    func lookup(_ token: String, now: Date = Date()) -> (share: Share, file: URL)? {
        load()
        guard let share = shares[token], share.isActive(at: now) else { return nil }
        return (share, content(share))
    }

    /// The link stops working right away, the file goes to the Trash.
    public func revoke(_ token: String) throws {
        load()
        guard shares.removeValue(forKey: token) != nil else { return }
        // Without its description the share won't be restored, even if moving it to the Trash failed.
        try FileManager.default.moveItem(at: metadata(token), to: folder(token).appending(path: "zruseno.json"))
        try FileManager.default.trashItem(at: folder(token), resultingItemURL: nil)
    }

    /// Cleans up expired shares.
    public func removeExpired(now: Date = Date()) {
        load()
        for share in shares.values where !share.isActive(at: now) { try? revoke(share.token) }
    }

    enum CommentResult: Equatable { case added, notAllowed, invalid, tooMany }

    func comment(on token: String, author: String, text: String, now: Date = Date()) throws -> CommentResult {
        guard var share = lookup(token, now: now)?.share, share.allowsComments else { return .notAllowed }
        let author = Self.clean(author, limit: Self.maximumAuthor, multiline: false), text = Self.clean(text, limit: Self.maximumText, multiline: true)
        guard !text.isEmpty else { return .invalid }
        let recent = recentComments[token, default: []].filter { now.timeIntervalSince($0) < 60 }
        guard share.comments.count < Self.maximumComments, recent.count < Self.commentsPerMinute else { return .tooMany }
        share.comments.append(ShareComment(id: UUID(), author: author.isEmpty ? L("Guest") : author, text: text, createdAt: now))
        try Self.encoder.encode(share).write(to: metadata(token), options: .atomic)
        shares[token] = share
        recentComments[token] = recent + [now]
        return .added
    }

    /// Without control and directional characters that could disguise text as something else.
    static func clean(_ text: String, limit: Int, multiline: Bool) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let scalars = normalized.unicodeScalars.filter { scalar in
            if scalar == "\n" { return multiline }
            return ![.control, .format, .privateUse, .surrogate, .unassigned, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
        }
        return String(String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }
}
