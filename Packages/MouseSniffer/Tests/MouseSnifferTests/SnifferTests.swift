import Foundation
@testable import MouseSniffer
import Testing
import WebKit

#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// A minimal HTTP server on `127.0.0.1` with an ephemeral port, using POSIX sockets.
///
/// It answers synchronous requests on background threads and records what it received, which
/// is enough to serve HTML fixture pages, playlists and segments to `WKWebView` in tests.
final class LocalFixtureServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]
    }

    struct Response: Sendable {
        var status: Int = 200
        var contentType: String = "text/html; charset=utf-8"
        var body: Data
        var extraHeaders: [String: String] = [:]
    }

    private let serverSocket: Int32
    private let lock = NSLock()
    private var received: [Request] = []
    private let routes: @Sendable (String) -> Response
    private var running = true

    private(set) var port: UInt16 = 0

    init(routes: @escaping @Sendable (String) -> Response) throws {
        self.routes = routes
        serverSocket = socket(AF_INET, SOCK_STREAM, 0)
        guard serverSocket >= 0 else { throw POSIXError(.EAFNOSUPPORT) }
        var yes: Int32 = 1
        setsockopt(serverSocket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                bind(serverSocket, generic, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(serverSocket, 32) == 0 else {
            close(serverSocket)
            throw POSIXError(.EADDRINUSE)
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &actual) { pointer in
            _ = pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                getsockname(serverSocket, generic, &length)
            }
        }
        port = UInt16(bigEndian: actual.sin_port)
        let thread = Thread { [self] in acceptLoop() }
        thread.start()
    }

    deinit {
        running = false
        close(serverSocket)
    }

    var baseURL: String { "http://127.0.0.1:\(port)" }

    var requests: [Request] {
        lock.lock()
        defer { lock.unlock() }
        return received
    }

    private func acceptLoop() {
        while running {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { generic in
                    accept(serverSocket, generic, &length)
                }
            }
            if client < 0 { break }
            DispatchQueue.global(qos: .userInitiated).async { [self] in serve(client: client) }
        }
    }

    private func serve(client: Int32) {
        defer { close(client) }
        var requestLine = ""
        var headers: [String: String] = [:]
        var buffer = [UInt8](repeating: 0, count: 8192)
        var accumulated = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { break }
            accumulated.append(contentsOf: buffer[0..<count])
            if let range = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: accumulated[..<range.lowerBound], as: UTF8.self)
                let lines = head.components(separatedBy: "\r\n")
                requestLine = lines.first ?? ""
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        let key = String(line[..<colon]).lowercased()
                        headers[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    }
                }
                break
            }
        }
        let parts = requestLine.split(separator: " ").map(String.init)
        let method = parts.first ?? "GET"
        let path = parts.count > 1 ? parts[1] : "/"
        lock.lock()
        received.append(Request(method: method, path: path, headers: headers))
        lock.unlock()

        let response = routes(path)
        let statusText = response.status == 200 ? "OK" : (response.status == 204 ? "No Content" : "Not Found")
        var head = "HTTP/1.1 \(response.status) \(statusText)\r\n"
        head += "Content-Type: \(response.contentType)\r\n"
        head += "Content-Length: \(response.body.count)\r\n"
        head += "Connection: close\r\nAccess-Control-Allow-Origin: *\r\n"
        for (key, value) in response.extraHeaders { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        var payload = Data(head.utf8) + response.body
        _ = payload.withUnsafeMutableBytes { raw in
            write(client, raw.baseAddress, raw.count)
        }
    }
}

@Suite("Sniffer")
struct SnifferTests {
    static func hlsSource() throws -> String {
        let url = try #require(Bundle.module.url(forResource: "hls.min", withExtension: "js", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func tinySegment() -> Data {
        // A tiny non-empty MPEG-TS-ish body is enough: sniffing matches the request URL / MIME.
        Data(repeating: 0x47, count: 188 * 8)
    }

