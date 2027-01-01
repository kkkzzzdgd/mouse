import Foundation
import MouseCms
import MouseModels

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Performs CMS requests with `URLSession`.
///
/// The transport is deliberately thin: URLSession already follows redirects, decodes compressed
/// responses and cancels in-flight requests. What it adds is the mapping back to the types
/// ``MouseCms`` expects: the final URL after redirects (relative site resources resolve against
/// it), UTF-8 text with replacement characters for malformed bytes, and `CMSError` cases for the
/// failures a caller can tell apart.
public final class URLSessionTransport: CMSTransport, @unchecked Sendable {
    /// Performs one request; defaults to `URLSession.data(for:)`.
    public typealias Performer = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let perform: Performer

    /// A transport over `session` (or an ephemeral session with `timeout` when `nil`).
    public convenience init(session given: URLSession? = nil, timeout: TimeInterval = 20) {
        let resolved: URLSession
        if let given {
            resolved = given
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = timeout * 2
            resolved = URLSession(configuration: configuration)
        }
        self.init(performer: { request in try await resolved.data(for: request) })
    }

    /// A transport that performs requests with `performer`; tests pass a stub.
    public init(performer: @escaping Performer) {
        self.perform = performer
    }

    public func fetch(_ request: CMSRequest) async throws -> CMSResponse {
        guard let url = Self.httpURL(from: request.url) else {
            throw CMSError.transport("not an http(s) URL: \(request.url)")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        for name in request.headers.names {
            for value in request.headers.values(for: name) {
                urlRequest.addValue(value, forHTTPHeaderField: name.rawValue)
            }
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await perform(urlRequest)
        } catch is CancellationError {
            throw CMSError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw CMSError.cancelled
        } catch {
            let reason =
                (error as? URLError).map { "URLError \($0.code.rawValue): \($0.localizedDescription)" }
                ?? error.localizedDescription
            throw CMSError.transport(reason)
        }
        return CMSResponse(
            url: response.url?.absoluteString ?? url.absoluteString, body: String(decoding: data, as: UTF8.self))
    }

    /// The URL to request, accepting only http and https addresses.
    private static func httpURL(from text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else {
            return nil
        }
        return url
    }
}
