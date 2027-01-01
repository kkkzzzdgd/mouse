@testable import MouseConfig
import Testing

@Suite("Relative URL")
struct RelativeURLTests {
    private static let base = URIReference("http://a/b/c/d;p?q")

    @Test(arguments: [
        ("g", "http://a/b/c/g"),
        ("./g", "http://a/b/c/g"),
        ("g/", "http://a/b/c/g/"),
        ("/g", "http://a/g"),
        ("//g", "http://g"),
        ("?y", "http://a/b/c/d;p?y"),
        ("g?y", "http://a/b/c/g?y"),
        ("#s", "http://a/b/c/d;p?q#s"),
        ("g#s", "http://a/b/c/g#s"),
        ("g?y#s", "http://a/b/c/g?y#s"),
        (";x", "http://a/b/c/;x"),
        ("g;x", "http://a/b/c/g;x"),
        ("g;x?y#s", "http://a/b/c/g;x?y#s"),
        ("", "http://a/b/c/d;p?q"),
        (".", "http://a/b/c/"),
        ("./", "http://a/b/c/"),
        ("..", "http://a/b/"),
        ("../", "http://a/b/"),
        ("../g", "http://a/b/g"),
        ("../..", "http://a/"),
        ("../../", "http://a/"),
        ("../../g", "http://a/g"),
        // Abnormal examples, which robust implementations tolerate.
        ("../../../g", "http://a/g"),
        ("../../../../g", "http://a/g"),
        ("/./g", "http://a/g"),
        ("/../g", "http://a/g"),
        ("g.", "http://a/b/c/g."),
        (".g", "http://a/b/c/.g"),
        ("g..", "http://a/b/c/g.."),
        ("..g", "http://a/b/c/..g"),
        ("./../g", "http://a/b/g"),
        ("./g/.", "http://a/b/c/g/"),
        ("g/./h", "http://a/b/c/g/h"),
        ("g/../h", "http://a/b/c/h"),
        ("g;x=1/./y", "http://a/b/c/g;x=1/y"),
        ("g;x=1/../y", "http://a/b/c/y"),
        ("g?y/./x", "http://a/b/c/g?y/./x"),
    ])
    func rfc3986(reference: String, expected: String) {
        #expect(RelativeURL.resolve(URIReference(reference), against: Self.base).stringValue == expected)
    }

    @Test("Splitting and reassembling")
    func components() {
        let full = URIReference("HTTPS://user:pw@Host.Example.test:8443/a/b%20c/d;x?y=1&z=2#frag")
        #expect(full.scheme == "https")
        #expect(full.authority == "user:pw@Host.Example.test:8443")
        #expect(full.path == "/a/b%20c/d;x")
        #expect(full.query == "y=1&z=2")
        #expect(full.fragment == "frag")
        #expect(full.host == "host.example.test")
        #expect(full.isAbsolute)
        #expect(full.stringValue == "https://user:pw@Host.Example.test:8443/a/b%20c/d;x?y=1&z=2#frag")

        #expect(URIReference("https://[::1]:8080/x").host == "::1")
        #expect(URIReference("csp_XPath").scheme == nil && !URIReference("csp_XPath").isAbsolute)
        #expect(URIReference("mailto:a@b").scheme == "mailto")
        #expect(URIReference("1http://x").scheme == nil, "schemes start with a letter")
        #expect(URIReference("分类 url:http://x/{id}").scheme == nil)
        #expect(URIReference("").stringValue == "")
        #expect(URIReference(scheme: "a", authority: "h", path: "", query: "", fragment: "").stringValue == "a://h?#")
    }

    @Test("Resolution against an authority-only base")
    func authorityOnlyBase() {
        let base = URIReference(scheme: "https", authority: "example.test", path: "")
        #expect(RelativeURL.resolve(URIReference("x.js"), against: base).stringValue == "https://example.test/x.js")
        #expect(RelativeURL.resolve(URIReference("/x.js"), against: base).stringValue == "https://example.test/x.js")
        #expect(RelativeURL.resolve(URIReference("https://other/y"), against: base).stringValue == "https://other/y")
    }

