import AppKit
import WebKit
import ZaberCore

enum WebCaptureError: LocalizedError {
    case address, timeout, frozen, notPage, load(String), snapshot

    var errorDescription: String? {
        switch self {
        case .address: L("This isn't a website address. Enter something like example.com.")
        case .timeout: L("The page didn't load within 30 seconds. Check your connection and try again.")
        case .frozen: L("The page stopped responding. Try again or turn off Whole page.")
        case .notPage: L("The address leads to a file to download, not a web page.")
        case .load(let reason): L("The page couldn't be loaded: \(reason)")
        case .snapshot: L("The page couldn't be captured. Try again or turn off Whole page.")
        }
    }
}

struct WebOptions: Hashable {
    var width = 1440
    var wholePage = true
    var dark = false

    /// Usual window height for the given width.
    var height: Int { width < 500 ? 844 : width < 1000 ? 1024 : 900 }
}

struct WebShot {
    let image: CGImage
    let title: String
    let scale: Double
    /// The page was longer than what can be saved.
    let isCut: Bool
}

/// Loads a page in an invisible window and captures it. It remembers nothing, neither cookies nor history.
final class WebCapture: NSObject, WKNavigationDelegate {
    private let options: WebOptions
    private let window: NSWindow
    private let web: WKWebView
    private var loading: CheckedContinuation<Void, any Error>?
    /// Waiting for the page to respond. A stuck page never does, so a time limit or cancelling ends the wait too.
    private var asking: CheckedContinuation<Any?, any Error>?
    private var failure: (any Error)?
    static let maximumHeight: CGFloat = 16_000

