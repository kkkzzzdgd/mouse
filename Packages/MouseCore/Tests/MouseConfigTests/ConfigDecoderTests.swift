@testable import MouseConfig
@testable import MouseModels
import Testing

@Suite("Config decoder")
struct ConfigDecoderTests {
    private static let json = #"{"sites":[{"key":"a","type":1,"api":"https://a.example.test/"}]}"#

    private func shell(
        _ json: String = Self.json, key: String = "mYk3y!", iv: String = "1234567890123", headerKey: String? = nil
    ) -> String {
        let cipher = TestAES.encryptCBC(Array(json.utf8), key: AES128.paddedKey(key), iv: AES128.paddedKey(iv))
        return TestAES.hex(Array("$#\(headerKey ?? key)#$".utf8)) + TestAES.hex(cipher) + TestAES.hex(Array(iv.utf8))
    }

    /// `text` with a line break inserted every `width` characters.
    private func wrapped(_ text: String, every width: Int) -> String {
        var result = ""
        for (index, character) in text.enumerated() {
            if index > 0 && index.isMultiple(of: width) { result += "\n" }
            result.append(character)
        }
        return result
    }

    @Test("Bare JSON, strict and lenient")
    func plain() throws {
        let strict = try #require(ConfigDecoder.decode(Self.json))
        #expect(strict.value["sites"][0]["key"] == .string("a"))
        #expect(strict.carriers == [] && strict.json == Self.json)

        let lenient = try #require(
            ConfigDecoder.decode("// comment\n{sites: [{key: 'a', type: 1, api: 'https://a',},],}"))
        #expect(lenient.carriers == [])
        #expect(lenient.value["sites"][0]["type"] == .int(1))

        let bom = try #require(ConfigDecoder.decode("\u{FEFF}  \(Self.json)\n"))
        #expect(bom.value == strict.value)
    }

    @Test("<pre> wrapping")
    func htmlPre() throws {
        let page = "<html><body><h1>订阅</h1><PRE class=\"json\">\n\(Self.json)\n</PRE></body></html>"
        let decoded = try #require(ConfigDecoder.decode(page))
        #expect(decoded.carriers == [.htmlPre])
        #expect(decoded.json == Self.json)
        #expect(ConfigDecoder.unwrapPre(page) == Self.json)
        #expect(ConfigDecoder.unwrapPre(Self.json) == nil)
        #expect(ConfigDecoder.unwrapPre("<pre>   </pre>") == nil)
        #expect(ConfigDecoder.decode("<pre></pre>") == nil)
    }

    @Test("A page that embeds the JSON without <pre> is rescued")
    func embedded() throws {
        let decoded = try #require(ConfigDecoder.decode("<html><script>var x = 1;</script>{\"sites\":[]}</html>"))
        #expect(decoded.value == .object(["sites": .array([])]))
        #expect(decoded.json == #"{"sites":[]}"#)
    }

    @Test("Marker Base64")
    func marker() throws {
        let marked = "SG93Tjs0**" + Base64.encode(Array(Self.json.utf8))
        let decoded = try #require(ConfigDecoder.decode(marked))
        #expect(decoded.carriers == [.markerBase64])
        #expect(decoded.value["sites"][0]["key"] == .string("a"))
        #expect(ConfigDecoder.decode("short**" + Base64.encode(Array(Self.json.utf8))) == nil, "8 symbols are required")
    }

    @Test("Whole-text Base64, with and without line breaks")
    func wholeBase64() throws {
        var encoded = Base64.encode(Array(Self.json.utf8))
        #expect(try #require(ConfigDecoder.decode(encoded)).carriers == [.wholeBase64])
        encoded = wrapped(encoded, every: 76)
        let decoded = try #require(ConfigDecoder.decode(encoded))
        #expect(decoded.carriers == [.wholeBase64])
        #expect(decoded.value["sites"][0]["key"] == .string("a"))
    }

    @Test("2423 AES shell")
    func shellCarrier() throws {
        let text = shell()
        #expect(ConfigShell.looksEncrypted(text))
        let decoded = try #require(ConfigDecoder.decode(text))
        #expect(decoded.carriers == [.shell])
        #expect(decoded.value["sites"][0]["key"] == .string("a"))

        let spaced = wrapped(text, every: 64)
        #expect(ConfigDecoder.decode(spaced)?.value == decoded.value)

        // Keys written in upper case are also tried lower-cased, as the reference tools do.
        let upper = shell(key: "MYKEY")
        #expect(ConfigShell.decrypt(upper) != nil)
        #expect(
            ConfigShell.decrypt(shell(headerKey: "other")) == nil, "a key that does not match fails the padding check")
        #expect(ConfigShell.decrypt("2423zz") == nil)
        #expect(
            ConfigShell.decrypt("2423" + TestAES.hex(Array("$#k#$".utf8)) + "abcd") == nil,
            "cipher shorter than a block")
        #expect(ConfigShell.decrypt("not a shell") == nil)
        #expect(!ConfigShell.looksEncrypted(Self.json))
    }

    @Test("AES-ECB with the ;pk; key")
    func keyEncrypted() throws {
        let hex = TestAES.hex(TestAES.encryptECB(Array(Self.json.utf8), key: AES128.paddedKey("pk-secret")))
        let decoded = try #require(ConfigDecoder.decode(hex, key: "pk-secret"))
        #expect(decoded.carriers == [.keyEncrypted])
        #expect(decoded.value["sites"][0]["key"] == .string("a"))
        #expect(ConfigDecoder.decode(hex) == nil, "without the key the text stays opaque")
        #expect(ConfigDecoder.decode(hex, key: "other") == nil)
    }

    @Test("Wrapped carriers stack")
    func stacked() throws {
        let marked = "Ab12Cd34**" + Base64.encode(Array(shell().utf8))
        let decoded = try #require(ConfigDecoder.decode(marked))
        #expect(decoded.carriers == [.markerBase64, .shell])
        #expect(decoded.value["sites"][0]["key"] == .string("a"))

        let page = "<pre>\(Base64.encode(Array(Self.json.utf8)))</pre>"
        #expect(ConfigDecoder.decode(page)?.carriers == [.htmlPre, .wholeBase64])
    }

    @Test(arguments: ["", "   ", "42", "true", "null", "hello world", "[1, 2", "<html></html>"])
    func rejects(text: String) {
        #expect(ConfigDecoder.decode(text) == nil)
    }
}
