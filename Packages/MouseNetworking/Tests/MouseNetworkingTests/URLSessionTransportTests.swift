import Foundation
@testable import MouseCms
@testable import MouseModels
@testable import MouseNetworking
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Collects the requests a stub performer was asked to send.
actor RequestLog {
    private(set) var requests: [URLRequest] = []

    func append(_ request: URLRequest) {
        requests.append(request)
    }
}

@Suite("URLSession transport")
struct URLSessionTransportTests {
    private func headers(_ values: [String: String]) -> HTTPHeaders {
        var headers = HTTPHeaders()
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            headers.set(value, for: HTTPHeaders.Name(name), policy: .allowNonASCII)
        }
        return headers
    }

    private func response(url: String, status: Int = 200, body: String) -> (Data, URLResponse) {
        let response = HTTPURLResponse(
            url: URL(string: url)!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        return (Data(body.utf8), response)
    }

    @Test("Returns the body and the final URL after redirects")
    func bodyAndFinalURL() async throws {
        let transport = URLSessionTransport { _ in
            self.response(url: "https://cdn.example.test/final", body: #"{"code":1,"list":[]}"#)
        }
        let result = try await transport.fetch(
            CMSRequest(url: "https://api.example.test/vod?ac=detail", headers: HTTPHeaders()))
        #expect(result.url == "https://cdn.example.test/final")
        #expect(result.body == #"{"code":1,"list":[]}"#)
    }

    @Test("Sends the request headers and uses GET")
    func sendsHeaders() async throws {
        let log = RequestLog()
        let transport = URLSessionTransport { request in
            await log.append(request)
            return self.response(url: request.url!.absoluteString, body: "ok")
        }
        let sent = headers(["User-Agent": "Mouse/1.0", "Referer": "https://r.example.test/"])
        _ = try await transport.fetch(CMSRequest(url: "https://api.example.test/x", headers: sent))
        let request = try #require(await log.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.example.test/x")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Mouse/1.0")
        #expect(request.value(forHTTPHeaderField: "Referer") == "https://r.example.test/")
    }

    @Test("Failure modes map to CMSError cases")
    func failures() async {
        let timedOut = URLSessionTransport { _ in throw URLError(.timedOut) }
        do {
            _ = try await timedOut.fetch(CMSRequest(url: "https://api.example.test/x", headers: HTTPHeaders()))
            Issue.record("expected a transport error")
        } catch let error as CMSError {
            guard case .transport(let reason) = error else {
                Issue.record("expected .transport, got \(error)")
                return
            }
            #expect(reason.contains("URLError -1001"))
        } catch {
            Issue.record("expected CMSError, got \(error)")
        }

        let cancelledByTask = URLSessionTransport { _ in throw CancellationError() }
        await #expect(throws: CMSError.cancelled) {
            _ = try await cancelledByTask.fetch(CMSRequest(url: "https://api.example.test/x", headers: HTTPHeaders()))
        }

        let cancelledByURLSession = URLSessionTransport { _ in throw URLError(.cancelled) }
        await #expect(throws: CMSError.cancelled) {
            _ = try await cancelledByURLSession.fetch(
                CMSRequest(url: "https://api.example.test/x", headers: HTTPHeaders()))
        }
    }

    @Test("Rejects addresses that are not http(s), or malformed URLs")
    func invalidURL() async {
        let transport = URLSessionTransport { _ in
            Issue.record("the performer must not run for an invalid URL")
            return (
                Data(),
                HTTPURLResponse(
                    url: URL(string: "https://api.example.test/x")!, statusCode: 200, httpVersion: nil,
                    headerFields: nil)!
            )
        }
        for address in ["not a url", "ftp://example.test/x", "file:///etc/hosts", ""] {
            await #expect(throws: CMSError.transport("not an http(s) URL: \(address)")) {
                _ = try await transport.fetch(CMSRequest(url: address, headers: HTTPHeaders()))
            }
        }
    }

    @Test("Malformed UTF-8 in a body is replaced instead of failing")
    func lossyDecoding() async throws {
        let bytes: [UInt8] = Array("ok".utf8) + [0xFF, 0xFE] + Array("end".utf8)
        let transport = URLSessionTransport { _ in
            let response = HTTPURLResponse(
                url: URL(string: "https://api.example.test/x")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(bytes), response)
        }
        let result = try await transport.fetch(CMSRequest(url: "https://api.example.test/x", headers: HTTPHeaders()))
        #expect(result.body.hasPrefix("ok"))
        #expect(result.body.hasSuffix("end"))
        #expect(result.body.contains("\u{FFFD}"))
    }
}

extension URLSessionTransport {
    /// Lets the tests pass the stub performer as a trailing closure.
    fileprivate convenience init(_ perform: @escaping Performer) {
        self.init(performer: perform)
    }
}
