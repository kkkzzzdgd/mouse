import Foundation
@testable import MouseModels
import Testing

@Suite("SiteKey")
struct SiteKeyTests {
    @Test("Codable as a bare JSON string")
    func codable() throws {
        let key = SiteKey("csp_Example")
        let data = try JSONEncoder().encode(key)
        #expect(String(decoding: data, as: UTF8.self) == "\"csp_Example\"")
        #expect(try JSONDecoder().decode(SiteKey.self, from: data) == key)
        #expect("\(key)" == "csp_Example")
    }

    @Test("Sorts by raw value")
    func ordering() {
        let sorted = [SiteKey("b"), SiteKey("a"), SiteKey("c")].sorted()
        #expect(sorted.map(\.rawValue) == ["a", "b", "c"])
    }
}

@Suite("SiteType")
struct SiteTypeTests {
    @Test(
        "Known raw values map to known cases and back",
        arguments: [
            (0, SiteType.xmlCMS), (1, .jsonCMS), (3, .spider), (4, .extendedCMS), (2, .other(2)), (-1, .other(-1)),
        ])
    func rawValues(raw: Int, type: SiteType) {
        #expect(SiteType(rawValue: raw) == type)
        #expect(type.rawValue == raw)
    }

    @Test("Codable uses the numeric form of the ecosystem")
    func codable() throws {
        #expect(String(decoding: try JSONEncoder().encode(SiteType.spider), as: UTF8.self) == "3")
        #expect(try JSONDecoder().decode(SiteType.self, from: Data("7".utf8)) == .other(7))
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(SiteType.self, from: Data("\"spider\"".utf8))
        }
    }

    @Test("isCMS covers exactly the plain HTTP interfaces")
    func isCMS() {
        #expect(SiteType.xmlCMS.isCMS)
        #expect(SiteType.jsonCMS.isCMS)
        #expect(SiteType.extendedCMS.isCMS)
        #expect(SiteType.spider.isCMS == false)
        #expect(SiteType.other(1).isCMS == false)
    }
}

@Suite("ParseType")
struct ParseTypeTests {
    @Test(
        "Known raw values map to known cases and back",
        arguments: [
            (0, ParseType.webSniff), (1, .jsonAPI), (2, .jsonExtension), (3, .mix), (4, .superParse), (9, .other(9)),
        ])
    func rawValues(raw: Int, type: ParseType) {
        #expect(ParseType(rawValue: raw) == type)
        #expect(type.rawValue == raw)
    }

    @Test("Codable uses the numeric form of the ecosystem")
    func codable() throws {
        #expect(String(decoding: try JSONEncoder().encode(ParseType.superParse), as: UTF8.self) == "4")
        #expect(try JSONDecoder().decode(ParseType.self, from: Data("0".utf8)) == .webSniff)
    }
}
