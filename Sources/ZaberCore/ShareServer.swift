import Foundation
import Network
import Security

/// A small web server for shared items. It can only serve the page, its content and adding a comment.
/// Serves only devices on the local network and runs only when there is something to share.
public final class ShareServer: @unchecked Sendable {
    public static let preferredPort: UInt16 = 47_331, preferredSecurePort: UInt16 = 47_341
    static let maximumConnections = 32, maximumHead = 16 * 1024, maximumBody = 16 * 1024

    private let store: ShareStore
    private let loopbackOnly: Bool
    /// With an identity the server speaks only HTTPS and serves only encrypted shares; without it only HTTP and the others.
    private let identity: ShareIdentity?
    private let onComment: @Sendable () -> Void
    /// The server stopped listening after a successful start.
    private let onFailure: @Sendable () -> Void
    // The state belongs to this queue only.
    private let queue = DispatchQueue(label: "cz.local.zaber.sharing")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    public init(store: ShareStore, identity: ShareIdentity? = nil, loopbackOnly: Bool = false, onFailure: @escaping @Sendable () -> Void = {}, onComment: @escaping @Sendable () -> Void = {}) {
        self.store = store; self.identity = identity; self.loopbackOnly = loopbackOnly; self.onComment = onComment; self.onFailure = onFailure
    }

    /// - Returns: the port the server is listening on.
    public func start(port: UInt16 = preferredPort) async throws -> UInt16 {
        let parameters = try parameters()
        parameters.allowLocalEndpointReuse = true
        if loopbackOnly { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }
        let listener = loopbackOnly ? try NWListener(using: parameters) : try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        return try await withCheckedThrowingContinuation { done in
            // The state may keep changing after launch, but there is only one reply.
            nonisolated(unsafe) var waiting: CheckedContinuation<UInt16, any Error>? = done
            listener.stateUpdateHandler = { [onFailure] state in
                switch state {
                case .ready: waiting?.resume(returning: listener.port?.rawValue ?? port); waiting = nil
                case .failed(let error), .waiting(let error):
                    listener.cancel()
                    if waiting == nil { onFailure() }
                    waiting?.resume(throwing: error); waiting = nil
                case .cancelled: waiting?.resume(throwing: CancellationError()); waiting = nil
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] in self?.accept($0) }
            queue.async { [self] in self.listener = listener; listener.start(queue: queue) }
        }
    }

