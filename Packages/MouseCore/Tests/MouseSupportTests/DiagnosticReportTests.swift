import Foundation
@testable import MouseSupport
import Testing

@Suite("DiagnosticReport")
struct DiagnosticReportTests {
    private var build: AppBuildInfo {
        AppBuildInfo(version: "0.1.0", build: "1", commit: "a64c855b", buildID: "42", isDebug: false)
    }

    private func event(_ index: Int, message: String? = nil) -> LogEvent {
        LogEvent(
            level: .info, category: .network,
            message: message ?? "request \(index) https://a.test/play?token=secret-\(index)",
            fields: ["index": "\(index)"], timestamp: 1_792_310_400 + Double(index))
    }

    @Test("Exports redact secrets a second time, including values that bypassed Log")
    func redactsTwice() throws {
        let report = DiagnosticReport(
            build: build,
            system: ["osVersion": "iOS 16.0"],
            context: ["subscription": "https://user:p%40ss@cms.test/config.json?token={{SECRET_iql6yrc6}}"],
            events: [event(0, message: "Cookie: sid=secret-value\nhttps://x.test/m.m3u8?key={{SECRET_5lnvk6cb}}")])
        let text = report.renderText()
        #expect(!text.contains("p@ss"))
        #expect(!text.contains("secret-token"))
        #expect(!text.contains("secret-value"))
        #expect(!text.contains("abcdef0123456789"))
        #expect(text.contains("osVersion=iOS 16.0"))

        let data = try report.renderJSON()
        let raw = String(decoding: data, as: UTF8.self)
        #expect(!raw.contains("p@ss"))
        #expect(!raw.contains("abcdef0123456789"))
        #expect(raw.contains("\"omittedLogLines\" : 0"))
    }

    @Test("Byte budget drops the oldest lines first and records how many were omitted")
    func byteBudget() throws {
        let events = (0..<500).map { event($0) }
        let report = DiagnosticReport(
            build: build, system: ["model": "iPhone14,3"], events: events, maxBytes: 8 * 1024)
        let text = report.renderText()
        #expect(text.utf8.count <= 8 * 1024)
        #expect(text.contains("# Notice:"))
        // Newest entries survive, oldest are gone.
        #expect(text.contains("request 499 "))
        #expect(!text.contains("request 0 "))

        let data = try report.renderJSON()
        #expect(data.count <= 8 * 1024)
        struct Decoded: Decodable {
            var formatVersion: Int
            var omittedLogLines: Int
            var events: [LogEvent]
        }
        let decoded = try JSONDecoder().decode(Decoded.self, from: data)
        #expect(decoded.formatVersion == 1)
        #expect(decoded.omittedLogLines > 0)
        #expect(decoded.events.last?.fields["index"] == "499")
        #expect(decoded.events.count + decoded.omittedLogLines == 500)
    }

    @Test("Tiny budget still produces valid JSON and non-oversized text")
    func tinyBudget() throws {
        let report = DiagnosticReport(
            build: build,
            system: ["model": String(repeating: "x", count: 6_000)],
            context: ["note": String(repeating: "y", count: 3_000)],
            events: (0..<10).map { event($0) },
            maxBytes: 1)
        // `maxBytes` is clamped to minimumBudget (4096) so header fields fit or get shed in JSON.
        let data = try report.renderJSON()
        #expect(data.count <= DiagnosticReport.minimumBudget)
        let text = report.renderText()
        #expect(text.utf8.count <= DiagnosticReport.minimumBudget)
    }

    @Test("Closure and fan-out sinks deliver events to every child")
    func sinks() {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var items: [String] = []
            func append(_ value: String) {
                lock.lock()
                items.append(value)
                lock.unlock()
            }
        }
        let box = Box()
        let childA = ClosureLogSink { event in
            box.append("A:\(event.message)")
        }
        let memory = MemoryLogSink(capacity: 5)
        let fanout = FanoutLogSink([childA, memory])
        fanout.write(LogEvent(level: .error, category: .player, message: "kernel failed", timestamp: 1))
        #expect(box.items == ["A:kernel failed"])
        #expect(memory.kept.count == 1)
        #expect(memory.kept.first?.level == .error)
    }
}