    @Test("Config values resolve by policy")
    func policies() {
        let base = ConfigBase(url: "https://example.test/dir/sub/config.json")
        #expect(base.resolve("./spider.jar;md5;abc") == "https://example.test/dir/sub/spider.jar;md5;abc")
        #expect(base.resolve("../common/x.py") == "https://example.test/dir/common/x.py")
        #expect(base.resolve("jar/a.jar", policy: .path) == "https://example.test/dir/sub/jar/a.jar")
        #expect(base.resolve("b.png", policy: .path) == "b.png", "a bare file name needs the address policy")
        #expect(base.resolve("b.png", policy: .address) == "https://example.test/dir/sub/b.png")
        #expect(base.resolve("jar/a.jar") == "jar/a.jar", "bare paths only resolve under the path policy")
        #expect(base.resolve("csp_XPath", policy: .path) == "csp_XPath", "a class name is not a path")
        #expect(
            base.resolve("分类url:http://x/{cateId}", policy: .path) == "分类url:http://x/{cateId}",
            "free text with a colon is not a path")
        #expect(base.resolve("//cdn.example.test/x.js") == "https://cdn.example.test/x.js")
        #expect(
            base.resolve(#"{"userScript":"./u.js"}"#, policy: .path) == #"{"userScript":"./u.js"}"#,
            "JSON ext is not an address")
        #expect(base.resolve("https://x.example.test/y") == "https://x.example.test/y")
        #expect(base.resolve("  ./a.js  ") == "https://example.test/dir/sub/a.js")
        #expect(base.resolve(nil) == nil)
        #expect(base.resolve("") == "")
        #expect(ConfigBase(url: nil).resolve("./a.js", policy: .path) == "./a.js", "nothing to resolve against")
    }

    @Test("Clan-served subscriptions map local references onto the server")
    func clan() {
        let base = ConfigBase(url: "http://192.168.1.5:9978/file/config.json")
        #expect(base.clanBase == "http://192.168.1.5:9978/file/")
        #expect(base.resolve("clan://localhost/a.jpg") == "http://192.168.1.5:9978/file/a.jpg")
        #expect(base.resolve("file://b.jpg") == "http://192.168.1.5:9978/file/b.jpg")
        #expect(base.resolve("./c.jpg") == "http://192.168.1.5:9978/file/c.jpg")
        #expect(ConfigBase(url: "https://example.test/config.json").clanBase == nil)
        #expect(
            ConfigBase(url: "https://example.test/config.json").resolve("clan://localhost/a.jpg")
                == "clan://localhost/a.jpg")
    }
}

@Suite("Config address")
struct ConfigAddressTests {
    @Test(arguments: [
        ("example.com/c.json", "http://example.com/c.json", nil, ConfigAddress.Kind.remote),
        ("  https://x.example.test/c.json;pk;abc  ", "https://x.example.test/c.json", "abc", .remote),
        ("x.example.test/c.json;pk;", "http://x.example.test/c.json", nil, .remote),
        ("x.example.test/c.json;pk;a;pk;b", "http://x.example.test/c.json", "a", .remote),
        ("clan://localhost/dir/c.json", "clan://localhost/dir/c.json", nil, .clan),
        ("clan://192.168.1.5/dir/c.json", "http://192.168.1.5/file/dir/c.json", nil, .remote),
        ("file:///private/var/c.json", "file:///private/var/c.json", nil, .localFile),
        ("HTTPS://X.example.test/c.json", "HTTPS://X.example.test/c.json", nil, .remote),
    ])
    func forms(_ input: String, url: String, key: String?, kind: ConfigAddress.Kind) {
        #expect(ConfigAddress.parse(input) == ConfigAddress(url: url, key: key, kind: kind))
    }

    @Test(arguments: ["", "   ", ";pk;key", "clan://host"])
    func rejected(_ input: String) {
        #expect(ConfigAddress.parse(input) == nil)
    }
}