    private func parameters() throws -> NWParameters {
        guard let identity else { return .tcp }
        guard let local = sec_identity_create(identity.identity) else { throw CocoaError(.featureUnsupported) }
        let tls = NWProtocolTLS.Options(), options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, local)
        // The system picks the cipher and the key exchange: on newer systems X25519 together with ML-KEM-768 when the browser supports it.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        return NWParameters(tls: tls)
    }

    public func stop() {
        queue.sync {
            listener?.cancel(); listener = nil
            connections.values.forEach { $0.cancel() }
            connections = [:]
        }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maximumConnections, case .hostPort(let host, _) = connection.endpoint, Self.isLocal(host) else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        // A slow client must not hold on to a connection.
        receive(connection, Data(), Watchdog(connection, queue, seconds: 10))
    }

    /// Private addresses only; if the Mac were reachable from the internet, foreign connections are refused.
    static func isLocal(_ host: NWEndpoint.Host) -> Bool {
        func isPrivate(_ b: [UInt8]) -> Bool {
            b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254)
        }
        switch host {
        case .ipv4(let address): return isPrivate(Array(address.rawValue))
        case .ipv6(let address):
            let b = Array(address.rawValue)
            if b.prefix(10).allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF { return isPrivate(Array(b[12...])) }
            return b.dropLast().allSatisfy { $0 == 0 } && b[15] == 1 || b[0] & 0xFE == 0xFC || (b[0] == 0xFE && b[1] & 0xC0 == 0x80)
        default: return false
        }
    }

    private func receive(_ connection: NWConnection, _ received: Data, _ timeout: Watchdog) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var all = received
            if let data { all.append(data) }
            switch Request.parse(all) {
            case .complete(let request):
                timeout.stop()
                Task { await self.respond(request, connection) }
            case .invalid(let status):
                timeout.stop()
                send(Response(status: status), connection)
            case .partial:
                if isComplete || error != nil { timeout.stop(); connection.cancel() } else { receive(connection, all, timeout) }
            }
        }
    }

    // MARK: Responses

    struct Response {
        var status = 200
        var headers: [(String, String)] = []
        var body = Data()
        var file: (url: URL, range: Range<UInt64>)?
        var omitsBody = false
    }

    private static let notFound = Response(status: 404, headers: [("Content-Type", "text/html; charset=utf-8")],
                                           body: Data(SharePage.message(L("This link isn't valid"), L("Sharing has ended or was cancelled, or the address is incomplete.")).utf8))

    private func respond(_ request: Request, _ connection: NWConnection) async {
        var response = await route(request)
        if response.status >= 400, response.status != 416, response.body.isEmpty {
            response.headers.append(("Content-Type", "text/html; charset=utf-8"))
            response.body = Data(SharePage.message(L("That didn't work"), L("Go back to the page and try again.")).utf8)
        }
        if request.method == "HEAD" { response.omitsBody = true }
        send(response, connection)
    }

    func route(_ request: Request) async -> Response {
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard (2...3).contains(parts.count), parts[0] == "s", let (share, file) = await store.lookup(parts[1]), share.isEncrypted == (identity != nil) else { return Self.notFound }
        let action = parts.count == 3 ? parts[2] : nil
        switch (request.method, action) {
        case ("GET", nil), ("HEAD", nil):
            return page(share, message: request.query == "status=full" ? L("The comment wasn't saved because too many are coming in. Try again in a minute.") : nil)
        case ("GET", "content"), ("HEAD", "content"):
            guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value, size > 0 else { return Self.notFound }
            var headers = [("Content-Type", share.kind == .png ? "image/png" : "video/mp4"), ("Accept-Ranges", "bytes"), ("Content-Disposition", "inline; filename=\"zaber.\(share.kind.rawValue)\"")]
            guard let text = request.headers["range"] else { return Response(headers: headers, file: (file, 0..<size)) }
            guard let range = Request.range(text, size: size) else { return Response(status: 416, headers: [("Content-Range", "bytes */\(size)")]) }
            headers.append(("Content-Range", "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(size)"))
            return Response(status: 206, headers: headers, file: (file, range))
        case ("POST", "comment"):
            // Another site must not post a comment on the visitor's behalf. Our own page sends its origin only thanks to Referrer-Policy: same-origin.
            if let origin = request.headers["origin"], origin != "\(identity == nil ? "http" : "https")://\(request.headers["host"] ?? "")" { return Response(status: 403) }
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/x-www-form-urlencoded") == true, let form = Request.form(request.body) else { return Response(status: 400) }
            let result = try? await store.comment(on: share.token, author: form["name"] ?? "", text: form["text"] ?? "")
            switch result {
            case .added: onComment(); return Response(status: 303, headers: [("Location", "/s/\(share.token)#comments")])
            case .invalid: return Response(status: 303, headers: [("Location", "/s/\(share.token)#comments")])
            case .tooMany: return Response(status: 303, headers: [("Location", "/s/\(share.token)?status=full")])
            case .notAllowed: return Response(status: 403)
            case nil: return Response(status: 500)
            }
        default: return Response(status: action == nil || action == "content" || action == "comment" ? 405 : 404)
        }
    }

    private func page(_ share: Share, message: String?) -> Response {
        Response(headers: [("Content-Type", "text/html; charset=utf-8")], body: Data(SharePage.html(share, message: message).utf8))
    }

    private static let reasons = [200: "OK", 206: "Partial Content", 303: "See Other", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                                  413: "Content Too Large", 416: "Range Not Satisfiable", 431: "Request Header Fields Too Large", 500: "Internal Server Error"]

    private func send(_ response: Response, _ connection: NWConnection) {
        let length = response.file.map { $0.range.upperBound - $0.range.lowerBound } ?? UInt64(response.body.count)
        var head = "HTTP/1.1 \(response.status) \(Self.reasons[response.status] ?? "")\r\nContent-Length: \(length)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: same-origin\r\nX-Robots-Tag: noindex\r\nCross-Origin-Resource-Policy: same-origin\r\n"
        head += "Content-Security-Policy: \(SharePage.policy)\r\n"
        for (name, value) in response.headers { head += "\(name): \(value)\r\n" }
        var data = Data((head + "\r\n").utf8)
        if !response.omitsBody, response.file == nil { data.append(response.body) }
        let file = response.omitsBody ? nil : response.file
        let deadline = Watchdog(connection, queue)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error == nil, let file, let self, let handle = try? FileHandle(forReadingFrom: file.url), (try? handle.seek(toOffset: file.range.lowerBound)) != nil {
                stream(handle, left: length, connection, deadline)
            } else {
                deadline.stop(); Self.close(connection)
            }
        })
    }

    /// A large file in parts, each one only after the previous was sent.
    private func stream(_ handle: FileHandle, left: UInt64, _ connection: NWConnection, _ deadline: Watchdog) {
        deadline.touch()
        guard left > 0, let chunk = try? handle.read(upToCount: Int(min(left, 256 * 1024))), !chunk.isEmpty else {
            try? handle.close()
            deadline.stop()
            return Self.close(connection)
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard error == nil, let self else { try? handle.close(); deadline.stop(); return connection.cancel() }
            stream(handle, left: left - UInt64(chunk.count), connection, deadline)
        })
    }

    private static func close(_ connection: NWConnection) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Closes a connection that has been idle for too long.
    private final class Watchdog: @unchecked Sendable {
        private let timer: any DispatchSourceTimer
        init(_ connection: NWConnection, _ queue: DispatchQueue, seconds: Double = 30) {
            timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { connection.cancel() }
            timer.schedule(deadline: .now() + seconds)
            timer.resume()
        }
        func touch() { timer.schedule(deadline: .now() + 30) }
        func stop() { timer.cancel() }
    }
}