    init(options: WebOptions) {
        self.options = options
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // The window isn't visible, so the system would otherwise slow down the page's timers.
        configuration.preferences.inactiveSchedulingPolicy = .none
        let frame = CGRect(x: 0, y: 0, width: options.width, height: options.height)
        web = WKWebView(frame: frame, configuration: configuration)
        if options.width < 500 {
            web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        }
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: options.dark ? .darkAqua : .aqua)
        window.contentView = web
        window.ignoresMouseEvents = true
        // Off screen but open; in a closed window the page would stop drawing.
        window.setFrameOrigin(CGPoint(x: -30_000, y: -30_000))
        window.orderBack(nil)
        web.navigationDelegate = self
    }

    /// Adds https and rejects everything except web addresses.
    static func url(from text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { throw WebCaptureError.address }
        let hasScheme = trimmed.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*://", options: .regularExpression) != nil
        guard let url = URL(string: hasScheme ? trimmed : "https://\(trimmed)"), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), url.user() == nil, host.contains(".") || host == "localhost" || host.contains(":") else { throw WebCaptureError.address }
        return url
    }

    func capture(_ url: URL) async throws -> WebShot { try await capture { $0.load(URLRequest(url: url, timeoutInterval: 30)) } }

    func capture(_ load: (WKWebView) -> Void) async throws -> WebShot {
        defer { web.navigationDelegate = nil; web.stopLoading(); window.orderOut(nil) }
        func limit(_ seconds: Int, _ error: WebCaptureError) -> Task<Void, any Error> {
            Task { [weak self] in
                try await Task.sleep(for: .seconds(seconds))
                self?.abort(error)
            }
        }
        return try await withTaskCancellationHandler {
            let timeout = limit(30, .timeout)
            defer { timeout.cancel() }
            try await withCheckedThrowingContinuation { continuation in
                loading = continuation
                load(web)
            }
            timeout.cancel()
            let working = limit(60, .frozen)
            defer { working.cancel() }
            try await settle()
            return try await shoot()
        } onCancel: { Task { @MainActor [weak self] in self?.abort(CancellationError()) } }
    }

    private func abort(_ error: any Error) {
        failure = error
        finish(.failure(error))
        answer(.failure(error))
    }

    private func answer(_ result: Result<Any?, any Error>) {
        nonisolated(unsafe) let result = result
        asking?.resume(with: result)
        asking = nil
    }

    private func ask(_ question: () -> Void) async throws -> Any? {
        if let failure { throw failure }
        return try await withCheckedThrowingContinuation { continuation in
            asking = continuation
            question()
        }
    }

    private func finish(_ result: Result<Void, any Error>) {
        loading?.resume(with: result)
        loading = nil
    }

    // MARK: Loading

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { fail(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(WebCaptureError.snapshot)) }

    private func fail(_ error: any Error) {
        // A redirect cancels the previous load, but the new one continues.
        if (error as NSError).code == NSURLErrorCancelled { return }
        if (error as NSError).domain == "WebKitErrorDomain", (error as NSError).code == 102 { return finish(.failure(WebCaptureError.notPage)) }
        finish(.failure(WebCaptureError.load(error.localizedDescription)))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["http", "https", "about", "data", "blob"].contains(action.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.canShowMIMEType { return .allow }
        if response.isForMainFrame { finish(.failure(WebCaptureError.notPage)) }
        return .cancel
    }

    @discardableResult
    private func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        // A separate environment that the page's scripts can't see into.
        try await ask {
            web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { [weak self] result in self?.answer(result.map { $0 }) }
        }
    }

    /// Waits for fonts and images. Scrolls through the page so that those waiting for scrolling load too.
    private func settle() async throws {
        // The system slows down timers in a hidden page, so the waiting happens here.
        let limit = ContinuousClock.now + .seconds(8)
        if options.wholePage {
            var y = 0.0
            while ContinuousClock.now < limit {
                let height = try await run("scrollTo(0, y); return document.documentElement.scrollHeight", ["y": y]) as? Double ?? 0
                try await Task.sleep(for: .milliseconds(50))
                y += Double(options.height) * 0.8
                if y >= min(height, Double(Self.maximumHeight)) { break }
            }
            try await run("scrollTo(0, 0)")
        }
        while ContinuousClock.now < limit {
            let ready = try await run("return document.fonts.status === 'loaded' && [...document.images].every(i => i.complete || i.getBoundingClientRect().width === 0)") as? Bool
            if ready == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(300))
    }

    // MARK: Capturing

    private func shoot() async throws -> WebShot {
        let title = (web.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let view = CGFloat(options.height)
        guard options.wholePage else { return WebShot(image: try await tile(), title: title, scale: 2, isCut: false) }

        // Fixed elements belong on the page once: top ones at the start, bottom ones at the end.
        try await run("""
            const style = document.createElement('style');
            style.textContent = '*{scroll-behavior:auto!important;scroll-snap-type:none!important}::-webkit-scrollbar{display:none!important}';
            document.documentElement.append(style);
            for (const e of document.querySelectorAll('body *')) {
                const s = getComputedStyle(e);
                if (s.position === 'sticky') { e.style.setProperty('position', 'relative', 'important'); for (const p of ['top','bottom']) e.style.setProperty(p, 'auto', 'important'); }
                else if (s.position === 'fixed') {
                    const r = e.getBoundingClientRect();
                    e.setAttribute('data-zaber-visibility', e.style.getPropertyValue('visibility'));
                    e.setAttribute('data-zaber-priority', e.style.getPropertyPriority('visibility'));
                    e.setAttribute('data-zaber', r.top + r.height / 2 > innerHeight / 2 && r.height < innerHeight * 0.9 ? 'bottom' : 'top');
                }
            }
            """)
        let measured = try await run("return Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)") as? Double ?? Double(view)
        let total = min(CGFloat(measured), Self.maximumHeight)
        guard let ctx = CGContext(data: nil, width: options.width * 2, height: Int(total * 2), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw WebCaptureError.snapshot }
        var top: CGFloat = 0
        while top < total {
            // The last part is aligned to the end of the page and overlaps the previous one.
            let y = max(0, min(top, total - view)), isFirst = top == 0, isLast = top + view >= total
            try await run("""
                for (const e of document.querySelectorAll('[data-zaber]')) {
                    if (e.dataset.zaber === 'top' ? first : last) e.style.setProperty('visibility', e.dataset.zaberVisibility, e.dataset.zaberPriority);
                    else e.style.setProperty('visibility', 'hidden', 'important');
                }
                scrollTo(0, y);
                """, ["first": isFirst, "last": isLast, "y": Double(y)])
            try await Task.sleep(for: .milliseconds(60))
            let actual = try await run("return scrollY") as? Double ?? Double(y)
            let image = try await tile()
            // The bottom is drawn first; the upper part of the previous piece takes priority because of the header.
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: CGFloat(options.width * 2), height: (total - top) * 2))
            ctx.draw(image, in: CGRect(x: 0, y: (total - CGFloat(actual) - view) * 2, width: CGFloat(options.width * 2), height: view * 2))
            ctx.restoreGState()
            top += view
        }
        guard let image = ctx.makeImage() else { throw WebCaptureError.snapshot }
        return WebShot(image: image, title: title, scale: 2, isCut: CGFloat(measured) > total)
    }

    /// The visible part at double resolution, no matter which display is connected.
    private func tile() async throws -> CGImage {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = web.bounds
        configuration.snapshotWidth = NSNumber(value: Double(options.width) * 2 / window.backingScaleFactor)
        configuration.afterScreenUpdates = true
        let answer = try await ask {
            web.takeSnapshot(with: configuration) { [weak self] image, _ in self?.answer(.success(image)) }
        }
        guard let image = answer as? NSImage,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw WebCaptureError.snapshot }
        return cg
    }
}
