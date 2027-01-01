import Foundation
@testable import MouseModels
import Testing

@Suite("HTTPHeaders")
struct HTTPHeadersTests {
    private typealias Name = HTTPHeaders.Name

    @Test("Names compare case-insensitively but keep their original casing")
    func nameCasing() {
        var headers = HTTPHeaders()
        headers.set("Mouse/0.1", for: .userAgent)
        #expect(headers[Name("USER-AGENT")] == "Mouse/0.1")
        #expect(headers[.referer] == nil)
        #expect(headers.names.map(\.rawValue) == ["User-Agent"])
        #expect(Name("user-agent") == .userAgent)
    }

    @Test("Repeated names are preserved and replace only on set")
    func repeatedNames() {
        var headers = HTTPHeaders()
        headers.add("a=1", for: .cookie)
        headers.add("b=2", for: .cookie)
        #expect(headers.values(for: .cookie) == ["a=1", "b=2"])
        #expect(headers.count == 2)
        headers.set("c=3", for: .cookie)
        #expect(headers.values(for: .cookie) == ["c=3"])
        #expect(headers.names.count == 1)
    }

    @Test("Invalid values are rejected under the default policy")
    func rejectsInvalidValues() {
        var headers = HTTPHeaders()
        #expect(headers.set("ok\tvalue", for: .referer) == true)
        #expect(headers.set("line\r\nbreak", for: .referer) == false)
        #expect(headers.set("nul\u{0}", for: .referer) == false)
        #expect(headers.set("中文", for: .referer) == false)
        #expect(headers.set("ok", for: Name("bad name")) == false)
        #expect(headers.set("", for: Name("")) == false)
        #expect(headers[.referer] == "ok\tvalue")
        #expect(headers.set("中文", for: .referer, policy: .allowNonASCII) == true)
    }

    @Test("Remove returns the removed values and keeps the insertion order clean")
    func remove() {
        var headers = HTTPHeaders()
        headers.set("1", for: .accept)
        headers.set("2", for: .origin)
        headers.set("3", for: .range)
        #expect(headers.remove(.origin) == ["2"])
        #expect(headers.remove(.origin).isEmpty)
        #expect(headers.names == [.accept, .range])
        headers.set("4", for: .origin)
        #expect(headers.names == [.accept, .range, .origin])
    }

    @Test("Merge policies")
    func mergePolicies() {
        var base = HTTPHeaders()
        base.set("Mouse", for: .userAgent)
        var incoming = HTTPHeaders()
        incoming.set("Chrome/131", for: .userAgent)
        incoming.set("https://example.test/", for: .referer)
        incoming.set("bad\nvalue", for: .cookie)

        base.merge(incoming, policy: .fillMissingKeys)
        #expect(base[.userAgent] == "Mouse")
        #expect(base[.referer] == "https://example.test/")
        #expect(base.contains(.cookie) == false)

        base.merge(incoming, policy: .overrideExisting)
        #expect(base[.userAgent] == "Chrome/131")
        #expect(base.contains(.cookie) == false, "invalid incoming values never replace valid ones")
    }

    @Test("Equality and hashing ignore insertion order")
    func orderInsensitiveEquality() {
        var left = HTTPHeaders()
        left.set("1", for: .accept)
        left.set("2", for: .origin)
        var right = HTTPHeaders()
        right.set("2", for: .origin)
        right.set("1", for: .accept)
        #expect(left == right)
        #expect(Set([left, right]).count == 1)
        right.set("3", for: .accept)
        #expect(left != right)
    }

    @Test("Dictionary projection keeps the first value per name")
    func dictionaryProjection() {
        var headers = HTTPHeaders()
        headers.add("a=1", for: .cookie)
        headers.add("b=2", for: .cookie)
        headers.set("Mouse", for: .userAgent)
        #expect(headers.asDictionary == ["Cookie": "a=1", "User-Agent": "Mouse"])
        #expect(HTTPHeaders().asDictionary.isEmpty)
    }

    @Test("Codable round-trips single and repeated values")
    func codableRoundTrip() throws {
        var headers = HTTPHeaders()
        headers.set("Mouse", for: .userAgent)
        headers.add("a=1", for: .cookie)
        headers.add("b=2", for: .cookie)
        let data = try JSONEncoder().encode(headers)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["User-Agent"] as? String == "Mouse")
        #expect(object["Cookie"] as? [String] == ["a=1", "b=2"])
        #expect(try JSONDecoder().decode(HTTPHeaders.self, from: data) == headers)
    }

    @Test("Decoding tolerates the shapes found in TVBox `header` fields")
    func lenientDecoding() throws {
        let json = #"{"User-Agent":"Mouse","Referer":"https://example.test/","Retry-After":3,"X-Multi":["a","b"]}"#
        let headers = try JSONDecoder().decode(HTTPHeaders.self, from: Data(json.utf8))
        #expect(headers[.userAgent] == "Mouse")
        #expect(headers[.referer] == "https://example.test/")
        #expect(headers.contains(Name("Retry-After")) == false, "numeric values are dropped, not fatal")
        #expect(headers.values(for: Name("X-Multi")) == ["a", "b"])
        // JSONDecoder does not guarantee key order, so only the set of names is asserted here.
        #expect(Set(headers.names) == Set([HTTPHeaders.Name.userAgent, .referer, Name("X-Multi")]))
    }

    @Test("Sanitizing initializer drops invalid pairs")
    func sanitizingInit() {
        let headers = HTTPHeaders(sanitizing: [(.accept, "*/*"), (.referer, "bad\n"), (Name("bad name"), "x")])
        #expect(headers.names == [.accept])
    }
}