struct Request: Equatable {
    let method: String
    let path: String
    let query: String
    let headers: [String: String]
    let body: Data

    enum Parsed: Equatable { case complete(Request), partial, invalid(Int) }

    static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > ShareServer.maximumHead ? .invalid(431) : .partial }
        guard end.lowerBound - data.startIndex <= ShareServer.maximumHead else { return .invalid(431) }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid(400) }
        let lines = head.components(separatedBy: "\r\n"), first = lines[0].components(separatedBy: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), first[1].hasPrefix("/") else { return .invalid(400) }
        guard ["GET", "HEAD", "POST"].contains(first[0]) else { return .invalid(405) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex, !line.hasPrefix(" "), !line.hasPrefix("\t") else { return .invalid(400) }
            let name = line[..<colon].lowercased()
            // A duplicate length or host is the typical start of an attack.
            guard headers[name] == nil || !["content-length", "host", "transfer-encoding"].contains(name) else { return .invalid(400) }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { return .invalid(400) }
        var length = 0
        if let text = headers["content-length"] {
            guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text) else { return .invalid(400) }
            length = value
        }
        guard length <= ShareServer.maximumBody else { return .invalid(413) }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .partial }
        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        return .complete(Request(method: first[0], path: target[0], query: target.count > 1 ? target[1] : "", headers: headers, body: Data(body.prefix(length))))
    }

    /// One byte range; `nil` when it doesn't fit the file.
    static func range(_ text: String, size: UInt64) -> Range<UInt64>? {
        guard text.hasPrefix("bytes=") else { return nil }
        let parts = text.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, size > 0 else { return nil }
        if parts[0].isEmpty {
            guard let last = UInt64(parts[1]), last > 0 else { return nil }
            return size - min(last, size)..<size
        }
        guard let start = UInt64(parts[0]), start < size else { return nil }
        guard !parts[1].isEmpty else { return start..<size }
        guard let end = UInt64(parts[1]), end >= start else { return nil }
        return start..<min(end, size - 1) + 1
    }

    static func form(_ body: Data) -> [String: String]? {
        guard let text = String(data: body, encoding: .utf8) else { return nil }
        var fields: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding }
            guard parts.count == 2, let name = parts[0], let value = parts[1] else { return nil }
            fields[name] = value
        }
        return fields
    }
}

