import Foundation
import Network

/// Malý webový server pro sdílené položky. Umí jen stránku, její obsah a přidání komentáře.
/// Obsluhuje jen zařízení v místní síti a běží jen tehdy, když je co sdílet.
public final class ShareServer: @unchecked Sendable {
    public static let preferredPort: UInt16 = 47_331
    static let maximumConnections = 32, maximumHead = 16 * 1024, maximumBody = 16 * 1024

    private let store: ShareStore
    private let loopbackOnly: Bool
    private let onComment: @Sendable () -> Void
    /// Server po úspěšném spuštění přestal poslouchat.
    private let onFailure: @Sendable () -> Void
    // Stav patří jen této frontě.
    private let queue = DispatchQueue(label: "cz.local.zaber.sdileni")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    public init(store: ShareStore, loopbackOnly: Bool = false, onFailure: @escaping @Sendable () -> Void = {}, onComment: @escaping @Sendable () -> Void = {}) {
        self.store = store; self.loopbackOnly = loopbackOnly; self.onComment = onComment; self.onFailure = onFailure
    }

    /// - Returns: port, na kterém server poslouchá.
    public func start(port: UInt16 = preferredPort) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if loopbackOnly { parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!) }
        let listener = loopbackOnly ? try NWListener(using: parameters) : try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        return try await withCheckedThrowingContinuation { done in
            // Stav se po spuštění může měnit dál, odpovídá se jen jednou.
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

    public func stop() {
        queue.sync {
            listener?.cancel(); listener = nil
            connections.values.forEach { $0.cancel() }
            connections = [:]
        }
    }

    // MARK: Spojení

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
        // Pomalý klient nesmí držet spojení.
        receive(connection, Data(), Watchdog(connection, queue, seconds: 10))
    }

    /// Jen soukromé adresy; kdyby byl Mac dostupný z internetu, cizí spojení se odmítne.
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

    // MARK: Odpovědi

    struct Response {
        var status = 200
        var headers: [(String, String)] = []
        var body = Data()
        var file: (url: URL, range: Range<UInt64>)?
        var omitsBody = false
    }

    private static let notFound = Response(status: 404, headers: [("Content-Type", "text/html; charset=utf-8")],
                                           body: Data(SharePage.message("Odkaz neplatí", "Sdílení skončilo, bylo zrušeno, nebo je adresa neúplná.").utf8))

    private func respond(_ request: Request, _ connection: NWConnection) async {
        var response = await route(request)
        if response.status >= 400, response.status != 416, response.body.isEmpty {
            response.headers.append(("Content-Type", "text/html; charset=utf-8"))
            response.body = Data(SharePage.message("Tohle se nepovedlo", "Vraťte se na stránku a zkuste to znovu.").utf8)
        }
        if request.method == "HEAD" { response.omitsBody = true }
        send(response, connection)
    }

    func route(_ request: Request) async -> Response {
        let parts = request.path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard (2...3).contains(parts.count), parts[0] == "s", let (share, file) = await store.lookup(parts[1]) else { return Self.notFound }
        let action = parts.count == 3 ? parts[2] : nil
        switch (request.method, action) {
        case ("GET", nil), ("HEAD", nil):
            return page(share, message: request.query == "stav=plno" ? "Komentář se neuložil, přichází jich moc. Zkuste to za minutu." : nil)
        case ("GET", "obsah"), ("HEAD", "obsah"):
            guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value, size > 0 else { return Self.notFound }
            var headers = [("Content-Type", share.kind == .png ? "image/png" : "video/mp4"), ("Accept-Ranges", "bytes"), ("Content-Disposition", "inline; filename=\"zaber.\(share.kind.rawValue)\"")]
            guard let text = request.headers["range"] else { return Response(headers: headers, file: (file, 0..<size)) }
            guard let range = Request.range(text, size: size) else { return Response(status: 416, headers: [("Content-Range", "bytes */\(size)")]) }
            headers.append(("Content-Range", "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(size)"))
            return Response(status: 206, headers: headers, file: (file, range))
        case ("POST", "komentar"):
            // Cizí stránka nesmí odeslat komentář za návštěvníka. Vlastní stránka původ posílá jen díky Referrer-Policy: same-origin.
            if let origin = request.headers["origin"], origin != "http://\(request.headers["host"] ?? "")" { return Response(status: 403) }
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/x-www-form-urlencoded") == true, let form = Request.form(request.body) else { return Response(status: 400) }
            let result = try? await store.comment(on: share.token, author: form["jmeno"] ?? "", text: form["text"] ?? "")
            switch result {
            case .added: onComment(); return Response(status: 303, headers: [("Location", "/s/\(share.token)#komentare")])
            case .invalid: return Response(status: 303, headers: [("Location", "/s/\(share.token)#komentare")])
            case .tooMany: return Response(status: 303, headers: [("Location", "/s/\(share.token)?stav=plno")])
            case .notAllowed: return Response(status: 403)
            case nil: return Response(status: 500)
            }
        default: return Response(status: action == nil || action == "obsah" || action == "komentar" ? 405 : 404)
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

    /// Velký soubor po částech, další až po odeslání předchozí.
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

    /// Zavře spojení, které příliš dlouho nic nedělá.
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
            // Dvojí délka nebo hostitel jsou typický začátek útoku.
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

    /// Jeden rozsah bajtů; `nil`, když mu soubor nevyhoví.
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

/// Stránka, kterou uvidí příjemce odkazu. Bez skriptů a bez čehokoli z internetu.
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
    :focus-visible{outline:3px solid #ffccf7;outline-offset:2px}.stav{padding:12px 16px;border-radius:10px;background:#0005}
    """

    private static func document(_ title: String, _ body: String) -> String {
        "<!doctype html><html lang=\"cs\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><title>\(escape(title))</title><style>\(style)</style></head><body><main>\(body)</main></body></html>"
    }

    static func message(_ title: String, _ detail: String) -> String { document(title, "<h1>\(escape(title))</h1><p>\(escape(detail))</p>") }

    static func html(_ share: Share, message: String?) -> String {
        let base = "/s/\(share.token)"
        var body = "<h1>\(escape(share.title))</h1>"
        body += share.kind == .png ? "<img src=\"\(base)/obsah\" alt=\"\(escape(share.title))\">" : "<video src=\"\(base)/obsah\" controls playsinline preload=\"metadata\"></video>"
        if let message { body += "<p class=\"stav\" role=\"status\">\(escape(message))</p>" }
        if share.allowsComments {
            body += "<section id=\"komentare\"><h2>Komentáře</h2>"
            body += share.comments.isEmpty ? "<p>Zatím tu nic není.</p>" : "<ul>" + share.comments.map { "<li><b>\(escape($0.author))</b>\(escape($0.text))</li>" }.joined() + "</ul>"
            body += """
            <form method="post" action="\(base)/komentar"><label>Jméno<input name="jmeno" maxlength="\(ShareStore.maximumAuthor)" autocomplete="name"></label>\
            <label>Komentář<textarea name="text" maxlength="\(ShareStore.maximumText)" required></textarea></label><button>Odeslat komentář</button></form></section>
            """
        }
        return document(share.title, body)
    }
}
