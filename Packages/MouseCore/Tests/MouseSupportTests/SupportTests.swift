import Foundation
@testable import MouseSupport
import Testing

@Suite("AppBuildInfo")
struct AppBuildInfoTests {
    @Test("Reads the Info.plist keys and tolerates missing ones")
    func initFromDictionary() {
        let full = AppBuildInfo(
            infoDictionary: [
                "CFBundleShortVersionString": "0.1.0", "CFBundleVersion": "12",
                "MouseCommit": "1a2b3c4d5e6f", "MouseBuildID": "34",
            ],
            isDebug: false
        )
        #expect(
            full == AppBuildInfo(version: "0.1.0", build: "12", commit: "1a2b3c4d5e6f", buildID: "34", isDebug: false))
        #expect(full.shortDescription == "0.1.0 (12) · 1a2b3c4")

        let empty = AppBuildInfo(infoDictionary: ["CFBundleShortVersionString": 3], isDebug: true)
        #expect(empty == AppBuildInfo(version: "", build: "", isDebug: true))
        #expect(empty.shortDescription == " ()")
    }

    @Test("Short commit keeps short hashes intact")
    func shortCommit() {
        #expect(AppBuildInfo(version: "1", build: "1", commit: "abc").shortCommit == "abc")
        #expect(AppBuildInfo(version: "1", build: "1").shortCommit.isEmpty)
    }

    @Test("Codable round-trip for diagnostic exports")
    func codable() throws {
        let info = AppBuildInfo(version: "0.1.0", build: "7", commit: "deadbee", buildID: "7", isDebug: true)
        #expect(try JSONDecoder().decode(AppBuildInfo.self, from: JSONEncoder().encode(info)) == info)
    }
}

@Suite("SecretRedactor")
struct SecretRedactorTests {
    let redactor = SecretRedactor.default

    @Test("Removes URL user-info")
    func userInfo() {
        #expect(redactor.redact("https://user:p%40ss@example.test/v") == "https://‹redacted›@example.test/v")
        #expect(redactor.redact("https://example.test/v") == "https://example.test/v")
    }

    @Test("Removes sensitive query values and leaves the rest alone")
    func queryParameters() {
        let input = "https://example.test/play.m3u8?token=abc123&sign=deadbeef&id=42&KEY=zx&name=ok"
        #expect(
            redactor.redact(input)
                == "https://example.test/play.m3u8?token=‹redacted›&sign=‹redacted›&id=42&KEY=‹redacted›&name=ok"
        )
    }

    @Test("Removes cookie and authorization header values")
    func headers() {
        #expect(
            redactor.redact("Cookie: a=1; b=2\nReferer: https://x.test/\n")
                == "Cookie: ‹redacted›\nReferer: https://x.test/\n")
        #expect(redactor.redact("Set-Cookie = sid=abc; Path=/") == "Set-Cookie = ‹redacted›")
        #expect(redactor.redact("Authorization: Bearer eyJhbGciOi.x.y") == "Authorization: ‹redacted›")
        #expect(
            redactor.redact("request failed, authorization: Basic dXNlcjpwYXNz")
                == "request failed, authorization: ‹redacted›")
    }

    @Test("Removes bare bearer tokens")
    func bearers() {
        #expect(redactor.redact("Bearer abc.DEF-123") == "Bearer ‹redacted›")
    }

    @Test("Leaves text without secrets untouched")
    func passthrough() {
        let plain = "GET https://example.test/api.php/provide/vod/?ac=detail&wd=hello HTTP/1.1"
        #expect(redactor.redact(plain) == plain)
        #expect(redactor.redact("").isEmpty)
    }

    @Test("Custom mark and key set")
    func customization() {
        let custom = SecretRedactor(mark: "***", sensitiveQueryKeys: ["Secret"])
        #expect(custom.redact("https://a.test/x?secret=1&token=2") == "https://a.test/x?secret=***&token=2")
    }
}
