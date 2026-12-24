import CryptoKit
import Foundation
import Security

/// The key and self-signed certificate for encrypted sharing. They are created on this Mac and never leave it, except for the public certificate.
/// No authority vouches for it, so the recipient can only verify it by its fingerprint.
public struct ShareIdentity: @unchecked Sendable {
    let identity: SecIdentity
    /// SHA-256 of the certificate the way browsers show it: AB:CD:…
    public let fingerprint: String

    private struct Stored: Codable { let key: Data, certificate: Data, expiresAt: Date }
    static let lifetime: TimeInterval = 397 * 86_400, renewal: TimeInterval = 30 * 86_400

    /// Loads the saved identity so that the fingerprint and the exception in the browser stay valid; creates a new one when it is missing, damaged or about to expire.
    public static func load(from root: URL, now: Date = Date()) throws -> ShareIdentity {
        let url = root.appending(path: "identity.json")
        if let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(Stored.self, from: data),
           stored.expiresAt > now + renewal, let identity = try? ShareIdentity(stored) { return identity }
        let key = P256.Signing.PrivateKey(), expiresAt = now + lifetime
        // An hour back, for devices whose clock is slightly behind.
        let stored = Stored(key: key.x963Representation, certificate: try certificate(key, from: now - 3600, to: expiresAt), expiresAt: expiresAt)
        let identity = try ShareIdentity(stored)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        // Readable only by the owner from the very first moment.
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: try JSONEncoder().encode(stored))
        try file.close()
        return identity
    }

    private init(_ stored: Stored) throws {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        guard let key = SecKeyCreateWithData(stored.key as CFData, attributes, nil), let certificate = SecCertificateCreateWithData(nil, stored.certificate as CFData),
              let identity = SecIdentityCreate(nil, certificate, key) else { throw CocoaError(.coderInvalidValue) }
        self.identity = identity
        fingerprint = SHA256.hash(data: stored.certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    // MARK: Certificate

    /// X.509 v3 with an ECDSA P-256 key. It names only the app, not the computer or its owner.
    private static func certificate(_ key: P256.Signing.PrivateKey, from: Date, to: Date) throws -> Data {
        let algorithm = der(0x30, oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]))
        let name = der(0x30, der(0x31, der(0x30, oid([0x55, 0x04, 0x03]) + der(0x0C, Data("Zaber".utf8)))))
        // Positive and without a leading zero.
        var serial = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial) == errSecSuccess else { throw CocoaError(.featureUnsupported) }
        serial[0] = serial[0] & 0x7F | 0x40
        func ext(_ id: UInt8, critical: Bool, _ value: Data) -> Data {
            der(0x30, oid([0x55, 0x1D, id]) + (critical ? der(0x01, Data([0xFF])) : Data()) + der(0x04, value))
        }
        let extensions = ext(0x13, critical: true, der(0x30, Data()))                                                   // not an authority
            + ext(0x0F, critical: true, der(0x03, Data([0x07, 0x80])))                                                  // digital signature
            + ext(0x25, critical: false, der(0x30, oid([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01])))              // web server
            + ext(0x11, critical: false, der(0x30, der(0x82, Data("zaber.local".utf8))))
        let content = der(0x30, der(0xA0, der(0x02, Data([2]))) + der(0x02, Data(serial)) + algorithm + name + der(0x30, time(from) + time(to))
            + name + key.publicKey.derRepresentation + der(0xA3, der(0x30, extensions)))
        return der(0x30, content + algorithm + der(0x03, Data([0]) + (try key.signature(for: content)).derRepresentation))
    }

    private static func oid(_ bytes: [UInt8]) -> Data { der(0x06, Data(bytes)) }

    private static func time(_ date: Date) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC"); formatter.dateFormat = "yyMMddHHmmss'Z'"
        return der(0x17, Data(formatter.string(from: date).utf8))
    }

    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        let length: [UInt8] = switch content.count {
        case ..<0x80: [UInt8(content.count)]
        case ..<0x100: [0x81, UInt8(content.count)]
        default: [0x82, UInt8(content.count >> 8), UInt8(content.count & 0xFF)]
        }
        return Data([tag] + length) + content
    }
}
