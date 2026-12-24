import AppKit
import Testing
@testable import Zaber
@testable import ZaberCore

@Suite(.serialized) struct WebTests {
    /// Color at a position in page points.
    private func color(_ shot: WebShot, _ x: Int, _ y: Int) -> [Int] {
        var data = [UInt8](repeating: 0, count: 4)
        let part = shot.image.cropping(to: CGRect(x: x * 2, y: y * 2, width: 1, height: 1))!
        CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            .draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return data.prefix(3).map(Int.init)
    }

    private func near(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) < 12 } }

    private func capture(_ html: String, _ options: WebOptions) async throws -> WebShot {
        _ = NSApplication.shared
        return try await WebCapture(options: options).capture { $0.loadHTMLString(html, baseURL: nil) }
    }

    private static let start = "<!doctype html><meta name=viewport content='width=device-width'><title>Test page</title><style>body{margin:0;background:#fff}div{height:500px}@media(prefers-color-scheme:dark){body{background:#101010}}</style>"
    private static let blocks = (0..<6).map { "<div style='background:rgb(\($0 * 40),100,200)'></div>" }.joined()

    @Test func wholePageWithFixedHeaderAndFooter() async throws {
        let html = Self.start + "<header style='position:fixed;top:0;left:0;right:0;height:60px;background:#f00'></header>" + Self.blocks
            + "<footer style='position:fixed;bottom:0;left:0;right:0;height:40px;background:#0f0'></footer>"
        let shot = try await capture(html, WebOptions(width: 820))
        #expect(shot.title == "Test page" && shot.image.width == 1640 && shot.image.height == 6000 && !shot.isCut)
        #expect(near(color(shot, 400, 20), [255, 0, 0]) && near(color(shot, 400, 2990), [0, 255, 0]))
        for y in stride(from: 100, to: 2940, by: 40) { #expect(near(color(shot, 400, y), [y / 500 * 40, 100, 200]), "\(y): \(color(shot, 400, y))") }
    }

    @Test func stickyHeaderAppearsOnce() async throws {
        let html = Self.start + "<nav style='position:sticky;top:0;height:50px;background:#f0f'></nav>" + Self.blocks
        let shot = try await capture(html, WebOptions(width: 390))
        #expect(shot.image.width == 780 && shot.image.height == 6100)
        #expect(near(color(shot, 100, 20), [255, 0, 255]))
        for y in stride(from: 60, to: 3040, by: 40) { #expect(near(color(shot, 100, y), [(y - 50) / 500 * 40, 100, 200]), "\(y)") }
    }

    @Test func widthThemeAndLazyContent() async throws {
        let html = Self.start + "<p id=w style='margin:0;height:1800px'></p><div id=l></div><script>document.title=innerWidth;new IntersectionObserver(e=>{if(e[0].isIntersecting)l.style.background='#f80'}).observe(l)</script>"
        let shot = try await capture(html, WebOptions(width: 390, dark: true))
        #expect(shot.title == "390" && near(color(shot, 50, 50), [16, 16, 16]))
        #expect(near(color(shot, 50, 2000), [255, 136, 0]), "content loaded only while scrolling")
        let view = try await capture(html, WebOptions(width: 1440, wholePage: false))
        #expect(view.image.width == 2880 && view.image.height == 1800 && near(color(view, 50, 50), [255, 255, 255]))
    }

    @Test func veryLongPageIsCutAndReported() async throws {
        let shot = try await capture(Self.start + "<div style='height:20000px;background:#246'></div>", WebOptions(width: 390))
        #expect(shot.isCut && shot.image.height == 32_000)
        #expect(near(color(shot, 100, 15_990), [34, 68, 102]))
    }

    @Test func onlyWebAddressesAreAccepted() throws {
        #expect(try WebCapture.url(from: " example.com/a?b=1 ").absoluteString == "https://example.com/a?b=1")
        #expect(try WebCapture.url(from: "http://localhost:3000").scheme == "http")
        for bad in ["", "nonsense", "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com", "two words.com", "https://user:password@example.com"] {
            #expect(throws: WebCaptureError.self, "\(bad)") { try WebCapture.url(from: bad) }
        }
    }

    @Test func failureIsExplained() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        fixture.app.webAddress = "http://127.0.0.1:1/"
        fixture.app.captureWeb()
        for _ in 0..<100 where fixture.app.isLoadingWeb { try await Task.sleep(for: .milliseconds(50)) }
        #expect(fixture.app.webMessage?.hasPrefix("The page couldn't be loaded") == true && fixture.app.items.isEmpty)
    }
}

@Suite(.serialized) struct SharingTests {
    private func status(_ url: String) async -> Int? {
        var request = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpShouldHandleCookies = false
        return ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
    }

