import Foundation
@testable import MouseModels
import Testing

@Suite("JSONValue")
struct JSONValueTests {
    private static let boolCases: [(JSONValue, Bool?)] = [
        (.bool(true), true), (.bool(false), false), (.int(1), true), (.int(0), false), (.int(2), nil),
        (.double(1), true), (.double(0), false), (.string("1"), true), (.string("0"), false), (.string("TRUE"), true),
        (.string("yes"), true), (.string("off"), false), (.string("x"), nil), (.null, nil), (.array([]), nil),
    ]

    private static let intCases: [(JSONValue, Int?)] = [
        (.int(42), 42), (.double(3.0), 3), (.double(3.5), nil), (.bool(true), 1), (.bool(false), 0),
        (.string("17"), 17), (.string("17.0"), 17), (.string("17.5"), nil), (.string("x"), nil), (.null, nil),
    ]

    @Test("Boolean coercions", arguments: boolCases)
    func boolCoercion(_ input: JSONValue, _ expected: Bool?) {
        #expect(input.boolValue == expected)
        #expect(input.boolValue(or: true) == (expected ?? true))
    }

    @Test("Integer coercions", arguments: intCases)
    func intCoercion(_ input: JSONValue, _ expected: Int?) {
        #expect(input.intValue == expected)
        #expect(input.intValue(or: -1) == (expected ?? -1))
    }

    @Test("String rendering of scalars")
    func stringValue() {
        #expect(JSONValue.string("a").stringValue == "a")
        #expect(JSONValue.int(12).stringValue == "12")
        #expect(JSONValue.double(12.0).stringValue == "12")
        #expect(JSONValue.double(1.5).stringValue == "1.5")
        #expect(JSONValue.bool(true).stringValue == "true")
        #expect(JSONValue.null.stringValue == nil)
        #expect(JSONValue.object([:]).stringValue == nil)
    }

    @Test("Subscripts treat missing members and bad indices as null")
    func subscripts() {
        let json: JSONValue = .object(["a": .array([.int(1)])])
        #expect(json["a"][0] == .int(1))
        #expect(json["a"][1].isNull)
        #expect(json["zzz"].isNull)
        #expect(JSONValue.int(3)["a"].isNull)
        #expect(JSONValue.int(3)[0].isNull)
    }

    @Test("Arrays of scalars render as string arrays; other shapes give an empty array")
    func stringArray() {
        #expect(JSONValue.array([.string("a"), .int(1), .bool(false), .null]).stringArrayValue == ["a", "1", "false"])
        #expect(JSONValue.string("a").stringArrayValue.isEmpty)
        #expect(JSONValue.object([:]).stringArrayValue.isEmpty)
    }

    @Test("Numbers compare and hash across int and double")
    func numericEquality() {
        #expect(JSONValue.int(1) == .double(1.0))
        #expect(JSONValue.int(1) != .double(1.5))
        #expect(JSONValue.int(1) != .string("1"))
        #expect(Set([JSONValue.int(1), .double(1.0)]).count == 1)
        #expect(JSONValue.object(["a": .int(2)]) == .object(["a": .double(2)]))
    }

    @Test("Codable round-trip and decoding of Foundation JSON")
    func codable() throws {
        let original = JSONValue.object([
            "null": .null, "bool": .bool(false), "int": .int(-7), "double": .double(2.5),
            "string": .string("中😀"), "array": .array([.int(1), .string("x")]),
            "nested": .object(["k": .array([])]),
        ])
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == original)

        let topArray = Data("[1,\"two\",true,null,3.5]".utf8)
        #expect(
            try JSONDecoder().decode(JSONValue.self, from: topArray)
                == .array([.int(1), .string("two"), .bool(true), .null, .double(3.5)]))
    }
}

@Suite("LenientJSON")
struct LenientJSONTests {
    private func parse(_ text: String) throws -> JSONValue {
        try LenientJSON.parse(text)
    }

    @Test("Strict JSON parses exactly")
    func strict() throws {
        let json = try parse(
            #"{"a":[1,2.5,-3,1e3,9007199254740993],"b":{"c":null,"d":true,"e":false},"f":"é😀\n\t\"\\\/","g":{},"h":[]}"#
        )
        #expect(json["a"].arrayValue == [.int(1), .double(2.5), .int(-3), .double(1000), .int(9_007_199_254_740_993)])
        #expect(json["b"]["c"].isNull)
        #expect(json["b"]["d"] == .bool(true))
        #expect(json["b"]["e"] == .bool(false))
        #expect(json["f"] == .string("é😀\n\t\"\\/"))
        #expect(json["g"] == .object([:]))
        #expect(json["h"] == .array([]))
        #expect(try parse("  [ ]  ") == .array([]))
        #expect(try parse("\u{FEFF}{\"a\":1}") == .object(["a": .int(1)]))
    }

