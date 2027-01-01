import MouseModels

/// One HTTP request the CMS client wants made.
public struct CMSRequest: Sendable, Hashable {
    /// The complete address, query included.
    public var url: String
    public var headers: HTTPHeaders

    public init(url: String, headers: HTTPHeaders) {
        self.url = url
        self.headers = headers
    }
}

/// What came back for a request.
public struct CMSResponse: Sendable, Hashable {
    /// The address the body was actually served from, after redirects.
    public var url: String
    /// The body as text.
    public var body: String

    public init(url: String, body: String) {
        self.url = url
        self.body = body
    }
}

/// Performs the requests; the app's network layer implements it, tests record and replay.
public protocol CMSTransport: Sendable {
    /// Fetches `request`, following redirects, and reports where the body came from.
    func fetch(_ request: CMSRequest) async throws -> CMSResponse
}

/// Why a CMS call failed.
public enum CMSError: Error, Sendable, Hashable {
    /// The site names no HTTP endpoint (a spider without an `http` `ext`).
    case noEndpoint(String)
    /// The site has no answer for this title.
    case notFound(String)
    /// The request itself failed; the payload describes why.
    case transport(String)
    /// The task was cancelled between two steps of a fallback chain.
    case cancelled
}
