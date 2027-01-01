/// What a site answers when asked to play an episode: a media address and how to play it.
public struct PlayResult: Sendable, Hashable, Codable {
    /// The media address, or the web page to sniff when ``parse`` is set.
    public var url: String
    /// Headers to send with the media requests, on top of whatever the player adds.
    public var header: HTTPHeaders
    /// `true` when `url` is a web page that has to be sniffed for the real media address.
    public var parse: Bool
    /// The line the site played, when it says.
    public var flag: String?

    public init(url: String, header: HTTPHeaders = HTTPHeaders(), parse: Bool = false, flag: String? = nil) {
        self.url = url
        self.header = header
        self.parse = parse
        self.flag = flag
    }

    /// Reads a play response object (`{"parse": 0, "url": "…", "header": {…}}`); `nil` when it
    /// carries no address or reports an `error`.
    public init?(json: JSONValue) {
        guard json["error"].isNull || json["error"].stringValue?.isEmpty == true,
            let url = json["url"].stringValue?.trimmingWhitespace, !url.isEmpty
        else { return nil }
        self.init(
            url: url,
            header: HTTPHeaders(headerObject: json["header"]),
            parse: json["parse"].boolValue ?? false,
            flag: json["flag"].stringValue
        )
    }

    /// Reads a response body that is just a media address.
    public init?(address body: String) {
        let url = body.trimmingWhitespace
        guard !url.isEmpty, !url.hasPrefix("{"), !url.hasPrefix("<") else { return nil }
        self.init(url: url)
    }

    /// Reads either shape.
    public init?(body: String) {
        if let result = LenientJSON.optional(body).flatMap(PlayResult.init(json:)) {
            self = result
        } else if let result = PlayResult(address: body) {
            self = result
        } else {
            return nil
        }
    }
}
