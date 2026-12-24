import CoreGraphics
import CryptoKit
import Foundation
import Network
import Testing
@testable import ZaberCore

/// Doesn't follow redirects by itself, so the exact response is visible.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    /// Trusts exactly the certificate with this fingerprint, like a person who compared it.
    private let fingerprint: String?
    init(trusting fingerprint: String? = nil) { self.fingerprint = fingerprint }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = challenge.protectionSpace.serverTrust, let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map({ String(format: "%02X", $0) }).joined(separator: ":") == fingerprint else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}

@Suite(.serialized) struct ShareTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "zaber-share-\(UUID().uuidString)")
    private func clean() { try? FileManager.default.removeItem(at: root) }

    private func share(_ store: ShareStore, content: Data = Data((0..<1000).map { UInt8($0 % 251) }), title: String = "Screenshot", kind: Share.Kind = .png, lifetime: TimeInterval = 3600, comments: Bool = true) async throws -> Share {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try content.write(to: file)
        return try await store.create(itemID: UUID(), title: title, kind: kind, file: file, lifetime: lifetime, allowsComments: comments)
    }

    private func running(_ store: ShareStore, _ body: (URL) async throws -> Void) async throws {
        // Another program may have the random port, hence several attempts.
        for attempt in 1...5 {
            let server = ShareServer(store: store, loopbackOnly: true), port: UInt16
            do { port = try await server.start(port: UInt16.random(in: 50_000...60_000)) } catch {
                if attempt == 5 { throw error }
                continue
            }
            defer { server.stop() }
            return try await body(URL(string: "http://127.0.0.1:\(port)")!)
        }
    }

    private func fetch(_ url: URL, method: String = "GET", headers: [String: String] = [:], body: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = method; request.httpBody = body.map { Data($0.utf8) }
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirect())
        return (data, response as! HTTPURLResponse)
    }

    @Test func revokedLinkStopsWorking() async throws {
        defer { clean() }
        let store = ShareStore(root: root), content = Data("content".utf8), share = try await share(store, content: content)
        try await running(store) { base in
            let url = base.appending(path: "s/\(share.token)")
            #expect(try await fetch(url).1.statusCode == 200)
            #expect(try await fetch(url.appending(path: "content")).0 == content)
            try await store.revoke(share.token)
            let gone = try await fetch(url), unknown = try await fetch(base.appending(path: "s/\(try ShareStore.makeToken())"))
            #expect(gone.1.statusCode == 404 && gone.0 == unknown.0, "a cancelled link can't be told apart from a nonexistent one")
            #expect(try await fetch(url.appending(path: "content")).1.statusCode == 404)
        }
        #expect(await ShareStore(root: root).active().isEmpty, "cancelling still applies after a relaunch")
    }

    @Test func encryptedShareUsesOnlyHTTPS() async throws {
        defer { clean() }
        let content = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), store = ShareStore(root: root)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try content.write(to: file)
        let secret = try await store.create(itemID: UUID(), title: "Secret", kind: .mp4, file: file, lifetime: 3600, allowsComments: true, isEncrypted: true), open = try await share(store)
        let identity = try ShareIdentity.load(from: root), server = ShareServer(store: store, identity: identity, loopbackOnly: true)
        let port = try await server.start(port: UInt16.random(in: 50_000...60_000)); defer { server.stop() }
        let trusting = NoRedirect(trusting: identity.fingerprint)
        func fetch(_ address: String, trusted: Bool = true, method: String = "GET", origin: String? = nil) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: URL(string: address)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
            request.httpMethod = method
            if method == "POST" { request.httpBody = Data("text=a".utf8); request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type"); request.setValue(origin, forHTTPHeaderField: "Origin") }
            // Its own session every time, a remembered connection would hide a refused certificate.
            let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
            let (data, response) = try await session.data(for: request, delegate: trusted ? trusting : NoRedirect())
            return (data, response as! HTTPURLResponse)
        }
        let base = "https://127.0.0.1:\(port)/s/"
        #expect(try await fetch(base + secret.token + "/content").0 == content)
        #expect(try await fetch(base + open.token).1.statusCode == 404)
        #expect(try await fetch(base + secret.token + "/comment", method: "POST", origin: "https://127.0.0.1:\(port)").1.statusCode == 303)
        #expect(try await fetch(base + secret.token + "/comment", method: "POST", origin: "http://127.0.0.1:\(port)").1.statusCode == 403)
        await #expect(throws: (any Error).self) { try await fetch(base + secret.token, trusted: false) }
        await #expect(throws: (any Error).self) { try await fetch("http://127.0.0.1:\(port)/s/\(secret.token)") }
    }

    @Test func identityIsKeptPrivateAndRenewed() throws {
        defer { clean() }
        let first = try ShareIdentity.load(from: root), url = root.appending(path: "identity.json")
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        let again = try ShareIdentity.load(from: root)
        #expect(first.fingerprint.count == 95 && again.fingerprint == first.fingerprint)
        let renewed = try ShareIdentity.load(from: root, now: Date() + ShareIdentity.lifetime - ShareIdentity.renewal + 60)
        #expect(renewed.fingerprint != first.fingerprint)
        try Data("damaged".utf8).write(to: url)
        #expect(try ShareIdentity.load(from: root).fingerprint != renewed.fingerprint)
    }

    @Test func sharesFromEarlierVersionsStayOpen() async throws {
        defer { clean() }
        let share = try await share(ShareStore(root: root)), url = root.appending(path: "\(share.token)/share.json")
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(json.removeValue(forKey: "encrypted") != nil)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let loaded = await ShareStore(root: root).active()
        #expect(loaded.map(\.token) == [share.token] && loaded.first?.isEncrypted == false)
    }

    @Test func linkExpires() async throws {
        defer { clean() }
        let store = ShareStore(root: root), share = try await share(store, lifetime: 0.6)
        try await running(store) { base in
            let url = base.appending(path: "s/\(share.token)")
            #expect(try await fetch(url).1.statusCode == 200)
            try await Task.sleep(for: .milliseconds(700))
            #expect(try await fetch(url).1.statusCode == 404)
        }
        await store.removeExpired()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func tokensAreLongAndUnique() throws {
        let tokens = try (0..<500).map { _ in try ShareStore.makeToken() }
        #expect(Set(tokens).count == 500)
        #expect(tokens.allSatisfy { $0.count == 32 && $0.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 } })
    }

    @Test func commentsAreEscapedAndLimited() async throws {
        defer { clean() }
        let store = ShareStore(root: root), share = try await share(store, title: "<script>alert(1)</script>")
        let form = ["Content-Type": "application/x-www-form-urlencoded"]
        try await running(store) { base in
            let url = base.appending(path: "s/\(share.token)"), post = url.appending(path: "comment")
            let attack = "%3Cimg+src%3Dx+onerror%3Dalert(1)%3E%22%27%26%E2%80%AEobr%C3%A1cen%C4%9B"
            let added = try await fetch(post, method: "POST", headers: form, body: "name=%3Cb%3EEva&text=\(attack)")
            #expect(added.1.statusCode == 303 && added.1.value(forHTTPHeaderField: "Location") == "/s/\(share.token)#comments")
            let page = String(decoding: try await fetch(url).0, as: UTF8.self)
            #expect(page.contains("&lt;b&gt;Eva") && page.contains("&lt;img src=x onerror=alert(1)&gt;&quot;&#39;&amp;obráceně"))
            #expect(!page.contains("<script") && !page.contains("<img src=x"))
            #expect(try await fetch(post, method: "POST", headers: form.merging(["Origin": "http://other.example"]) { $1 }, body: "text=a").1.statusCode == 403)
            #expect(try await fetch(post, method: "POST", headers: form.merging(["Origin": "null"]) { $1 }, body: "text=a").1.statusCode == 403)
            let own = "http://127.0.0.1:\(base.port!)"
            #expect(try await fetch(post, method: "POST", headers: form.merging(["Origin": own]) { $1 }, body: "text=vlastn%C3%AD").1.statusCode == 303)
            #expect(try await fetch(post, method: "POST", headers: ["Content-Type": "application/json"], body: "{}").1.statusCode == 400)
            #expect(try await fetch(post, method: "POST", headers: form, body: "text=" + String(repeating: "a", count: 17_000)).1.statusCode == 413)
            _ = try await fetch(post, method: "POST", headers: form, body: "text=" + String(repeating: "b", count: 3000))
            for _ in 0..<12 { _ = try await fetch(post, method: "POST", headers: form, body: "text=dal%C5%A1%C3%AD") }
            let comments = await store.active()[0].comments
            #expect(comments.count == 10 && comments[2].text.count == 1000 && comments[2].author == "Guest")
            #expect(try await fetch(post).1.statusCode == 405)
        }
        let closed = try await self.share(store, comments: false)
        #expect(try await store.comment(on: closed.token, author: "", text: "a") == .notAllowed)
    }

    @Test func rangesAndHeaders() async throws {
        defer { clean() }
        let content = Data((0..<700_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let store = ShareStore(root: root), share = try await share(store, content: content, kind: .mp4)
        try await running(store) { base in
            let url = base.appending(path: "s/\(share.token)/content")
            #expect(try await fetch(url).0 == content)
            let part = try await fetch(url, headers: ["Range": "bytes=100-299"])
            #expect(part.1.statusCode == 206 && part.0 == content[100..<300] && part.1.value(forHTTPHeaderField: "Content-Range") == "bytes 100-299/700000")
            #expect(try await fetch(url, headers: ["Range": "bytes=-5"]).0 == content.suffix(5))
            #expect(try await fetch(url, headers: ["Range": "bytes=700000-"]).1.statusCode == 416)
            let page = try await fetch(url.deletingLastPathComponent()).1
            #expect(page.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'none'") == true)
            #expect(page.value(forHTTPHeaderField: "Referrer-Policy") == "same-origin" && page.value(forHTTPHeaderField: "Cache-Control") == "no-store")
            for path in ["", "s", "s/", "s/../../etc/passwd", "s/\(share.token)/share.json", "s/\(share.token)/content/", "s/%2e%2e"] {
                #expect(try await fetch(URL(string: "\(base)/\(path)")!).1.statusCode == 404, "\(path)")
            }
        }
    }

    @Test func requestParserRejectsTricks() {
        func parse(_ text: String) -> Request.Parsed { Request.parse(Data(text.utf8)) }
        #expect(parse("GET / HTTP/1.1\r\nHost: a") == .partial)
        #expect(parse("DELETE / HTTP/1.1\r\n\r\n") == .invalid(405))
        #expect(parse("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n") == .invalid(400))
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab") == .invalid(400))
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n") == .invalid(400))
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n") == .invalid(400))
        #expect(parse("GET http://a/ HTTP/1.1\r\n\r\n") == .invalid(400))
        #expect(Request.parse(Data(repeating: 65, count: 20_000)) == .invalid(431))
        #expect(Request.range("bytes=0-18446744073709551615", size: 10) == 0..<10 && Request.range("bytes=5-4", size: 10) == nil && Request.range("bytes=0-1,3-4", size: 10) == nil)
        #expect(Request.form(Data("a=%ZZ".utf8)) == nil)
        // The longest comment the form allows, even if every character takes three bytes.
        let body = "name=&text=" + String(repeating: "%E6%BC%A2", count: ShareStore.maximumText)
        if case .complete = parse("POST /s/x/comment HTTP/1.1\r\nHost: a\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)") {} else { Issue.record("the long comment was rejected") }
    }

    @Test func onlyLocalAddressesAreServed() {
        for local in ["192.168.1.5", "10.0.0.1", "172.20.1.1", "127.0.0.1", "169.254.3.3", "::1", "fe80::1", "fd00::1", "::ffff:192.168.1.5"] { #expect(ShareServer.isLocal(NWEndpoint.Host(local)), "\(local)") }
        for remote in ["8.8.8.8", "172.32.0.1", "192.169.0.1", "2001:db8::1", "::ffff:8.8.8.8", "100.64.0.1"] { #expect(!ShareServer.isLocal(NWEndpoint.Host(remote)), "\(remote)") }
    }
}

/// Saving to another disk: ZABER_DISK=<folder on another disk>
@Test(.enabled(if: ProcessInfo.processInfo.environment["ZABER_DISK"] != nil)) func exportsToAnotherDisk() async throws {
    let url = URL(filePath: ProcessInfo.processInfo.environment["ZABER_DISK"]!).appending(path: "sample.gif")
    let ctx = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    // The second time it replaces the file.
    for _ in 0..<2 {
        try await MovieExport.write(project: MovieProject(duration: 0.4), source: .still(ctx.makeImage()!), format: .gif, maxSide: 200, to: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}