    @Test func nothingIsSharedWithoutAskingAndTrashRevokes() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app, item = try #require(await app.add(sampleImage(200, 100), name: "Sample", source: .area, scale: 1))
        await app.sharing.resume()
        #expect(app.sharing.ports.isEmpty && app.sharing.shares.isEmpty && !FileManager.default.fileExists(atPath: fixture.root.path + "-Sdileni"))
        await app.share(item, lifetime: .hour, allowsComments: true)
        let share = try #require(app.sharing.share(for: item.id)), link = try #require(app.sharing.link(share))
        #expect(await status(link) == 200)
        app.filter = .shared
        #expect(app.visibleItems == [item] && app.usedFilters.contains(.shared))
        // It stays valid after a relaunch.
        app.sharing.stop()
        #expect(await status(link) == nil)
        let again = Sharing(root: URL(filePath: fixture.root.path + "-Sdileni"), loopbackOnly: true)
        await again.resume()
        let sameLink = try #require(again.link(share))
        #expect(await status(sameLink) == 200)
        again.stop()
        await app.moveToTrash(item)
        #expect(app.sharing.shares.isEmpty && app.sharing.ports.isEmpty && app.filter == .all)
    }

    @Test func trashWhilePreparingNeverShares() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app, item = try await fixture.recording(seconds: 2)
        async let sharing: Void = app.share(item, lifetime: .hour, allowsComments: true)
        while !app.sharing.isPreparing { await Task.yield() }
        await app.moveToTrash(item)
        await sharing
        #expect(!app.items.contains(item) && app.sharing.shares.isEmpty && app.sharing.ports.isEmpty)
    }

    @Test func simultaneousRefreshStartsOneServer() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app, item = try #require(await app.add(sampleImage(200, 100), name: "Sample", source: .area, scale: 1))
        await app.share(item, lifetime: .hour, allowsComments: true)
        app.sharing.stop()
        let again = Sharing(root: URL(filePath: fixture.root.path + "-Sdileni"), loopbackOnly: true)
        async let first: Void = again.resume()
        async let second: Void = again.resume()
        _ = await (first, second)
        let share = try #require(again.shares.first), link = try #require(again.link(share))
        #expect(await status(link) == 200)
        again.stop()
        #expect(await status(link) == nil)
    }

    @Test func openAndEncryptedSharesRunSideBySide() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app
        let open = try #require(await app.add(sampleImage(200, 100), name: "Open", source: .area, scale: 1)), secret = try #require(await app.add(sampleImage(200, 100), name: "Secret", source: .area, scale: 1))
        await app.share(open, lifetime: .hour, allowsComments: true)
        #expect(app.sharing.fingerprint == nil)
        await app.share(secret, lifetime: .hour, allowsComments: true, isEncrypted: true)
        let openShare = try #require(app.sharing.share(for: open.id)), openLink = try #require(app.sharing.link(openShare)), share = try #require(app.sharing.share(for: secret.id)), link = try #require(app.sharing.link(share))
        #expect(openLink.hasPrefix("http://") && link.hasPrefix("https://"))
        #expect(await status(openLink) == 200)
        #expect(await status(link) == nil, "an unknown certificate must not be trusted silently")
        // The encrypted item can't be reached through the open server.
        #expect(await status(openLink.replacingOccurrences(of: openShare.token, with: share.token)) == 404)
        let fingerprint = try #require(app.sharing.fingerprint)
        app.sharing.stop()
        let again = Sharing(root: URL(filePath: fixture.root.path + "-Sdileni"), loopbackOnly: true)
        await again.resume()
        #expect(again.fingerprint == fingerprint && again.ports.count == 2)
        again.stop()
        await app.stopSharing(open)
        #expect(app.sharing.ports[.plain] == nil && app.sharing.ports[.encrypted] != nil)
        await app.stopSharing(secret)
        #expect(app.sharing.ports.isEmpty)
    }

    @Test func recordingIsSharedAsVideo() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let item = try await fixture.recording(seconds: 1)
        await fixture.app.share(item, lifetime: .hour, allowsComments: false)
        let share = try #require(fixture.app.sharing.share(for: item.id))
        let (data, response) = try await URLSession.shared.data(from: URL(string: try #require(fixture.app.sharing.link(share)) + "/content")!)
        #expect(response.mimeType == "video/mp4" && data.count > 1000)
        await fixture.app.stopSharing(item)
    }
}

/// The sharing page to look at in a browser, on this computer only: ZABER_PAGE=<seconds> ZABER_OUTPUT=<file with the address> [ZABER_HTTPS=1]
@Test(.enabled(if: ProcessInfo.processInfo.environment["ZABER_PAGE"] != nil)) func servesSharePage() async throws {
    let environment = ProcessInfo.processInfo.environment
    let fixture = Fixture(); defer { fixture.clean() }
    let item = try #require(await fixture.app.add(sampleImage(), name: "Order overview (sample)", source: .area, scale: 2))
    await fixture.app.share(item, lifetime: .hour, allowsComments: true, isEncrypted: environment["ZABER_HTTPS"] != nil)
    let share = try #require(fixture.app.sharing.share(for: item.id))
    try #require(fixture.app.sharing.link(share)).write(toFile: environment["ZABER_OUTPUT"]!, atomically: true, encoding: .utf8)
    try await Task.sleep(for: .seconds(Double(environment["ZABER_PAGE"]!)!))
    print("COMMENTS IN THE APP", fixture.app.sharing.share(for: item.id)?.comments.map(\.text) ?? [])
}