    @Test("Escape sequences")
    func escapes() throws {
        #expect(try parse(#""\"\\\/\b\f\n\r\t""#) == .string("\"\\/\u{08}\u{0C}\n\r\t"))
        #expect(try parse(#""\u0041\ud83d\ude00""#) == .string("A😀"))
        #expect(try parse(#""\ud83d""#) == .string("\u{FFFD}"), "a lone high surrogate is replaced, not fatal")
        #expect(try parse(#""\q""#) == .string("\\q"), "unknown escapes are kept verbatim")
    }

    @Test("Lenient syntax: comments, bare keys and values, single quotes, trailing commas")
    func lenientSyntax() throws {
        let text = """
            // line comment
            { /* block
               comment */ 'sites': [ // trailing
                {key: csp_X, name: '示例 站', type: 3, api: https://example.test/a-b/c.js, searchable: 1, },
            ], # hash comment
             urls: [{name: 仓库, url: "https://example.test/x",},],
            }
            """
        let json = try parse(text)
        #expect(json["sites"][0]["key"] == .string("csp_X"))
        #expect(json["sites"][0]["name"] == .string("示例 站"))
        #expect(json["sites"][0]["type"] == .int(3))
        #expect(json["sites"][0]["api"] == .string("https://example.test/a-b/c.js"))
        #expect(json["sites"][0]["searchable"] == .int(1))
        #expect(json["urls"][0]["name"] == .string("仓库"))
        #expect(json["urls"][0]["url"] == .string("https://example.test/x"))
    }

    @Test("Non-finite numbers and lenient numeric forms")
    func numbers() throws {
        let values = try parse("[NaN, Infinity, -Infinity, +5, .5, 1., 1e-3, -0, 0.1]").arrayValue
        #expect(values?.count == 9)
        #expect(values?[0].doubleValue?.isNaN == true)
        #expect(values?[1] == .double(.infinity))
        #expect(values?[2] == .double(-.infinity))
        #expect(
            Array(values?[3...] ?? []) == [.double(5), .double(0.5), .double(1), .double(0.001), .int(0), .double(0.1)])
    }

    @Test("Duplicate keys keep the last value")
    func duplicateKeys() throws {
        #expect(try parse(#"{"a":1,"a":2}"#) == .object(["a": .int(2)]))
    }

    @Test("Bare values may contain `//` (unquoted URLs) and stop before `#` comments or whitespace-separated comments")
    func bareValuesAndComments() throws {
        #expect(
            try parse("{api: https://example.test/a/b.js,}") == .object(["api": .string("https://example.test/a/b.js")])
        )
        #expect(try parse("{name: foo // comment\n, next: 1}") == .object(["name": .string("foo"), "next": .int(1)]))
        #expect(
            try parse("{name: bar#c\n}") == .object(["name": .string("bar")]),
            "`#` starts a comment that runs to the end of the line")
        #expect(throws: LenientJSON.ParseError.self) { try parse("{[key: value]}") }
    }

    private static let errorCases: [(String, LenientJSON.ParseError)] = [
        ("{\"a\": \"unterminated", .unexpectedEnd(offset: 19)),
        ("{\"a\":1 \"b\":2}", .unexpectedCharacter(UInt8(ascii: "\""), offset: 7)),
        ("{\"a\":1} x", .trailingContent(offset: 8)),
        ("[1,2", .unexpectedEnd(offset: 4)),
        ("{,}", .unexpectedCharacter(UInt8(ascii: ","), offset: 1)),
        ("[1e]", .invalidNumber(offset: 1)),
        ("\"\\u12\"", .invalidStringEscape(offset: 1)),
    ]

    @Test("Malformed documents report precise offsets", arguments: errorCases)
    func errors(_ text: String, _ expected: LenientJSON.ParseError) {
        #expect(throws: expected) {
            try LenientJSON.parse(text)
        }
        #expect(LenientJSON.optional(text) == nil)
    }

    @Test("Large documents parse in reasonable time")
    func largeDocument() throws {
        var items: [String] = []
        for index in 0..<20_000 {
            items.append(
                "{\"id\":\(index),\"name\":\"片名 \(index)\",\"pic\":\"https://example.test/\(index).jpg\",\"tags\":[\"a\",\"b\"]}"
            )
        }
        let text = "[" + items.joined(separator: ",") + "]"
        let json = try parse(text)
        #expect(json.arrayValue?.count == 20_000)
        #expect(json[19_999]["name"] == .string("片名 19999"))
    }
}