    /// Three fixture pages: hls.js playback, a plain `<video src>`, and a nested iframe.
    static func routes(hlsJS: String) -> (String) -> LocalFixtureServer.Response {
        { path in
            switch path {
            case "/page-hls":
                return LocalFixtureServer.Response(
                    body: Data(
                        """
                        <!doctype html><html><head><meta charset="utf-8"></head><body>
                        <video id="v" controls playsinline></video>
                        <script src="/hls.min.js"></script>
                        <script>
                          document.cookie = "session=hls_cookie_42; path=/";
                          var video = document.getElementById('v');
                          if (Hls.isSupported()) {
                            var hls = new Hls();
                            hls.loadSource('/media/hls.m3u8');
                            hls.attachMedia(video);
                            hls.on(Hls.Events.MANIFEST_PARSED, function () { video.play().catch(function(){}); });
                          } else if (video.canPlayType('application/vnd.apple.mpegurl')) {
                            video.src = '/media/hls.m3u8';
                          }
                        </script></body></html>
                        """.utf8))
            case "/hls.min.js":
                return LocalFixtureServer.Response(contentType: "application/javascript", body: Data(hlsJS.utf8))
            case "/page-video":
                return LocalFixtureServer.Response(
                    body: Data(
                        """
                        <!doctype html><html><body>
                        <video id="v" controls playsinline></video>
                        <script>
                          document.cookie = "session=video_cookie_99; path=/";
                          setTimeout(function () {
                            var v = document.getElementById('v');
                            v.src = '/media/direct.mp4';
                            v.load();
                          }, 120);
                        </script></body></html>
                        """.utf8))
            case "/page-iframe":
                return LocalFixtureServer.Response(
                    body: Data(
                        """
                        <!doctype html><html><body>
                        <iframe src="/inner" style="width:400px;height:200px;border:0"></iframe>
                        </body></html>
                        """.utf8))
            case "/inner":
                return LocalFixtureServer.Response(
                    body: Data(
                        """
                        <!doctype html><html><body>
                        <video id="v" controls playsinline></video>
                        <script>
                          setTimeout(function () {
                            var v = document.getElementById('v');
                            v.src = '/media/inner.m3u8';
                            v.load();
                          }, 80);
                        </script></body></html>
                        """.utf8))
            case "/media/hls.m3u8":
                let playlist = "#EXTM3U\n#EXTINF:4,\n/media/seg0.ts\n"
                return LocalFixtureServer.Response(
                    contentType: "application/vnd.apple.mpegurl",
                    body: Data(playlist.utf8),
                    extraHeaders: ["Set-Cookie": "media=hls_set_cookie; Path=/"])
            case "/media/inner.m3u8":
                return LocalFixtureServer.Response(
                    contentType: "application/vnd.apple.mpegurl",
                    body: Data("#EXTM3U\n#EXTINF:4,\n/media/seg0.ts\n".utf8))
            case "/media/direct.mp4", "/media/seg0.ts":
                return LocalFixtureServer.Response(contentType: "video/mp4", body: tinySegment())
            default:
                return LocalFixtureServer.Response(status: 404, body: Data("not found".utf8))
            }
        }
    }

    @MainActor
    @Test("Spike gate: >=2/3 of three fixture pages yield a playable URL (with headers and cookies) in <=2s")
    func sniffThreeFixtures() async throws {
        let hls = try Self.hlsSource()
        let server = try LocalFixtureServer(routes: Self.routes(hlsJS: hls))

        struct Outcome {
            var name: String
            var seconds: Double
            var media: SniffedMedia?
        }
        var outcomes: [Outcome] = []
        let clock = ContinuousClock()

        // Each page gets its own sniffer instance (and timeout budget), run sequentially.
        for (name, path) in [
            ("hls.js", "/page-hls"), ("<video> direct", "/page-video"), ("nested iframe", "/page-iframe"),
        ] {
            let sniffer = WebViewSniffer(matcher: VideoSniffMatcher(includeSegments: true))
            let start = clock.now
            let result = await sniffer.sniff(url: URL(string: server.baseURL + path)!, timeout: 2.0)
            let elapsed = clock.now - start
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            outcomes.append(Outcome(name: name, seconds: seconds, media: result))
            sniffer.stop()
        }

        for outcome in outcomes {
            let urlString = outcome.media?.url ?? "none"
            print("SNIFF-FIXTURE \(outcome.name) -> \(String(format: "%.3f", outcome.seconds))s \(urlString)")
        }
        let hits = outcomes.filter { $0.media != nil && $0.seconds <= 2.0 }
        #expect(hits.count >= 2, "gate requires at least 2 of 3 pages in 2s; got \(outcomes.map(\.name))")

        // What did we capture about headers / cookies / referer on the pages that hit?
        let hitMedia = outcomes.compactMap(\.media)
        #expect(hitMedia.contains { $0.url.contains("m3u8") || $0.url.contains(".mp4") })
        #expect(hitMedia.contains { !$0.cookie.isEmpty || !$0.requestHeaders.isEmpty || !$0.referer.isEmpty })
    }

    @Test("Header matching and ad rejection")
    func matcherRules() {
        let matcher = VideoSniffMatcher(excludedPatterns: [#"/ads?/"#])
        #expect(matcher.matches(SniffedMedia(url: "https://cdn.test/a.m3u8?token=1")))
        #expect(!matcher.matches(SniffedMedia(url: "https://cdn.test/ads/a.m3u8")))
        #expect(!matcher.matches(SniffedMedia(url: "https://cdn.test/pic.jpg")))
        #expect(!matcher.matches(SniffedMedia(url: "https://cdn.test/seg.ts?index=3")))
        let withSegments = VideoSniffMatcher(includeSegments: true)
        #expect(withSegments.matches(SniffedMedia(url: "https://cdn.test/seg.ts?index=3")))
        #expect(SniffedMedia(message: ["url": "javascript:void(0)"]) == nil)
    }
}