/// The page the recipient of a link sees. No scripts and nothing from the internet.
enum SharePage {
    static let policy = "default-src 'none'; img-src 'self'; media-src 'self'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'"

    static func escape(_ text: String) -> String {
        var result = ""
        for character in text.unicodeScalars {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&#39;"
            default: result.unicodeScalars.append(character)
            }
        }
        return result
    }

    private static let style = """
    *{box-sizing:border-box}body{margin:0;min-height:100vh;font:16px/1.5 -apple-system,system-ui,"Segoe UI",sans-serif;color:#fff;background:#160738 linear-gradient(160deg,#4b1a9e,#160738 60%) fixed}
    main{max-width:1100px;margin:0 auto;padding:32px 20px 64px}h1{font-weight:300;font-size:clamp(24px,4vw,38px);line-height:1.2;margin:0 0 20px;overflow-wrap:anywhere;text-wrap:balance}
    h2{font-size:20px;font-weight:600;margin:40px 0 12px}img,video{display:block;max-width:100%;max-height:80vh;margin:0 auto;border-radius:12px;box-shadow:0 20px 50px #0006}
    p{color:#ffffffd0}ul{list-style:none;padding:0;margin:0 0 24px}li{padding:14px 0;border-top:1px solid #ffffff2e;overflow-wrap:anywhere;white-space:pre-wrap}li b{display:block;font-weight:600}
    form{display:grid;gap:12px;max-width:560px}label{display:grid;gap:6px}input,textarea{font:inherit;color:#fff;background:#0004;border:1px solid #ffffff73;border-radius:10px;padding:10px 12px;width:100%}
    textarea{min-height:96px;resize:vertical}button{font:inherit;font-weight:600;justify-self:start;min-height:44px;padding:0 20px;border:0;border-radius:10px;background:#fff;color:#260b57;cursor:pointer}
    :focus-visible{outline:3px solid #ffccf7;outline-offset:2px}.status{padding:12px 16px;border-radius:10px;background:#0005}
    """

    private static func document(_ title: String, _ body: String) -> String {
        "<!doctype html><html lang=\"\(Wording.isCzech ? "cs" : "en")\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>\(escape(title))</title><style>\(style)</style></head><body><main>\(body)</main></body></html>"
    }

    static func message(_ title: String, _ detail: String) -> String { document(title, "<h1>\(escape(title))</h1><p>\(escape(detail))</p>") }

    static func html(_ share: Share, message: String?) -> String {
        let base = "/s/\(share.token)"
        var body = "<h1>\(escape(share.title))</h1>"
        body += share.kind == .png ? "<img src=\"\(base)/content\" alt=\"\(escape(share.title))\">" : "<video src=\"\(base)/content\" controls playsinline preload=\"metadata\"></video>"
        if let message { body += "<p class=\"status\" role=\"status\">\(escape(message))</p>" }
        if share.allowsComments {
            body += "<section id=\"comments\"><h2>\(escape(L("Comments")))</h2>"
            body += share.comments.isEmpty ? "<p>\(escape(L("There's nothing here yet.")))</p>" : "<ul>" + share.comments.map { "<li><b>\(escape($0.author))</b>\(escape($0.text))</li>" }.joined() + "</ul>"
            body += """
            <form method="post" action="\(base)/comment"><label>\(escape(L("Your name")))<input name="name" maxlength="\(ShareStore.maximumAuthor)" autocomplete="name"></label>\
            <label>\(escape(L("Comment")))<textarea name="text" maxlength="\(ShareStore.maximumText)" required></textarea></label><button>\(escape(L("Post Comment")))</button></form></section>
            """
        }
        return document(share.title, body)
    }
}
