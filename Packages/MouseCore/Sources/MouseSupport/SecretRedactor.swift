/// Strips credentials from free-form text before it reaches a log or a diagnostic export.
///
/// Configs and play URLs in this ecosystem routinely carry tokens in query strings, cookies in
/// headers and passwords in URL user-info. Redaction is conservative: when in doubt, cut.
public struct SecretRedactor: Sendable, Equatable {
    public static let `default` = SecretRedactor()

    /// Replaces every redacted secret.
    public var mark: String

    /// Query parameter names (lower-cased) whose values are always removed.
    public var sensitiveQueryKeys: Set<String>

    public init(
        mark: String = "‹redacted›",
        sensitiveQueryKeys: Set<String> = [
            "access_token", "apikey", "api_key", "appkey", "auth", "authorization", "cookie",
            "credential", "key", "passwd", "password", "pwd", "refresh_token", "secret",
            "session", "sid", "sign", "signature", "token",
        ]
    ) {
        self.mark = mark
        self.sensitiveQueryKeys = Set(sensitiveQueryKeys.map { $0.lowercased() })
    }

    public func redact(_ text: String) -> String {
        // Order matters: header values may contain URLs, and URL user-info may contain ':'.
        text
            .replacing(Self.headerLine.value) { match in
                "\(match.output.1)\(match.output.2)\(mark)"
            }
            .replacing(Self.bearerToken.value) { _ in
                "Bearer \(mark)"
            }
            .replacing(Self.userInfo.value) { match in
                "\(match.output.1)\(mark)@"
            }
            .replacing(Self.queryParameter.value) { match in
                let separator = match.output.separator
                let key = match.output.key
                let value = match.output.value
                return sensitiveQueryKeys.contains(key.lowercased())
                    ? "\(separator)\(key)=\(mark)" : "\(separator)\(key)=\(value)"
            }
    }

    // MARK: - Patterns

    /// A compiled pattern that may be stored in a `static let` under strict concurrency.
    ///
    /// `Regex` is an immutable value type that does not (yet) conform to `Sendable`, so a compiled
    /// pattern cannot be stored in a `static let` as-is. Patterns here are built once and only ever
    /// read; matching is reentrant, which makes sharing them safe.
    private struct Compiled<Output>: @unchecked Sendable {
        let value: Regex<Output>

        init(_ value: Regex<Output>) {
            self.value = value
        }
    }

    /// `Cookie: ...`, `set-cookie = ...`, `Authorization: Basic ...` up to the end of the line.
    private static let headerLine = Compiled(
        #/\b(cookie|set-cookie|authorization|proxy-authorization)([ \t]*[:=][ \t]*)([^\r\n]+)/#.ignoresCase())

    private static let bearerToken = Compiled(#/bearer[ \t]+[A-Za-z0-9\-._~+/]+=*/#.ignoresCase())

    /// `//user:password@host`: everything between the scheme separator and the `@` of the authority.
    private static let userInfo = Compiled(#/(\/\/)[^/\s@]+@/#)

    /// `?key=value` or `&key=value`; the value stops at the next parameter or fragment.
    private static let queryParameter = Compiled(#/(?<separator>[?&])(?<key>[^=&#\s]+)=(?<value>[^#&\s]*)/#)
}
