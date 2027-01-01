import Foundation
import Network

/// A loopback HTTP proxy that injects per-site headers into requests to playlists and segments.
///
/// AVPlayer refuses to put a custom `Referer` or `Cookie` onto HLS segment URLs (and its behaviour
/// with `User-Agent` on segments is undocumented). This server listens on `127.0.0.1` on an
/// ephemeral port: given a media URL it hands out `http://127.0.0.1:<port>/<token>/<original-url>`;
/// for `.m3u8` bodies it resolves relative segment URIs back through itself so *every* hop carries
/// the configured headers.
public final class LoopbackProxy: @unchecked Sendable {
    public private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "dev.mouse.loopback-proxy")
    private var listener: NWListener?
    private let headers: [String: String]
    private let rewriteExtension: Bool

    /// Requests seen on the upstream, for verification tests and diagnostics.
    public private(set) var upstreamLog: [(url: String, headers: [String: String])] = []
    private let logLock = NSLock()

    public init(headers: [String: String], rewritePlaylists: Bool = true) {
        self.headers = headers
        self.rewriteExtension = rewritePlaylists
    }

    /// Starts listening on an ephemeral loopback port; throws if the listener fails to bind.
    public func start() async throws -> UInt16 {
        if port != 0 { return port }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection: connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue {
                        self?.port = port
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    /// Wraps a media URL in a loopback URL for this proxy.
    public func loopbackURL(for mediaURL: String) -> String? {
        guard port != 0, let encoded = percentEncode(mediaURL) else { return nil }
        return "http://127.0.0.1:\(port)/\(encoded)"
    }

    private func recordUpstream(_ url: String, headers: [String: String]) {
        logLock.lock()
        upstreamLog.append((url, headers))
        logLock.unlock()
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
            guard let self, let data, let text = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            guard let line = text.split(separator: "\r\n").first, line.hasPrefix("GET ") else {
                self.respond(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }
            let parts = line.split(separator: " ")
            guard parts.count >= 2 else {
                self.respond(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }
            let encoded = String(parts[1]).dropFirst()  // remove leading '/'
            guard let target = self.percentDecode(String(encoded)) else {
                self.respond(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data())
                return
            }
            // Forward the client's Range header so AVPlayer can byte-range MP4 playback through the proxy.
            var rangeHeader: String?
            for rawLine in text.split(separator: "\r\n").dropFirst() {
                let parts = rawLine.split(separator: ":", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                    rangeHeader = parts[1].trimmingCharacters(in: .whitespaces)
                }
            }
            self.fetchAndForward(connection: connection, target: target, rangeHeader: rangeHeader)
        }
    }

    private func fetchAndForward(connection: NWConnection, target: String, rangeHeader: String?) {
        Task.detached(priority: .userInitiated) { [self] in
            do {
                guard let url = URL(string: target) else {
                    respond(connection: connection, status: "400 Bad Request", contentType: "text/plain", body: Data())
                    return
                }
                var request = URLRequest(url: url, timeoutInterval: 10)
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                if let rangeHeader { request.setValue(rangeHeader, forHTTPHeaderField: "Range") }
                recordUpstream(target, headers: headers)
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                var contentType = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
                var body = data
                if rewriteExtension,
                    target.lowercased().contains("m3u8") || contentType.lowercased().contains("mpegurl")
                {
                    let text = String(decoding: body, as: UTF8.self)
                    let rewritten = rewritePlaylist(text, baseURL: target)
                    body = Data(rewritten.utf8)
                    if contentType.isEmpty { contentType = "application/vnd.apple.mpegurl" }
                }
                let reason = status == 200 ? "OK" : "Partial Content"
                let contentRange = http?.value(forHTTPHeaderField: "Content-Range")
                respond(
                    connection: connection, status: "\(status) \(reason)",
                    contentType: contentType.isEmpty ? "application/octet-stream" : contentType, body: body,
                    contentRange: contentRange)
            } catch {
                respond(
                    connection: connection, status: "502 Bad Gateway", contentType: "text/plain",
                    body: Data(String(describing: error).utf8))
            }
        }
    }

    private func respond(
        connection: NWConnection, status: String, contentType: String, body: Data, contentRange: String? = nil
    ) {
        var extra = "Accept-Ranges: bytes\r\n"
        if let contentRange {
            extra += "Content-Range: \(contentRange)\r\n"
        }
        let head =
            "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n\(extra)Connection: close\r\n\r\n"
        var payload = Data(head.utf8)
        head = ""
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// Rewrites non-comment URI lines and `URI="…"` tag attributes through the proxy so relative
    /// segments inherit the loopback origin and the original base URL.
    public func rewritePlaylist(_ playlist: String, baseURL: String) -> String {
        guard let base = URL(string: baseURL) else { return playlist }
        return playlist.components(separatedBy: "\n").map { rawLine -> String in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { return rawLine }
            if line.hasPrefix("#") {
                guard line.contains("URI=\""),
                    let range = line.range(of: #"URI="([^"]*)""#, options: .regularExpression)
                else {
                    return rawLine
                }
                let match = line[range]
                let uri = String(match.dropFirst(5).dropLast())
                guard let resolved = URL(string: uri, relativeTo: base)?.absoluteString,
                    let proxied = loopbackURL(for: resolved)
                else {
                    return rawLine
                }
                return line.replacingCharacters(in: range, with: "URI=\"\(proxied)\"")
            }
            guard let resolved = URL(string: line, relativeTo: base)?.absoluteString,
                let proxied = loopbackURL(for: resolved)
            else {
                return rawLine
            }
            return proxied
        }.joined(separator: "\n")
    }

    private func percentEncode(_ text: String) -> String? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    private func percentDecode(_ text: String) -> String? {
        text.removingPercentEncoding
    }
}
